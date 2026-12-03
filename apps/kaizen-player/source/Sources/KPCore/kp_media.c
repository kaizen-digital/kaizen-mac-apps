// Playback media: open, inspect, select streams, pull decoded frames, seek.
#include "kp_internal.h"
#include <math.h>
#include <stdlib.h>
#include <string.h>
#include <stdio.h>

struct KPMedia {
    AVFormatContext *ic;
    atomic_int abort_flag;
    double start;
    int vidx, aidx, sidx;
    AVCodecContext *vdec, *adec, *sdec;
    AVBufferRef *hwdev;
    int hw_active;
    AVPacket *pkt;
    AVFrame *frame;
    int eof_sent, vdone, adone;
    double vskip, askip;
    double vfps;
    // audio
    SwrContext *swr;
    int swr_rate, swr_fmt;
    AVChannelLayout swr_layout;
    double next_apts;
    KPDSP *dsp;
    // software video -> NV12
    struct SwsContext *sws;
    CVPixelBufferPoolRef pool;
    int pool_w, pool_h;
};

static int interrupt_cb(void *opaque) {
    KPMedia *m = opaque;
    return atomic_load(&m->abort_flag);
}

static double ts_to_sec(int64_t ts, AVRational tb) {
    return ts == AV_NOPTS_VALUE ? NAN : ts * av_q2d(tb);
}

KPMedia *kp_open(const char *url, char *err, int errlen) {
    static int quiet = 0;
    if (!quiet) {
        av_log_set_level(getenv("KP_VERBOSE") ? AV_LOG_INFO : AV_LOG_QUIET);
        quiet = 1;
    }
    KPMedia *m = calloc(1, sizeof(KPMedia));
    if (!m) return NULL;
    m->vidx = m->aidx = m->sidx = -1;
    m->vskip = m->askip = -1;
    m->ic = avformat_alloc_context();
    m->ic->interrupt_callback.callback = interrupt_cb;
    m->ic->interrupt_callback.opaque = m;
    AVDictionary *opts = NULL;
    if (strstr(url, "://")) {
        av_dict_set(&opts, "reconnect", "1", 0);
        av_dict_set(&opts, "reconnect_streamed", "1", 0);
        av_dict_set(&opts, "rw_timeout", "15000000", 0);
    }
    int ret = avformat_open_input(&m->ic, url, NULL, &opts);
    av_dict_free(&opts);
    if (ret < 0) {
        if (err) av_strerror(ret, err, errlen);
        free(m);
        return NULL;
    }
    ret = avformat_find_stream_info(m->ic, NULL);
    if (ret < 0) {
        if (err) av_strerror(ret, err, errlen);
        avformat_close_input(&m->ic);
        free(m);
        return NULL;
    }
    m->start = m->ic->start_time != AV_NOPTS_VALUE ? m->ic->start_time / (double)AV_TIME_BASE : 0;
    m->pkt = av_packet_alloc();
    m->frame = av_frame_alloc();
    return m;
}

static void close_decoders(KPMedia *m) {
    avcodec_free_context(&m->vdec);
    avcodec_free_context(&m->adec);
    avcodec_free_context(&m->sdec);
    swr_free(&m->swr);
    av_channel_layout_uninit(&m->swr_layout);
}

void kp_close(KPMedia *m) {
    if (!m) return;
    close_decoders(m);
    av_buffer_unref(&m->hwdev);
    av_packet_free(&m->pkt);
    av_frame_free(&m->frame);
    sws_freeContext(m->sws);
    if (m->pool) CVPixelBufferPoolRelease(m->pool);
    avformat_close_input(&m->ic);
    free(m);
}

void kp_abort(KPMedia *m, int flag) { atomic_store(&m->abort_flag, flag); }

double kp_duration(KPMedia *m) {
    if (m->ic->duration == AV_NOPTS_VALUE || m->ic->duration <= 0) return 0;
    return m->ic->duration / (double)AV_TIME_BASE;
}

