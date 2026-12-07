// Umbrella header for the MediaStackC module (task 1.1): libmpv client and render APIs,
// including the local MPV_RENDER_PARAM_DRAWN_FRAME_INFO patch, and the FFmpeg libraries the
// app links directly (libavformat, libavcodec, libavutil, libswscale).
#ifndef SFV_MEDIASTACKC_H
#define SFV_MEDIASTACKC_H

#include <mpv/client.h>
#include <mpv/render.h>
#include <mpv/render_gl.h>

#include <libavformat/avformat.h>
#include <libavcodec/avcodec.h>
#include <libavutil/avutil.h>
#include <libavutil/dict.h>
#include <libavutil/display.h>
#include <libavutil/imgutils.h>
#include <libavutil/log.h>
#include <libavutil/mathematics.h>
#include <libavutil/pixdesc.h>
#include <libavutil/rational.h>
#include <libswscale/swscale.h>

#if !defined(MPV_RENDER_HAS_DRAWN_FRAME_INFO)
#error "MediaStackC needs the patched libmpv headers (MPV_RENDER_PARAM_DRAWN_FRAME_INFO)"
#endif

#endif
