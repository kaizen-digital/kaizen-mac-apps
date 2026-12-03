// 10-band graphic EQ (RBJ biquads), preamp, night-mode compressor, gain and soft clip.
// Used for local playback and for Apple Music / Spotify audio captured with a process tap.
#include "kp_core.h"
#include <math.h>
#include <os/lock.h>
#include <stdlib.h>
#include <string.h>

static const float FREQS[KP_EQ_BANDS] = {32, 64, 125, 250, 500, 1000, 2000, 4000, 8000, 16000};

typedef struct { float b0, b1, b2, a1, a2; float z1[2], z2[2]; } Biquad;

typedef struct {
    int eq_on, night;
    float gains[KP_EQ_BANDS];
    float preamp_db, gain;
} Params;

struct KPDSP {
    os_unfair_lock lock;
    Params pending;
    int dirty;
    Params cur;
    double built_rate;
    Biquad bq[KP_EQ_BANDS];
    int active[KP_EQ_BANDS];
    float preamp;
    float env;
};

KPDSP *kp_dsp_create(void) {
    KPDSP *d = calloc(1, sizeof(KPDSP));
    if (!d) return NULL;
    d->lock = OS_UNFAIR_LOCK_INIT;
    d->pending.gain = 1;
    d->cur.gain = 1;
    d->dirty = 1;
    return d;
}

void kp_dsp_free(KPDSP *d) { free(d); }

void kp_dsp_configure(KPDSP *d, int eq_on, const float *gains_db, float preamp_db, int night, float gain) {
    os_unfair_lock_lock(&d->lock);
    d->pending.eq_on = eq_on;
    d->pending.night = night;
    for (int i = 0; i < KP_EQ_BANDS; i++) d->pending.gains[i] = gains_db ? gains_db[i] : 0;
    d->pending.preamp_db = preamp_db;
    d->pending.gain = gain > 0 ? gain : 1;
    d->dirty = 1;
    os_unfair_lock_unlock(&d->lock);
}

void kp_dsp_reset(KPDSP *d) {
    for (int i = 0; i < KP_EQ_BANDS; i++) memset(d->bq[i].z1, 0, sizeof(float) * 4);
    d->env = 0;
}

int kp_dsp_is_transparent(KPDSP *d) {
    os_unfair_lock_lock(&d->lock);
    Params p = d->pending;
    os_unfair_lock_unlock(&d->lock);
    int flat = 1;
    for (int i = 0; i < KP_EQ_BANDS; i++) if (fabsf(p.gains[i]) > 0.01f) flat = 0;
    if (fabsf(p.preamp_db) > 0.01f) flat = 0;
    return (!p.eq_on || flat) && !p.night && p.gain <= 1.0f;
}

static void set_coeffs(Biquad *b, int kind, double fs, double f0, double db, double q) {
    double A = pow(10.0, db / 40.0);
    double w0 = 2 * M_PI * fmin(f0, fs * 0.45) / fs;
    double cw = cos(w0), sw = sin(w0);
    double b0, b1, b2, a0, a1, a2;
    if (kind == 0) {  // peaking
        double alpha = sw / (2 * q);
        b0 = 1 + alpha * A; b1 = -2 * cw; b2 = 1 - alpha * A;
        a0 = 1 + alpha / A; a1 = -2 * cw; a2 = 1 - alpha / A;
    } else {          // 1 = low shelf, 2 = high shelf (S = 1)
        double alpha = sw / 2 * sqrt(2.0);
        double sa = 2 * sqrt(A) * alpha;
        if (kind == 1) {
            b0 = A * ((A + 1) - (A - 1) * cw + sa); b1 = 2 * A * ((A - 1) - (A + 1) * cw); b2 = A * ((A + 1) - (A - 1) * cw - sa);
            a0 = (A + 1) + (A - 1) * cw + sa; a1 = -2 * ((A - 1) + (A + 1) * cw); a2 = (A + 1) + (A - 1) * cw - sa;
        } else {
            b0 = A * ((A + 1) + (A - 1) * cw + sa); b1 = -2 * A * ((A - 1) + (A + 1) * cw); b2 = A * ((A + 1) + (A - 1) * cw - sa);
            a0 = (A + 1) - (A - 1) * cw + sa; a1 = 2 * ((A - 1) - (A + 1) * cw); a2 = (A + 1) - (A - 1) * cw - sa;
        }
    }
    b->b0 = (float)(b0 / a0); b->b1 = (float)(b1 / a0); b->b2 = (float)(b2 / a0);
    b->a1 = (float)(a1 / a0); b->a2 = (float)(a2 / a0);
}