const char *kp_format_name(KPMedia *m) { return m->ic->iformat ? m->ic->iformat->long_name : ""; }
int64_t kp_bit_rate(KPMedia *m) { return m->ic->bit_rate; }
int kp_stream_count(KPMedia *m) { return (int)m->ic->nb_streams; }

static const char *dict(AVDictionary *d, const char *key) {
    AVDictionaryEntry *e = av_dict_get(d, key, NULL, 0);
    return e ? e->value : NULL;
}

double kp_stream_fps(AVStream *st) {
    AVRational r = st->avg_frame_rate.num ? st->avg_frame_rate : st->r_frame_rate;
    double f = r.den ? av_q2d(r) : 0;
    return (f > 0 && f < 1000) ? f : 0;
}

int kp_rotation_of(AVStream *st) {
    const AVPacketSideData *sd = av_packet_side_data_get(st->codecpar->coded_side_data,
                                                         st->codecpar->nb_coded_side_data,
                                                         AV_PKT_DATA_DISPLAYMATRIX);
    if (!sd || sd->size < 9 * 4) return 0;
    double theta = -av_display_rotation_get((const int32_t *)sd->data);
    theta -= 360 * floor(theta / 360 + 0.9 / 360);
    int r = (int)lround(theta / 90.0) * 90;
    return ((r % 360) + 360) % 360;
}

int kp_stream_info(KPMedia *m, int i, KPStreamInfo *o) {
    if (i < 0 || i >= (int)m->ic->nb_streams) return -1;
    AVStream *st = m->ic->streams[i];
    AVCodecParameters *p = st->codecpar;
    memset(o, 0, sizeof(*o));
    o->index = i;
    switch (p->codec_type) {
        case AVMEDIA_TYPE_VIDEO: o->type = KP_VIDEO; break;
        case AVMEDIA_TYPE_AUDIO: o->type = KP_AUDIO; break;
        case AVMEDIA_TYPE_SUBTITLE: o->type = KP_SUB; break;
        default: o->type = KP_OTHER;
    }
    const AVCodecDescriptor *desc = avcodec_descriptor_get(p->codec_id);
    o->codec = desc ? desc->name : avcodec_get_name(p->codec_id);
    o->lang = dict(st->metadata, "language");
    o->title = dict(st->metadata, "title");
    if (!o->title) o->title = dict(st->metadata, "handler_name");
    o->width = p->width;
    o->height = p->height;
    o->sar = p->sample_aspect_ratio.num > 0 && p->sample_aspect_ratio.den > 0 ? av_q2d(p->sample_aspect_ratio) : 1.0;
    o->fps = kp_stream_fps(st);
    o->channels = p->ch_layout.nb_channels;
    o->sample_rate = p->sample_rate;
    o->is_default = (st->disposition & AV_DISPOSITION_DEFAULT) != 0;
    o->is_cover = (st->disposition & AV_DISPOSITION_ATTACHED_PIC) != 0;
    o->is_bitmap = desc && (desc->props & AV_CODEC_PROP_BITMAP_SUB);
    o->bit_rate = p->bit_rate;
    if (p->codec_type == AVMEDIA_TYPE_AUDIO) {
        o->lossless = desc && (desc->props & AV_CODEC_PROP_LOSSLESS) && !(desc->props & AV_CODEC_PROP_LOSSY);
        o->bits = p->bits_per_raw_sample > 0 ? p->bits_per_raw_sample : av_get_bytes_per_sample(p->format) * 8;
        if (p->format == AV_SAMPLE_FMT_FLT || p->format == AV_SAMPLE_FMT_FLTP) o->bits = o->bits ? o->bits : 32;
        if (!o->lossless) o->bits = 0;
    }
    return 0;
}

