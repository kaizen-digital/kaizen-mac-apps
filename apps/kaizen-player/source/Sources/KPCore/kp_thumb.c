// Thumbnails for the seek-bar preview and library, plus full-resolution snapshots.
// Software decoding on its own demuxer so it never disturbs playback.
#include "kp_internal.h"
#include <math.h>
#include <stdlib.h>
#include <string.h>

struct KPThumb {
    AVFormatContext *ic;
    AVCodecContext *dec;
    AVPacket *pkt;
    AVFrame *frame;
    struct SwsContext *sws;
    int idx;
    double start;
};

KPThumb *kp_thumb_open(const char *url) {
    KPThumb *t = calloc(1, sizeof(KPThumb));
    if (!t) return NULL;
    if (avformat_open_input(&t->ic, url, NULL, NULL) < 0) goto fail;
    if (avformat_find_stream_info(t->ic, NULL) < 0) goto fail;
    t->idx = -1;
    for (unsigned i = 0; i < t->ic->nb_streams; i++) {
        AVStream *st = t->ic->streams[i];
        if (st->codecpar->codec_type == AVMEDIA_TYPE_VIDEO && !(st->disposition & AV_DISPOSITION_ATTACHED_PIC)) {
            int best = av_find_best_stream(t->ic, AVMEDIA_TYPE_VIDEO, -1, -1, NULL, 0);
            t->idx = (best >= 0 && !(t->ic->streams[best]->disposition & AV_DISPOSITION_ATTACHED_PIC)) ? best : (int)i;
            break;
        }
    }
    if (t->idx < 0) goto fail;
    for (unsigned i = 0; i < t->ic->nb_streams; i++)
        t->ic->streams[i]->discard = (int)i == t->idx ? AVDISCARD_DEFAULT : AVDISCARD_ALL;
    AVStream *st = t->ic->streams[t->idx];
    const AVCodec *codec = avcodec_find_decoder(st->codecpar->codec_id);
    if (!codec) goto fail;
    t->dec = avcodec_alloc_context3(codec);
    avcodec_parameters_to_context(t->dec, st->codecpar);
    t->dec->pkt_timebase = st->time_base;
    t->dec->thread_count = 0;
    if (avcodec_open2(t->dec, codec, NULL) < 0) goto fail;
    t->start = t->ic->start_time != AV_NOPTS_VALUE ? t->ic->start_time / (double)AV_TIME_BASE : 0;
    t->pkt = av_packet_alloc();
    t->frame = av_frame_alloc();
    return t;
fail:
    kp_thumb_close(t);
    return NULL;
}

void kp_thumb_close(KPThumb *t) {
    if (!t) return;
    avcodec_free_context(&t->dec);
    av_packet_free(&t->pkt);
    av_frame_free(&t->frame);
    sws_freeContext(t->sws);
    avformat_close_input(&t->ic);
    free(t);
}

int kp_thumb_rotation(KPThumb *t) { return kp_rotation_of(t->ic->streams[t->idx]); }

static uint8_t *to_bgra(KPThumb *t, AVFrame *f, int max_w, int accurate, int *ow, int *oh, int *ostride) {
    double sar = f->sample_aspect_ratio.num > 0 ? av_q2d(f->sample_aspect_ratio) : 1.0;
    double disp_w = f->width * sar;
    int w = (int)lround(disp_w), h = f->height;
    if (max_w > 0 && w > max_w) {
        h = (int)lround(h * (double)max_w / w);
        w = max_w;
    }
    w = w < 2 ? 2 : w;
    h = h < 2 ? 2 : h;
    t->sws = sws_getCachedContext(t->sws, f->width, f->height, f->format, w, h, AV_PIX_FMT_BGRA,
                                  accurate ? SWS_BICUBIC : SWS_BILINEAR, NULL, NULL, NULL);
    if (!t->sws) return NULL;
    int stride = w * 4;
    uint8_t *buf = malloc((size_t)stride * h);
    if (!buf) return NULL;
    uint8_t *dst[4] = {buf, NULL, NULL, NULL};
    int dst_stride[4] = {stride, 0, 0, 0};
    sws_scale(t->sws, (const uint8_t *const *)f->data, f->linesize, 0, f->height, dst, dst_stride);
    *ow = w;
    *oh = h;
    *ostride = stride;
    return buf;
}

uint8_t *kp_thumb_at(KPThumb *t, double sec, int max_w, int accurate, int *w, int *h, int *stride) {
    if (!t) return NULL;
    AVStream *st = t->ic->streams[t->idx];
    int64_t ts = (int64_t)((sec + t->start) * AV_TIME_BASE);
    if (avformat_seek_file(t->ic, -1, INT64_MIN, ts, ts, 0) < 0)
        av_seek_frame(t->ic, -1, ts, AVSEEK_FLAG_BACKWARD);
    avcodec_flush_buffers(t->dec);
    t->dec->skip_frame = accurate ? AVDISCARD_DEFAULT : AVDISCARD_NONKEY;
    t->dec->skip_loop_filter = accurate ? AVDISCARD_DEFAULT : AVDISCARD_ALL;
    int have = 0, eof = 0, packets = 0;
    const int max_packets = accurate ? 4000 : 600;
    while (packets < max_packets) {
        int r = avcodec_receive_frame(t->dec, t->frame);
        if (r == 0) {
            double pts = t->frame->best_effort_timestamp == AV_NOPTS_VALUE ? sec
                         : t->frame->best_effort_timestamp * av_q2d(st->time_base) - t->start;
            have = 1;
            if (!accurate || pts >= sec - 0.02) break;
            continue;
        }
        if (r == AVERROR_EOF) break;
        if (eof) break;
        r = av_read_frame(t->ic, t->pkt);
        if (r < 0) {
            eof = 1;
            avcodec_send_packet(t->dec, NULL);
            continue;
        }
        if (t->pkt->stream_index == t->idx) {
            avcodec_send_packet(t->dec, t->pkt);
            packets++;
        }
        av_packet_unref(t->pkt);
    }
    if (!have) return NULL;
    uint8_t *out = to_bgra(t, t->frame, max_w, accurate, w, h, stride);
    av_frame_unref(t->frame);
    return out;
}