static void rebuild(KPDSP *d, double fs) {
    for (int i = 0; i < KP_EQ_BANDS; i++) {
        float g = d->cur.eq_on ? d->cur.gains[i] : 0;
        d->active[i] = fabsf(g) > 0.01f && FREQS[i] < fs * 0.48;
        if (d->active[i]) set_coeffs(&d->bq[i], i == 0 ? 1 : i == KP_EQ_BANDS - 1 ? 2 : 0, fs, FREQS[i], g, 1.1);
    }
    d->preamp = d->cur.eq_on ? powf(10.0f, d->cur.preamp_db / 20.0f) : 1.0f;
    d->built_rate = fs;
}

static inline float bq_run(Biquad *b, int ch, float x) {
    float y = b->b0 * x + b->z1[ch];
    b->z1[ch] = b->b1 * x - b->a1 * y + b->z2[ch];
    b->z2[ch] = b->b2 * x - b->a2 * y;
    return y;
}

static inline float soft_clip(float x) {
    float a = fabsf(x);
    if (a <= 0.9f) return x;
    float y = 0.9f + 0.1f * tanhf((a - 0.9f) / 0.1f);
    return x < 0 ? -y : y;
}

float kp_dsp_process(KPDSP *d, float *L, float *R, int frames, int step, double fs) {
    if (d->dirty && os_unfair_lock_trylock(&d->lock)) {
        d->cur = d->pending;
        d->dirty = 0;
        os_unfair_lock_unlock(&d->lock);
        d->built_rate = 0;
    }
    if (d->built_rate != fs) rebuild(d, fs);
    int any_eq = 0;
    for (int i = 0; i < KP_EQ_BANDS; i++) any_eq |= d->active[i];
    int touch = any_eq || d->preamp != 1.0f || d->cur.night || d->cur.gain > 1.0f;
    float peak = 0;
    if (!touch) {  // bit-transparent path
        for (int i = 0; i < frames; i++) {
            float m = fmaxf(fabsf(L[i * step]), fabsf(R[i * step]));
            if (m > peak) peak = m;
        }
        return peak;
    }
    const float att = expf(-1.0f / (0.005f * (float)fs));
    const float rel = expf(-1.0f / (0.200f * (float)fs));
    const float thr_db = -26.0f, ratio = 4.0f, makeup_db = 10.0f;
    float gain = d->cur.gain > 0 ? d->cur.gain : 1.0f;
    for (int i = 0; i < frames; i++) {
        float l = L[i * step] * d->preamp, r = R[i * step] * d->preamp;
        if (any_eq) {
            for (int k = 0; k < KP_EQ_BANDS; k++) {
                if (!d->active[k]) continue;
                l = bq_run(&d->bq[k], 0, l);
                r = bq_run(&d->bq[k], 1, r);
            }
        }
        if (d->cur.night) {
            float lvl = fmaxf(fabsf(l), fabsf(r));
            float c = lvl > d->env ? att : rel;
            d->env = c * d->env + (1 - c) * lvl;
            float env_db = 20.0f * log10f(d->env + 1e-9f);
            float g_db = makeup_db;
            if (env_db > thr_db) g_db += (thr_db + (env_db - thr_db) / ratio) - env_db;
            float g = powf(10.0f, g_db / 20.0f);
            l *= g;
            r *= g;
        }
        l = soft_clip(l * gain);
        r = soft_clip(r * gain);
        L[i * step] = l;
        R[i * step] = r;
        float m = fmaxf(fabsf(l), fabsf(r));
        if (m > peak) peak = m;
    }
    return peak;
}