int kp_best_stream(KPMedia *m, int type) {
    enum AVMediaType t = type == KP_VIDEO ? AVMEDIA_TYPE_VIDEO : type == KP_AUDIO ? AVMEDIA_TYPE_AUDIO : AVMEDIA_TYPE_SUBTITLE;
    int best = av_find_best_stream(m->ic, t, -1, -1, NULL, 0);
    if (best >= 0 && type == KP_VIDEO && (m->ic->streams[best]->disposition & AV_DISPOSITION_ATTACHED_PIC)) {
        best = -1;
        for (unsigned i = 0; i < m->ic->nb_streams; i++) {
            AVStream *st = m->ic->streams[i];
            if (st->codecpar->codec_type == AVMEDIA_TYPE_VIDEO && !(st->disposition & AV_DISPOSITION_ATTACHED_PIC)) {
                best = (int)i;
                break;
            }
        }
    }
    return best < 0 ? -1 : best;
}

const char *kp_meta(KPMedia *m, const char *key) {
    const char *v = dict(m->ic->metadata, key);
    if (v) return v;
    for (unsigned i = 0; i < m->ic->nb_streams; i++) {
        if (m->ic->streams[i]->codecpar->codec_type != AVMEDIA_TYPE_AUDIO) continue;
        v = dict(m->ic->streams[i]->metadata, key);
        if (v) return v;
    }
    return NULL;
}

int kp_cover(KPMedia *m, const uint8_t **data, int *size) {
    for (unsigned i = 0; i < m->ic->nb_streams; i++) {
        AVStream *st = m->ic->streams[i];
        if ((st->disposition & AV_DISPOSITION_ATTACHED_PIC) && st->attached_pic.size > 0) {
            *data = st->attached_pic.data;
            *size = st->attached_pic.size;
            return 1;
        }
    }
    return 0;
}

int kp_chapter_count(KPMedia *m) { return (int)m->ic->nb_chapters; }

double kp_chapter_start(KPMedia *m, int i) {
    if (i < 0 || i >= (int)m->ic->nb_chapters) return 0;
    AVChapter *c = m->ic->chapters[i];
    return c->start * av_q2d(c->time_base) - m->start;
}

const char *kp_chapter_title(KPMedia *m, int i) {
    if (i < 0 || i >= (int)m->ic->nb_chapters) return NULL;
    return dict(m->ic->chapters[i]->metadata, "title");
}

int kp_rotation(KPMedia *m) {
    return m->vidx >= 0 ? kp_rotation_of(m->ic->streams[m->vidx]) : 0;
}

static enum AVPixelFormat get_hw_format(AVCodecContext *ctx, const enum AVPixelFormat *fmts) {
    KPMedia *m = ctx->opaque;
    for (const enum AVPixelFormat *p = fmts; *p != AV_PIX_FMT_NONE; p++) {
        if (*p == AV_PIX_FMT_VIDEOTOOLBOX) {
            if (m) m->hw_active = 1;
            return *p;
        }
    }
    if (m) m->hw_active = 0;
    for (const enum AVPixelFormat *p = fmts; *p != AV_PIX_FMT_NONE; p++) {
        const AVPixFmtDescriptor *d = av_pix_fmt_desc_get(*p);
        if (d && !(d->flags & AV_PIX_FMT_FLAG_HWACCEL)) return *p;
    }
    return fmts[0];
}

static AVCodecContext *open_decoder(KPMedia *m, int idx, int hw) {
    if (idx < 0 || idx >= (int)m->ic->nb_streams) return NULL;
    AVStream *st = m->ic->streams[idx];
    const AVCodec *codec = avcodec_find_decoder(st->codecpar->codec_id);
    if (!codec) return NULL;
    AVCodecContext *ctx = avcodec_alloc_context3(codec);
    if (!ctx) return NULL;
    if (avcodec_parameters_to_context(ctx, st->codecpar) < 0) {
        avcodec_free_context(&ctx);
        return NULL;
    }
    ctx->pkt_timebase = st->time_base;
    ctx->opaque = m;
    if (codec->type == AVMEDIA_TYPE_VIDEO) {
        ctx->thread_count = 0;
        ctx->thread_type = FF_THREAD_FRAME | FF_THREAD_SLICE;
        if (hw) {
            if (!m->hwdev) av_hwdevice_ctx_create(&m->hwdev, AV_HWDEVICE_TYPE_VIDEOTOOLBOX, NULL, NULL, 0);
            if (m->hwdev) {
                ctx->hw_device_ctx = av_buffer_ref(m->hwdev);
                ctx->get_format = get_hw_format;
            }
        }
    }
    if (avcodec_open2(ctx, codec, NULL) < 0) {
        avcodec_free_context(&ctx);
        return NULL;
    }
    return ctx;
}

