// Kaizen Player decoding core: a thin C layer over FFmpeg (libavformat/libavcodec).
// Swift owns timing and rendering; this layer only demuxes, decodes and converts.
#ifndef KP_CORE_H
#define KP_CORE_H

#include <stdint.h>

typedef struct KPMedia KPMedia;
typedef struct KPThumb KPThumb;
typedef struct KPDSP KPDSP;

#define KP_EQ_BANDS 10

enum { KP_VIDEO = 0, KP_AUDIO = 1, KP_SUB = 2, KP_OTHER = 3 };
enum { KP_FRAME_VIDEO = 1, KP_FRAME_AUDIO = 2, KP_FRAME_SUBTEXT = 3, KP_FRAME_SUBBITMAP = 4 };
#define KP_OUT_CHANNELS 2

typedef struct {
    int index;
    int type;            // KP_VIDEO / KP_AUDIO / KP_SUB / KP_OTHER
    const char *codec;   // owned by the media, valid until kp_close
    const char *lang;    // may be NULL
    const char *title;   // may be NULL
    int width, height;
    double sar;          // sample (pixel) aspect ratio, 1 when square
    double fps;
    int channels, sample_rate;
    int is_default, is_bitmap, is_cover;
    int lossless;        // audio: lossless codec (FLAC, ALAC, WAV/PCM, APE, WavPack...)
    int bits;            // audio: bits per sample of the source, 0 if unknown
    int64_t bit_rate;
} KPStreamInfo;

typedef struct {
    int kind;            // KP_FRAME_*
    double pts;          // seconds from the start of the media
    double duration;     // seconds; subtitles: -1 when the end is not known yet
    void *pixbuf;        // video: CVPixelBufferRef, +1 retained, Swift takes ownership
    float *samples;      // audio: interleaved float32 stereo at sample_rate (the source's own rate)
    int nb_samples;
    int sample_rate;
    float peak;          // audio: peak level 0..1 after processing
    char *text;          // subtitle text (UTF-8), "" means "clear"
    uint8_t *rgba;       // bitmap subtitle, straight RGBA, w*h*4
    int x, y, w, h, canvas_w, canvas_h;
} KPFrame;

// Playback media
KPMedia *kp_open(const char *url, char *err, int errlen);
void kp_close(KPMedia *m);
void kp_abort(KPMedia *m, int flag);          // interrupts blocking reads (network)
double kp_duration(KPMedia *m);
const char *kp_format_name(KPMedia *m);
int64_t kp_bit_rate(KPMedia *m);
int kp_stream_count(KPMedia *m);
int kp_stream_info(KPMedia *m, int i, KPStreamInfo *out);
int kp_best_stream(KPMedia *m, int type);
const char *kp_meta(KPMedia *m, const char *key);
int kp_cover(KPMedia *m, const uint8_t **data, int *size);
int kp_chapter_count(KPMedia *m);
double kp_chapter_start(KPMedia *m, int i);
const char *kp_chapter_title(KPMedia *m, int i);
int kp_rotation(KPMedia *m);                  // clockwise degrees: 0/90/180/270
int kp_select(KPMedia *m, int video, int audio, int sub, int allow_hw);
int kp_hw_active(KPMedia *m);
int kp_seek(KPMedia *m, double seconds, int accurate);
int kp_next(KPMedia *m, KPFrame *f);          // 1 frame, 0 end of media, <0 error/aborted
void kp_frame_free(KPFrame *f);
void kp_attach_dsp(KPMedia *m, KPDSP *dsp);   // DSP applied to decoded audio (not owned)

// Audio processing: 10-band EQ + preamp, night-mode compressor, gain above 100%, soft clip.
// configure() may be called from any thread; process() runs on the audio thread and never blocks.
KPDSP *kp_dsp_create(void);
void kp_dsp_free(KPDSP *d);
void kp_dsp_configure(KPDSP *d, int eq_on, const float *gains_db, float preamp_db, int night, float gain);
void kp_dsp_reset(KPDSP *d);
float kp_dsp_process(KPDSP *d, float *left, float *right, int frames, int step, double sample_rate); // returns peak
int kp_dsp_is_transparent(KPDSP *d);

// Thumbnails and snapshots (software decode, independent of playback)
KPThumb *kp_thumb_open(const char *url);
void kp_thumb_close(KPThumb *t);
int kp_thumb_rotation(KPThumb *t);
// Returns malloc'd BGRA pixels (free with kp_free), or NULL.
uint8_t *kp_thumb_at(KPThumb *t, double seconds, int max_width, int accurate, int *w, int *h, int *stride);
void kp_free(void *p);

#endif
