#ifndef KP_INTERNAL_H
#define KP_INTERNAL_H

#include "kp_core.h"
#include <libavformat/avformat.h>
#include <libavcodec/avcodec.h>
#include <libavutil/avutil.h>
#include <libavutil/display.h>
#include <libavutil/channel_layout.h>
#include <libavutil/hwcontext.h>
#include <libavutil/pixdesc.h>
#include <libswresample/swresample.h>
#include <libswscale/swscale.h>
#include <CoreVideo/CoreVideo.h>
#include <stdatomic.h>


int kp_rotation_of(AVStream *st);
double kp_stream_fps(AVStream *st);

#endif