int kp_select(KPMedia *m, int video, int audio, int sub, int allow_hw) {
    close_decoders(m);
    m->hw_active = 0;
    m->vidx = m->aidx = m->sidx = -1;
    m->vdec = open_decoder(m, video, allow_hw);
    if (m->vdec) m->vidx = video;
    m->adec = open_decoder(m, audio, 0);
    if (m->adec) m->aidx = audio;
    m->sdec = open_decoder(m, sub, 0);
    if (m->sdec) m->sidx = sub;
    m->vfps = m->vidx >= 0 ? kp_stream_fps(m->ic->streams[m->vidx]) : 0;
    for (unsigned i = 0; i < m->ic->nb_streams; i++) {
        int keep = (int)i == m->vidx || (int)i == m->aidx || (int)i == m->sidx;
        m->ic->streams[i]->discard = keep ? AVDISCARD_DEFAULT : AVDISCARD_ALL;
    }
    m->eof_sent = 0;
    m->vdone = m->vdec == NULL;
    m->adone = m->adec == NULL;
    return (m->vdec ? 1 : 0) | (m->adec ? 2 : 0) | (m->sdec ? 4 : 0);
}

int kp_hw_active(KPMedia *m) { return m->hw_active; }

void kp_attach_dsp(KPMedia *m, KPDSP *dsp) { m->dsp = dsp; }

int kp_seek(KPMedia *m, double t, int accurate) {
    if (t < 0) t = 0;
    int64_t ts = (int64_t)((t + m->start) * AV_TIME_BASE);
    int ret = avformat_seek_file(m->ic, -1, INT64_MIN, ts, ts, 0);
    if (ret < 0) ret = av_seek_frame(m->ic, -1, ts, AVSEEK_FLAG_BACKWARD);
    if (m->vdec) avcodec_flush_buffers(m->vdec);
    if (m->adec) avcodec_flush_buffers(m->adec);
    if (m->sdec) avcodec_flush_buffers(m->sdec);
    swr_free(&m->swr);
    av_channel_layout_uninit(&m->swr_layout);
    if (m->dsp) kp_dsp_reset(m->dsp);
    m->eof_sent = 0;
    m->vdone = m->vdec == NULL;
    m->adone = m->adec == NULL;
    m->vskip = accurate ? t : -1;
    m->askip = accurate ? t : -1;
    m->next_apts = t;
    return ret;
}

// ---------- video ----------

static void set_color_attachments(CVPixelBufferRef pb, const AVFrame *f) {
    CFStringRef matrix = (f->colorspace == AVCOL_SPC_BT470BG || f->colorspace == AVCOL_SPC_SMPTE170M ||
                          (f->colorspace == AVCOL_SPC_UNSPECIFIED && f->height < 720))
                             ? kCVImageBufferYCbCrMatrix_ITU_R_601_4
                             : kCVImageBufferYCbCrMatrix_ITU_R_709_2;
    CVBufferSetAttachment(pb, kCVImageBufferYCbCrMatrixKey, matrix, kCVAttachmentMode_ShouldPropagate);
    CVBufferSetAttachment(pb, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2, kCVAttachmentMode_ShouldPropagate);
    CVBufferSetAttachment(pb, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_709_2, kCVAttachmentMode_ShouldPropagate);
}

static int ensure_pool(KPMedia *m, int w, int h) {
    if (m->pool && m->pool_w == w && m->pool_h == h) return 0;
    if (m->pool) CVPixelBufferPoolRelease(m->pool);
    m->pool = NULL;
    int fmt = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange;
    CFNumberRef cf_fmt = CFNumberCreate(NULL, kCFNumberIntType, &fmt);
    CFNumberRef cf_w = CFNumberCreate(NULL, kCFNumberIntType, &w);
    CFNumberRef cf_h = CFNumberCreate(NULL, kCFNumberIntType, &h);
    CFDictionaryRef iosurf = CFDictionaryCreate(NULL, NULL, NULL, 0, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
    const void *keys[] = {kCVPixelBufferPixelFormatTypeKey, kCVPixelBufferWidthKey, kCVPixelBufferHeightKey,
                          kCVPixelBufferIOSurfacePropertiesKey, kCVPixelBufferMetalCompatibilityKey};
    const void *vals[] = {cf_fmt, cf_w, cf_h, iosurf, kCFBooleanTrue};
    CFDictionaryRef attrs = CFDictionaryCreate(NULL, keys, vals, 5, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
    CVReturn r = CVPixelBufferPoolCreate(NULL, NULL, attrs, &m->pool);
    CFRelease(attrs);
    CFRelease(iosurf);
    CFRelease(cf_fmt);
    CFRelease(cf_w);
    CFRelease(cf_h);
    if (r != kCVReturnSuccess) return -1;
    m->pool_w = w;
    m->pool_h = h;
    return 0;
}

static CVPixelBufferRef sw_to_pixbuf(KPMedia *m, AVFrame *f) {
    int w = f->width & ~1, h = f->height & ~1;
    if (w <= 0 || h <= 0 || ensure_pool(m, w, h) < 0) return NULL;
    CVPixelBufferRef pb = NULL;
    if (CVPixelBufferPoolCreatePixelBuffer(NULL, m->pool, &pb) != kCVReturnSuccess) return NULL;
    m->sws = sws_getCachedContext(m->sws, f->width, f->height, f->format, w, h, AV_PIX_FMT_NV12,
                                  SWS_BILINEAR, NULL, NULL, NULL);
    if (!m->sws) {
        CVPixelBufferRelease(pb);
        return NULL;
    }
    CVPixelBufferLockBaseAddress(pb, 0);
    uint8_t *dst[4] = {CVPixelBufferGetBaseAddressOfPlane(pb, 0), CVPixelBufferGetBaseAddressOfPlane(pb, 1), NULL, NULL};
    int stride[4] = {(int)CVPixelBufferGetBytesPerRowOfPlane(pb, 0), (int)CVPixelBufferGetBytesPerRowOfPlane(pb, 1), 0, 0};
    sws_scale(m->sws, (const uint8_t *const *)f->data, f->linesize, 0, f->height, dst, stride);
    CVPixelBufferUnlockBaseAddress(pb, 0);
    set_color_attachments(pb, f);
    return pb;
}

static int emit_video(KPMedia *m, AVFrame *f, KPFrame *out) {
    AVStream *st = m->ic->streams[m->vidx];
    double pts = ts_to_sec(f->best_effort_timestamp, st->time_base) - m->start;
    double dur = f->duration > 0 ? f->duration * av_q2d(st->time_base) : (m->vfps > 0 ? 1.0 / m->vfps : 1.0 / 30);
    if (isnan(pts)) return 0;
    if (m->vskip >= 0) {
        if (pts + dur * 0.5 < m->vskip) return 0;
        m->vskip = -1;
    }
    CVPixelBufferRef pb = NULL;
    if (f->format == AV_PIX_FMT_VIDEOTOOLBOX) {
        pb = (CVPixelBufferRef)f->data[3];
        if (pb) CVPixelBufferRetain(pb);
    } else {
        pb = sw_to_pixbuf(m, f);
    }
    if (!pb) return 0;
    if (f->sample_aspect_ratio.num > 0 && f->sample_aspect_ratio.num != f->sample_aspect_ratio.den) {
        CFNumberRef hs = CFNumberCreate(NULL, kCFNumberIntType, &f->sample_aspect_ratio.num);
        CFNumberRef vs = CFNumberCreate(NULL, kCFNumberIntType, &f->sample_aspect_ratio.den);
        const void *k[] = {kCVImageBufferPixelAspectRatioHorizontalSpacingKey, kCVImageBufferPixelAspectRatioVerticalSpacingKey};
        const void *v[] = {hs, vs};
        CFDictionaryRef d = CFDictionaryCreate(NULL, k, v, 2, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
        CVBufferSetAttachment(pb, kCVImageBufferPixelAspectRatioKey, d, kCVAttachmentMode_ShouldPropagate);
        CFRelease(d);
        CFRelease(hs);
        CFRelease(vs);
    }
    out->kind = KP_FRAME_VIDEO;
    out->pts = pts;
    out->duration = dur;
    out->pixbuf = (void *)pb;
    return 1;
}

// ---------- audio ----------

static int ensure_swr(KPMedia *m, AVFrame *f) {
    if (m->swr && m->swr_rate == f->sample_rate && m->swr_fmt == f->format &&
        !av_channel_layout_compare(&m->swr_layout, &f->ch_layout))
        return 0;
    swr_free(&m->swr);
    av_channel_layout_uninit(&m->swr_layout);
    AVChannelLayout in = {0};
    av_channel_layout_copy(&in, &f->ch_layout);
    if (in.order == AV_CHANNEL_ORDER_UNSPEC) {
        int n = in.nb_channels > 0 ? in.nb_channels : 2;
        av_channel_layout_uninit(&in);
        av_channel_layout_default(&in, n);
    }
    AVChannelLayout out = AV_CHANNEL_LAYOUT_STEREO;
    int ret = swr_alloc_set_opts2(&m->swr, &out, AV_SAMPLE_FMT_FLT, f->sample_rate, &in, f->format, f->sample_rate, 0, NULL);
    av_channel_layout_uninit(&in);
    if (ret < 0 || swr_init(m->swr) < 0) {
        swr_free(&m->swr);
        return -1;
    }
    m->swr_rate = f->sample_rate;
    m->swr_fmt = f->format;
    av_channel_layout_copy(&m->swr_layout, &f->ch_layout);
    return 0;
}

static int emit_audio(KPMedia *m, AVFrame *f, KPFrame *out) {
    if (f->sample_rate <= 0 || ensure_swr(m, f) < 0) return 0;
    AVStream *st = m->ic->streams[m->aidx];
    double pts = ts_to_sec(f->best_effort_timestamp, st->time_base) - m->start;
    if (isnan(pts) || fabs(pts - m->next_apts) < 0.04) pts = m->next_apts;
    int cap = swr_get_out_samples(m->swr, f->nb_samples) + 32;
    float *buf = malloc(sizeof(float) * KP_OUT_CHANNELS * cap);
    if (!buf) return 0;
    uint8_t *outp[1] = {(uint8_t *)buf};
    int n = swr_convert(m->swr, outp, cap, (const uint8_t *const *)f->extended_data, f->nb_samples);
    if (n <= 0) {
        free(buf);
        return 0;
    }
    double dur = n / (double)f->sample_rate;
    m->next_apts = pts + dur;
    if (m->askip >= 0) {
        if (pts + dur <= m->askip) {
            free(buf);
            return 0;
        }
        m->askip = -1;
    }
    out->kind = KP_FRAME_AUDIO;
    out->pts = pts;
    out->duration = dur;
    out->samples = buf;
    out->nb_samples = n;
    out->sample_rate = f->sample_rate;
    if (m->dsp) {
        out->peak = kp_dsp_process(m->dsp, buf, buf + 1, n, 2, f->sample_rate);
    } else {
        float pk = 0;
        for (int i = 0; i < n * 2; i++) { float a = fabsf(buf[i]); if (a > pk) pk = a; }
        out->peak = pk;
    }
    return 1;
}

// ---------- subtitles ----------

static void append(char **buf, size_t *len, size_t *cap, const char *s, size_t n) {
    if (*len + n + 1 > *cap) {
        size_t nc = (*cap + n + 64) * 2;
        char *nb = realloc(*buf, nc);
        if (!nb) return;
        *buf = nb;
        *cap = nc;
    }
    memcpy(*buf + *len, s, n);
    *len += n;
    (*buf)[*len] = 0;
}

static void ass_text(const char *ass, char **buf, size_t *len, size_t *cap) {
    const char *p = ass;
    int commas = 0;
    while (*p && commas < 8) {
        if (*p == ',') commas++;
        p++;
    }
    if (commas < 8) p = ass;
    while (*p) {
        if (*p == '{') {
            const char *e = strchr(p, '}');
            if (!e) break;
            p = e + 1;
        } else if (p[0] == '\\' && (p[1] == 'N' || p[1] == 'n')) {
            append(buf, len, cap, "\n", 1);
            p += 2;
        } else if (p[0] == '\\' && p[1] == 'h') {
            append(buf, len, cap, " ", 1);
            p += 2;
        } else if (*p == '\r') {
            p++;
        } else {
            append(buf, len, cap, p, 1);
            p++;
        }
    }
}

static int emit_subtitle(KPMedia *m, AVPacket *pkt, KPFrame *out) {
    AVSubtitle sub;
    int got = 0;
    if (avcodec_decode_subtitle2(m->sdec, &sub, &got, pkt) < 0 || !got) return 0;
    AVStream *st = m->ic->streams[m->sidx];
    double base = sub.pts != AV_NOPTS_VALUE ? sub.pts / (double)AV_TIME_BASE - m->start
                                            : ts_to_sec(pkt->pts, st->time_base) - m->start;
    if (isnan(base)) base = 0;
    double s = base + sub.start_display_time / 1000.0;
    double e = -1;
    if (sub.end_display_time > 0 && sub.end_display_time != UINT32_MAX)
        e = base + sub.end_display_time / 1000.0;
    else if (pkt->duration > 0)
        e = s + pkt->duration * av_q2d(st->time_base);
    out->pts = s;
    out->duration = e > s ? e - s : -1;

    int has_bitmap = 0;
    for (unsigned i = 0; i < sub.num_rects; i++)
        if (sub.rects[i]->type == SUBTITLE_BITMAP && sub.rects[i]->w > 0) has_bitmap = 1;

    if (has_bitmap) {
        int x0 = INT32_MAX, y0 = INT32_MAX, x1 = 0, y1 = 0;
        for (unsigned i = 0; i < sub.num_rects; i++) {
            AVSubtitleRect *r = sub.rects[i];
            if (r->type != SUBTITLE_BITMAP || r->w <= 0) continue;
            if (r->x < x0) x0 = r->x;
            if (r->y < y0) y0 = r->y;
            if (r->x + r->w > x1) x1 = r->x + r->w;
            if (r->y + r->h > y1) y1 = r->y + r->h;
        }
        int w = x1 - x0, h = y1 - y0;
        uint8_t *rgba = calloc((size_t)w * h, 4);
        if (rgba) {
            for (unsigned i = 0; i < sub.num_rects; i++) {
                AVSubtitleRect *r = sub.rects[i];
                if (r->type != SUBTITLE_BITMAP || r->w <= 0) continue;
                const uint32_t *pal = (const uint32_t *)r->data[1];
                for (int yy = 0; yy < r->h; yy++) {
                    for (int xx = 0; xx < r->w; xx++) {
                        uint32_t c = pal[r->data[0][yy * r->linesize[0] + xx]];  // ARGB in native order
                        uint8_t *d = rgba + (((size_t)(r->y - y0 + yy) * w) + (r->x - x0 + xx)) * 4;
                        d[0] = (c >> 16) & 0xff;
                        d[1] = (c >> 8) & 0xff;
                        d[2] = c & 0xff;
                        d[3] = (c >> 24) & 0xff;
                    }
                }
            }
            out->kind = KP_FRAME_SUBBITMAP;
            out->rgba = rgba;
            out->x = x0;
            out->y = y0;
            out->w = w;
            out->h = h;
            out->canvas_w = m->sdec->width > 0 ? m->sdec->width : (m->vdec ? m->vdec->width : w);
            out->canvas_h = m->sdec->height > 0 ? m->sdec->height : (m->vdec ? m->vdec->height : h);
        }
    } else {
        char *buf = NULL;
        size_t len = 0, cap = 0;
        append(&buf, &len, &cap, "", 0);
        for (unsigned i = 0; i < sub.num_rects; i++) {
            AVSubtitleRect *r = sub.rects[i];
            if (len > 0) append(&buf, &len, &cap, "\n", 1);
            if (r->type == SUBTITLE_ASS && r->ass) ass_text(r->ass, &buf, &len, &cap);
            else if (r->type == SUBTITLE_TEXT && r->text) append(&buf, &len, &cap, r->text, strlen(r->text));
        }
        out->kind = KP_FRAME_SUBTEXT;
        out->text = buf;
    }
    avsubtitle_free(&sub);
    return out->kind != 0;
}

// ---------- pull loop ----------

int kp_next(KPMedia *m, KPFrame *out) {
    memset(out, 0, sizeof(*out));
    for (;;) {
        if (atomic_load(&m->abort_flag)) return -1;
        if (m->vdec && !m->vdone) {
            int r = avcodec_receive_frame(m->vdec, m->frame);
            if (r == 0) {
                int ok = emit_video(m, m->frame, out);
                av_frame_unref(m->frame);
                if (ok) return 1;
                continue;
            }
            if (r == AVERROR_EOF) m->vdone = 1;
        }
        if (m->adec && !m->adone) {
            int r = avcodec_receive_frame(m->adec, m->frame);
            if (r == 0) {
                int ok = emit_audio(m, m->frame, out);
                av_frame_unref(m->frame);
                if (ok) return 1;
                continue;
            }
            if (r == AVERROR_EOF) m->adone = 1;
        }
        if (m->eof_sent) {
            if (m->vdone && m->adone) return 0;
            // decoders still draining but returned EAGAIN: treat as finished
            m->vdone = m->adone = 1;
            return 0;
        }
        int r = av_read_frame(m->ic, m->pkt);
        if (r < 0) {
            if (r == AVERROR_EXIT || atomic_load(&m->abort_flag)) return -1;
            if (r == AVERROR(EAGAIN)) continue;
            m->eof_sent = 1;
            if (m->vdec) avcodec_send_packet(m->vdec, NULL);
            if (m->adec) avcodec_send_packet(m->adec, NULL);
            continue;
        }
        int idx = m->pkt->stream_index;
        if (idx == m->vidx) {
            avcodec_send_packet(m->vdec, m->pkt);
        } else if (idx == m->aidx) {
            avcodec_send_packet(m->adec, m->pkt);
        } else if (idx == m->sidx) {
            int ok = emit_subtitle(m, m->pkt, out);
            av_packet_unref(m->pkt);
            if (ok) return 1;
            continue;
        }
        av_packet_unref(m->pkt);
    }
}

void kp_frame_free(KPFrame *f) {
    if (f->pixbuf) CVPixelBufferRelease((CVPixelBufferRef)f->pixbuf);
    free(f->samples);
    free(f->text);
    free(f->rgba);
    memset(f, 0, sizeof(*f));
}

void kp_free(void *p) { free(p); }
