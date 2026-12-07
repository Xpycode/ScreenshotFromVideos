// MKVReaderShim: exact picture reads from a local Matroska file through FFmpeg (direct-MKV task 2.1).
// Ported from scripts/tests/mkv-spike/reader/reader.c (experiment task 2.2), with these changes:
//   - the clip clock is the source PTS (mpv rebase-start-time=no), so no container-start offset;
//   - only the Matroska demuxer is used (no format probing, no playlists) over the `file` protocol;
//   - H.264 8-bit only; other moving-picture codecs are refused by name;
//   - each decoded frame carries the decode index of its packet (AV_CODEC_FLAG_COPY_OPAQUE), so
//     identity never depends on matching timestamps, and equal-PTS pictures stay distinct;
//   - orientation (display matrix) and pixel aspect are applied, with an optional bounded size;
//   - in-order reads may continue decoding instead of seeking;
//   - a cut or damaged file indexes its readable prefix and reports itself as truncated.
#include "MKVReaderShim.h"

#include <limits.h>
#include <math.h>
#include <stdatomic.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include <libavcodec/avcodec.h>
#include <libavformat/avformat.h>
#include <libavutil/avutil.h>
#include <libavutil/dict.h>
#include <libavutil/display.h>
#include <libavutil/imgutils.h>
#include <libavutil/mathematics.h>
#include <libavutil/pixdesc.h>
#include <libswscale/swscale.h>

// Hard ceilings so a hostile or corrupt file cannot make the index or a picture grow without bound.
#define MAX_INDEX_PACKETS (8 * 1000 * 1000)
#define MAX_DIMENSION 16384

// ---- live-object counters ------------------------------------------------------------------

static _Atomic int32_t g_readers, g_format_ctx, g_codec_ctx, g_frames, g_packets, g_sws_ctx, g_buffers;

MKVRLive mkvr_live(void) {
    return (MKVRLive){ atomic_load(&g_readers), atomic_load(&g_format_ctx), atomic_load(&g_codec_ctx),
                       atomic_load(&g_frames), atomic_load(&g_packets), atomic_load(&g_sws_ctx),
                       atomic_load(&g_buffers) };
}

static AVFrame *frame_alloc(void) { AVFrame *f = av_frame_alloc(); if (f) atomic_fetch_add(&g_frames, 1); return f; }
static void frame_free(AVFrame **f) { if (*f) { av_frame_free(f); atomic_fetch_sub(&g_frames, 1); } }
static AVPacket *packet_alloc(void) { AVPacket *p = av_packet_alloc(); if (p) atomic_fetch_add(&g_packets, 1); return p; }
static void packet_free(AVPacket **p) { if (*p) { av_packet_free(p); atomic_fetch_sub(&g_packets, 1); } }
static uint8_t *buffer_alloc(size_t n) { uint8_t *b = malloc(n); if (b) atomic_fetch_add(&g_buffers, 1); return b; }

void mkvr_rgba_free(void *rgba, size_t bytes) {
    (void)bytes;
    if (rgba) { free(rgba); atomic_fetch_sub(&g_buffers, 1); }
}

void mkvr_picture_free(MKVRPicture *p) {
    if (p && p->rgba) { mkvr_rgba_free(p->rgba, p->bytes); p->rgba = NULL; }
}

const char *mkvr_status_name(MKVRStatus s) {
    switch (s) {
    case MKVR_OK: return "OK";
    case MKVR_ERR_BAD_ARG: return "bad argument";
    case MKVR_ERR_OPEN: return "not a readable Matroska file";
    case MKVR_ERR_NO_VIDEO: return "no video track";
    case MKVR_ERR_AUDIO_ONLY: return "audio only";
    case MKVR_ERR_UNSUPPORTED: return "unsupported codec";
    case MKVR_ERR_TRACK_CHANGED: return "the video track changed since the file was opened";
    case MKVR_ERR_NO_INDEX: return "no frame index";
    case MKVR_ERR_INDEX: return "the video track has no readable timeline";
    case MKVR_ERR_ORDINAL_RANGE: return "frame outside the video";
    case MKVR_ERR_SEEK: return "seek failed";
    case MKVR_ERR_INDEX_DRIFT: return "the file no longer matches its frame index";
    case MKVR_ERR_DECODE: return "decoder error";
    case MKVR_ERR_NOT_FOUND: return "the picture is missing from the stream";
    case MKVR_ERR_CANCELLED: return "cancelled";
    case MKVR_ERR_CACHE_LIMIT: return "decoded-picture cache limit reached";
    case MKVR_ERR_CONVERT: return "colour conversion failed";
    case MKVR_ERR_NOMEM: return "out of memory";
    }
    return "unknown status";
}

// ---- reader ------------------------------------------------------------------------------

struct MKVRReader {
    char *url;               // "file:" + path
    AVFormatContext *fmt;
    AVCodecContext *dec;
    int sidx;
    MKVRInfo info;
    int pre_width, pre_height;  // pixel-aspect corrected size before orientation

    MKVREntry *e;            // presentation order
    int32_t *dorder;         // decode index -> presentation ordinal
    int64_t n;
    int indexed;
    MKVRIndexInfo ix;
    int read_started;        // the demuxer is no longer at the start of the file

    // Decode position, valid between in-order reads.
    int seq_valid;
    int64_t seq_last_ord;
    int64_t next_di;         // decode index of the next packet to send
    int landed;
    int eof;

    size_t max_cache, cache_now, cache_peak, cache_peak_read;
};

static MKVRStatus cache_add(MKVRReader *r, size_t n) {
    if (r->cache_now + n > r->max_cache) return MKVR_ERR_CACHE_LIMIT;
    r->cache_now += n;
    if (r->cache_now > r->cache_peak) r->cache_peak = r->cache_now;
    if (r->cache_now > r->cache_peak_read) r->cache_peak_read = r->cache_now;
    return MKVR_OK;
}
static void cache_sub(MKVRReader *r, size_t n) { r->cache_now = n > r->cache_now ? 0 : r->cache_now - n; }
static size_t frame_bytes(const AVFrame *f) {
    int n = av_image_get_buffer_size((enum AVPixelFormat)f->format, f->width, f->height, 1);
    return n > 0 ? (size_t)n : 0;
}

size_t mkvr_peak_cache_bytes(const MKVRReader *r) { return r ? r->cache_peak : 0; }
size_t mkvr_cache_limit(const MKVRReader *r) { return r ? r->max_cache : 0; }

static void close_format(MKVRReader *r) {
    if (r->fmt) { avformat_close_input(&r->fmt); atomic_fetch_sub(&g_format_ctx, 1); }
}

void mkvr_close(MKVRReader *r) {
    if (!r) return;
    if (r->dec) { avcodec_free_context(&r->dec); atomic_fetch_sub(&g_codec_ctx, 1); }
    close_format(r);
    free(r->e);
    free(r->dorder);
    free(r->url);
    free(r);
    atomic_fetch_sub(&g_readers, 1);
}

// ---- track selection ---------------------------------------------------------------------

static int is_moving_picture(const AVStream *st) {
    return st->codecpar->codec_type == AVMEDIA_TYPE_VIDEO && !(st->disposition & AV_DISPOSITION_ATTACHED_PIC) &&
           st->codecpar->width > 0 && st->codecpar->height > 0;
}

static int bit_depth(const AVCodecParameters *p) {
    const AVPixFmtDescriptor *d = av_pix_fmt_desc_get((enum AVPixelFormat)p->format);
    if (d) return d->comp[0].depth;
    if (p->bits_per_raw_sample > 0) return p->bits_per_raw_sample;
    if (p->codec_id == AV_CODEC_ID_H264 &&
        (p->profile == AV_PROFILE_H264_HIGH_10 || p->profile == AV_PROFILE_H264_HIGH_10_INTRA))
        return 10;
    return 8;
}

static int is_supported(const AVStream *st) {
    const AVCodecParameters *p = st->codecpar;
    return is_moving_picture(st) && p->codec_id == AV_CODEC_ID_H264 && bit_depth(p) == 8 &&
           p->width <= MAX_DIMENSION && p->height <= MAX_DIMENSION && avcodec_find_decoder(p->codec_id) != NULL;
}

static uint64_t fnv(uint64_t h, const void *p, size_t n) {
    const uint8_t *b = p;
    for (size_t i = 0; i < n; i++) { h ^= b[i]; h *= 1099511628211ull; }
    return h;
}

static uint64_t fingerprint(const AVStream *st) {
    uint64_t h = 1469598103934665603ull;
    const AVCodecParameters *p = st->codecpar;
    if (p->extradata && p->extradata_size > 0) h = fnv(h, p->extradata, (size_t)p->extradata_size);
    int32_t v[6] = { p->codec_id, p->profile, p->level, p->width, p->height, st->disposition };
    h = fnv(h, v, sizeof v);
    for (const AVDictionaryEntry *t = NULL; (t = av_dict_iterate(st->metadata, t));) {
        h = fnv(h, t->key, strlen(t->key));
        h = fnv(h, t->value, strlen(t->value));
    }
    return h;
}

static void describe(MKVRInfo *info, const AVStream *st) {
    const AVCodecParameters *p = st->codecpar;
    snprintf(info->codec_name, sizeof info->codec_name, "%s", avcodec_get_name(p->codec_id));
    const char *profile = avcodec_profile_name(p->codec_id, p->profile);
    snprintf(info->profile_name, sizeof info->profile_name, "%s", profile ? profile : "");
    info->bit_depth = bit_depth(p);
}

// Orientation as FFmpeg's command line applies the display matrix (fftools get_rotation and the
// transpose/flip choice), expressed as: output (x, y) reads source (u, v), where (u, v) is (y, x)
// when transposed, then u and v are mirrored by flip_x and flip_y.
static void orientation(const AVStream *st, MKVRInfo *info) {
    const AVPacketSideData *sd = av_packet_side_data_get(st->codecpar->coded_side_data,
                                                         st->codecpar->nb_coded_side_data, AV_PKT_DATA_DISPLAYMATRIX);
    if (!sd || sd->size < 9 * sizeof(int32_t)) return;
    int32_t m[9];
    memcpy(m, sd->data, sizeof m);
    double ccw = av_display_rotation_get(m);
    if (isnan(ccw)) return;
    double theta = -round(ccw);  // clockwise degrees
    theta -= 360 * floor(theta / 360 + 0.9 / 360);
    int t = 0, fx = 0, fy = 0;
    if (fabs(theta - 90) < 1) {          // "cclock_flip" or "clock"
        t = 1; fy = m[3] > 0 ? 0 : 1;
    } else if (fabs(theta - 180) < 1) {  // hflip and/or vflip
        fx = m[0] < 0; fy = m[4] < 0;
    } else if (fabs(theta - 270) < 1) {  // "clock_flip" or "cclock"
        t = 1; fx = 1; fy = m[3] < 0 ? 1 : 0;
    } else if (fabs(theta) < 1) {
        fy = m[4] < 0;
    }  // other angles are not right angles: left unrotated
    info->orient_transpose = t;
    info->orient_flip_x = fx;
    info->orient_flip_y = fy;
    int quarter = (int)lround(theta / 90.0) % 4;
    info->rotation_ccw = ((4 - quarter) % 4) * 90;
}

static MKVRStatus open_format(MKVRReader *r) {
    const AVInputFormat *mkv = av_find_input_format("matroska");
    if (!mkv) return MKVR_ERR_OPEN;
    // Local file only: no network or other protocol may be resolved from the container, and the
    // format is forced, so a playlist or other container saved as .mkv is never interpreted.
    AVDictionary *opts = NULL;
    av_dict_set(&opts, "protocol_whitelist", "file", 0);
    // Only the codecs the app supports may be opened, including by avformat_find_stream_info, which
    // only warns for a codec outside the list: a file with other audio still opens, and plays silent.
    av_dict_set(&opts, "codec_whitelist", "h264,aac", 0);
    int rc = avformat_open_input(&r->fmt, r->url, mkv, &opts);
    av_dict_free(&opts);
    if (rc < 0) { r->fmt = NULL; return MKVR_ERR_OPEN; }
    atomic_fetch_add(&g_format_ctx, 1);
    if (avformat_find_stream_info(r->fmt, NULL) < 0) return MKVR_ERR_OPEN;
    return MKVR_OK;
}

// Reopens the demuxer at the start of the file, verifying the same track is still there.
static MKVRStatus reopen_format(MKVRReader *r) {
    close_format(r);
    MKVRStatus s = open_format(r);
    if (s != MKVR_OK) return s;
    if ((unsigned)r->sidx >= r->fmt->nb_streams) return MKVR_ERR_TRACK_CHANGED;
    const AVStream *st = r->fmt->streams[r->sidx];
    if (!is_supported(st) || fingerprint(st) != r->info.track.fingerprint) return MKVR_ERR_TRACK_CHANGED;
    for (unsigned i = 0; i < r->fmt->nb_streams; i++)
        if ((int)i != r->sidx) r->fmt->streams[i]->discard = AVDISCARD_ALL;
    r->read_started = 0;
    return MKVR_OK;
}

MKVRStatus mkvr_open(const char *path, int32_t want_stream, uint64_t want_fingerprint, size_t max_cache_bytes,
                     MKVRInfo *info, MKVRReader **out) {
    if (!out || !info) return MKVR_ERR_BAD_ARG;
    *out = NULL;
    memset(info, 0, sizeof *info);
    info->track.stream_index = -1;
    info->start_time_us = INT64_MIN;
    info->duration_us = INT64_MIN;
    if (!path || !*path) return MKVR_ERR_BAD_ARG;

    MKVRReader *r = calloc(1, sizeof *r);
    if (!r) return MKVR_ERR_NOMEM;
    atomic_fetch_add(&g_readers, 1);
    r->sidx = -1;
    r->max_cache = max_cache_bytes;
    size_t len = strlen(path) + 6;
    r->url = malloc(len);
    if (!r->url) { mkvr_close(r); return MKVR_ERR_NOMEM; }
    snprintf(r->url, len, "file:%s", path);

    MKVRStatus s = open_format(r);
    if (s != MKVR_OK) { mkvr_close(r); return s; }
    AVFormatContext *fmt = r->fmt;
    info->nb_streams = (int32_t)fmt->nb_streams;
    if (fmt->start_time != AV_NOPTS_VALUE) info->start_time_us = fmt->start_time;
    if (fmt->duration != AV_NOPTS_VALUE) info->duration_us = fmt->duration;
    if (fmt->nb_streams == 0) { mkvr_close(r); return MKVR_ERR_OPEN; }

    // The default supported moving-picture track, else the first supported in file order.
    // Cover art (attached pictures) never counts as moving pictures.
    int first = -1, deflt = -1, first_video = -1, default_video = -1;
    for (unsigned i = 0; i < fmt->nb_streams; i++) {
        const AVStream *st = fmt->streams[i];
        enum AVMediaType type = st->codecpar->codec_type;
        if (type == AVMEDIA_TYPE_AUDIO) {
            info->audio_tracks++;
            if (avcodec_find_decoder(st->codecpar->codec_id)) info->has_audio = 1;
        }
        if (type == AVMEDIA_TYPE_VIDEO && (st->disposition & AV_DISPOSITION_ATTACHED_PIC)) info->attached_pictures++;
        if (!is_moving_picture(st)) continue;
        info->video_tracks++;
        if (first_video < 0) first_video = (int)i;
        if (default_video < 0 && (st->disposition & AV_DISPOSITION_DEFAULT)) default_video = (int)i;
        if (!is_supported(st)) continue;
        if (first < 0) first = (int)i;
        if (deflt < 0 && (st->disposition & AV_DISPOSITION_DEFAULT)) deflt = (int)i;
    }
    int chosen = deflt >= 0 ? deflt : first;
    if (chosen < 0) {
        int refused = default_video >= 0 ? default_video : first_video;
        if (refused >= 0) {
            describe(info, fmt->streams[refused]);
            info->track.stream_index = refused;
            mkvr_close(r);
            return MKVR_ERR_UNSUPPORTED;
        }
        mkvr_close(r);
        return info->audio_tracks > 0 ? MKVR_ERR_AUDIO_ONLY : MKVR_ERR_NO_VIDEO;
    }
    if (want_stream >= 0) {
        if (want_stream >= (int32_t)fmt->nb_streams || !is_supported(fmt->streams[want_stream]) ||
            fingerprint(fmt->streams[want_stream]) != want_fingerprint) {
            mkvr_close(r);
            return MKVR_ERR_TRACK_CHANGED;
        }
        chosen = want_stream;
    }
    r->sidx = chosen;
    AVStream *st = fmt->streams[chosen];
    for (unsigned i = 0; i < fmt->nb_streams; i++)
        if ((int)i != chosen) fmt->streams[i]->discard = AVDISCARD_ALL;

    const AVCodecParameters *p = st->codecpar;
    if (st->time_base.num <= 0 || st->time_base.den <= 0) { mkvr_close(r); return MKVR_ERR_INDEX; }
    describe(info, st);
    // Position among the moving-picture tracks in file order: libmpv numbers its tracks differently
    // from FFmpeg's stream indexes, so the player matches on this position instead.
    for (int i = 0; i < chosen; i++)
        if (is_moving_picture(fmt->streams[i])) info->video_position++;
    info->track = (MKVRTrack){ chosen, fingerprint(st), (int32_t)p->codec_id, p->width, p->height };
    info->time_base_num = st->time_base.num;
    info->time_base_den = st->time_base.den;
    info->color_primaries = p->color_primaries;
    info->color_trc = p->color_trc;
    info->color_space = p->color_space;
    info->color_range = p->color_range;
    AVRational rate = st->avg_frame_rate.num > 0 && st->avg_frame_rate.den > 0 ? st->avg_frame_rate : st->r_frame_rate;
    if (rate.num > 0 && rate.den > 0) { info->frame_rate_num = rate.num; info->frame_rate_den = rate.den; }

    // Pixel aspect: stretch one axis, never shrink, as players do.
    AVRational sar = av_guess_sample_aspect_ratio(fmt, st, NULL);
    if (sar.num <= 0 || sar.den <= 0) sar = (AVRational){ 1, 1 };
    av_reduce(&sar.num, &sar.den, sar.num, sar.den, INT_MAX);
    info->sar_num = sar.num;
    info->sar_den = sar.den;
    double pw = p->width, ph = p->height;
    if (sar.num > sar.den) pw = round(pw * sar.num / sar.den);
    else if (sar.num < sar.den) ph = round(ph * sar.den / sar.num);
    if (pw < 1 || ph < 1 || pw > 2 * MAX_DIMENSION || ph > 2 * MAX_DIMENSION) { mkvr_close(r); return MKVR_ERR_INDEX; }
    r->pre_width = (int)pw;
    r->pre_height = (int)ph;
    orientation(st, info);
    info->display_width = info->orient_transpose ? r->pre_height : r->pre_width;
    info->display_height = info->orient_transpose ? r->pre_width : r->pre_height;

    const AVCodec *codec = avcodec_find_decoder(p->codec_id);
    r->dec = codec ? avcodec_alloc_context3(codec) : NULL;
    if (!r->dec) { mkvr_close(r); return MKVR_ERR_NOMEM; }
    atomic_fetch_add(&g_codec_ctx, 1);
    if (avcodec_parameters_to_context(r->dec, p) < 0) { mkvr_close(r); return MKVR_ERR_OPEN; }
    r->dec->pkt_timebase = st->time_base;
    r->dec->thread_count = 1;                       // deterministic order, bounded frames in flight
    r->dec->flags |= AV_CODEC_FLAG_COPY_OPAQUE;     // each frame names the packet it came from
    if (avcodec_open2(r->dec, codec, NULL) < 0) { mkvr_close(r); return MKVR_ERR_OPEN; }
    r->info = *info;
    *out = r;
    return MKVR_OK;
}

// ---- ordinal index -----------------------------------------------------------------------

static int cmp_entry(const void *a, const void *b) {
    const MKVREntry *x = a, *y = b;
    if (x->pts != y->pts) return x->pts < y->pts ? -1 : 1;
    return x->decode_index < y->decode_index ? -1 : x->decode_index > y->decode_index;  // ties keep decode order
}

static int poll_cancel(MKVRPollFn poll, void *ctx, double progress) { return poll && poll(ctx, progress) != 0; }

// Takes ownership of e (presentation order, decode indices 0..n-1).
static MKVRStatus install_index(MKVRReader *r, MKVREntry *e, int64_t n, int64_t end_pts, int32_t end_source,
                                int32_t truncated, int32_t skipped, int32_t pts_from_dts) {
    int32_t *dorder = malloc((size_t)n * sizeof *dorder);
    if (!dorder) { free(e); return MKVR_ERR_NOMEM; }
    for (int64_t i = 0; i < n; i++) dorder[i] = -1;
    for (int64_t i = 0; i < n; i++) {
        int32_t d = e[i].decode_index;
        if (d < 0 || d >= n || dorder[d] != -1 || (i > 0 && e[i].pts < e[i - 1].pts)) {
            free(e); free(dorder); return MKVR_ERR_BAD_ARG;
        }
        dorder[d] = (int32_t)i;
    }
    if (end_pts <= e[n - 1].pts) { free(e); free(dorder); return MKVR_ERR_BAD_ARG; }
    free(r->e);
    free(r->dorder);
    r->e = e;
    r->dorder = dorder;
    r->n = n;
    memset(&r->ix, 0, sizeof r->ix);
    r->ix.count = n;
    r->ix.display_end_pts = end_pts;
    r->ix.display_end_source = end_source;
    r->ix.truncated = truncated;
    r->ix.skipped_leading = skipped;
    r->ix.pts_from_dts = pts_from_dts;
    r->ix.declared_end_us = INT64_MIN;
    r->ix.data_end_us = INT64_MIN;
    for (int64_t i = 0; i < n; i++) {
        if (e[i].key) r->ix.keyframes++;
        if (i > 0 && e[i].pts == e[i - 1].pts && (i < 2 || e[i - 2].pts != e[i].pts)) r->ix.tie_groups++;
    }
    r->indexed = 1;
    r->seq_valid = 0;
    return MKVR_OK;
}

MKVRStatus mkvr_build_index(MKVRReader *r, MKVRPollFn poll, void *ctx) {
    if (!r) return MKVR_ERR_BAD_ARG;
    // The scan must see every packet from the very first one, so a moved demuxer is reopened
    // rather than trusted to seek exactly to the start.
    if (r->read_started) {
        MKVRStatus s = reopen_format(r);
        if (s != MKVR_OK) return s;
    }
    r->read_started = 1;
    r->seq_valid = 0;
    avcodec_flush_buffers(r->dec);

    int64_t total = avio_size(r->fmt->pb);
    AVPacket *pkt = packet_alloc();
    if (!pkt) return MKVR_ERR_NOMEM;
    // Every track's packets are demuxed (and dropped) during the scan, so the scan learns where the
    // file's data really ends; a header that declares more means the file was cut short.
    for (unsigned i = 0; i < r->fmt->nb_streams; i++)
        if (!(r->fmt->streams[i]->disposition & AV_DISPOSITION_ATTACHED_PIC)) r->fmt->streams[i]->discard = AVDISCARD_DEFAULT;
    int64_t data_end = INT64_MIN;
    MKVREntry *e = NULL;
    int64_t n = 0, cap = 0;
    int32_t truncated = 0, from_dts = 0;
    MKVRStatus st = MKVR_OK;
    if (poll_cancel(poll, ctx, 0)) st = MKVR_ERR_CANCELLED;
    while (st == MKVR_OK) {
        int rc = av_read_frame(r->fmt, pkt);
        if (rc == AVERROR_EOF) break;
        if (rc < 0) { truncated = 1; break; }  // read error: keep the readable prefix
        int64_t when = pkt->pts != AV_NOPTS_VALUE ? pkt->pts : pkt->dts;
        if (when != AV_NOPTS_VALUE && pkt->size > 0 && !(pkt->flags & AV_PKT_FLAG_CORRUPT)) {
            int64_t span;
            if (__builtin_add_overflow(when, pkt->duration > 0 ? pkt->duration : 0, &span)) {
                st = MKVR_ERR_INDEX;
                av_packet_unref(pkt);
                break;
            }
            int64_t ends = av_rescale_q(span, r->fmt->streams[pkt->stream_index]->time_base, AV_TIME_BASE_Q);
            if (ends > data_end) data_end = ends;
        }
        if (pkt->stream_index != r->sidx) { av_packet_unref(pkt); continue; }
        if (pkt->flags & AV_PKT_FLAG_CORRUPT) { truncated = 1; av_packet_unref(pkt); break; }  // cut short
        if (pkt->size <= 0) { av_packet_unref(pkt); continue; }
        double progress = total > 0 && pkt->pos >= 0 ? fmin(1.0, (double)pkt->pos / (double)total) : 0;
        if (poll_cancel(poll, ctx, progress)) { st = MKVR_ERR_CANCELLED; av_packet_unref(pkt); break; }
        if (n >= MAX_INDEX_PACKETS) { st = MKVR_ERR_INDEX; av_packet_unref(pkt); break; }
        if (n == cap) {
            cap = cap ? cap * 2 : 256;
            MKVREntry *g = realloc(e, (size_t)cap * sizeof *e);
            if (!g) { st = MKVR_ERR_NOMEM; av_packet_unref(pkt); break; }
            e = g;
        }
        e[n] = (MKVREntry){ .pts = pkt->pts, .dts = pkt->dts, .pos = pkt->pos, .duration = pkt->duration,
                            .decode_index = (int32_t)n, .key = (pkt->flags & AV_PKT_FLAG_KEY) != 0 };
        if (pkt->pts == AV_NOPTS_VALUE) { e[n].pts = pkt->dts; from_dts++; }
        av_packet_unref(pkt);
        if (e[n].pts == AV_NOPTS_VALUE) { st = MKVR_ERR_INDEX; break; }
        n++;
    }
    packet_free(&pkt);
    for (unsigned i = 0; i < r->fmt->nb_streams; i++)
        if ((int)i != r->sidx) r->fmt->streams[i]->discard = AVDISCARD_ALL;
    if (st != MKVR_OK) { free(e); return st; }

    // Matroska reports a cut inside a cluster as a plain end of file, so compare with the header's
    // duration (not a bitrate estimate). Half a second of slack covers rounding and audio padding.
    int64_t declared_end = INT64_MIN;
    if (r->fmt->duration != AV_NOPTS_VALUE && r->fmt->duration_estimation_method != AVFMT_DURATION_FROM_BITRATE) {
        declared_end = (r->fmt->start_time == AV_NOPTS_VALUE ? 0 : r->fmt->start_time) + r->fmt->duration;
        if (!truncated && data_end != INT64_MIN && declared_end - data_end > AV_TIME_BASE / 2) truncated = 2;
    }

    // Packets before the first keyframe (decode order) cannot be decoded: leave them out.
    int64_t k0 = 0;
    while (k0 < n && !e[k0].key) k0++;
    if (k0 == n) { free(e); return MKVR_ERR_INDEX; }
    if (k0 > 0) {
        memmove(e, e + k0, (size_t)(n - k0) * sizeof *e);
        n -= k0;
        for (int64_t i = 0; i < n; i++) e[i].decode_index = (int32_t)i;
    }
    qsort(e, (size_t)n, sizeof *e, cmp_entry);

    // Exclusive display end of the last picture: its pts + packet duration, else the container end
    // (start + duration) when that is later, else one tick. Earlier pictures end at the next distinct pts.
    const MKVREntry *last = &e[n - 1];
    int64_t end;
    int32_t source = 2;
    if (__builtin_add_overflow(last->pts, 1, &end)) { free(e); return MKVR_ERR_INDEX; }
    if (last->duration > 0) {
        if (__builtin_add_overflow(last->pts, last->duration, &end)) { free(e); return MKVR_ERR_INDEX; }
        source = 0;
    } else if (r->fmt->duration != AV_NOPTS_VALUE) {
        AVRational tb = r->fmt->streams[r->sidx]->time_base;
        int64_t start = r->fmt->start_time == AV_NOPTS_VALUE ? 0 : r->fmt->start_time;
        int64_t container_end = av_rescale_q(start + r->fmt->duration, AV_TIME_BASE_Q, tb);
        if (container_end > last->pts) { end = container_end; source = 1; }
    }
    if (poll_cancel(poll, ctx, 1.0)) { free(e); return MKVR_ERR_CANCELLED; }
    MKVRStatus installed = install_index(r, e, n, end, source, truncated, (int32_t)k0, from_dts);
    if (installed == MKVR_OK) {
        r->ix.declared_end_us = declared_end;
        r->ix.data_end_us = data_end;
    }
    return installed;
}

MKVRStatus mkvr_adopt_index(MKVRReader *r, const MKVREntry *entries, int64_t count, int64_t end_pts, int32_t truncated) {
    if (!r || !entries || count <= 0 || count > MAX_INDEX_PACKETS) return MKVR_ERR_BAD_ARG;
    MKVREntry *e = malloc((size_t)count * sizeof *e);
    if (!e) return MKVR_ERR_NOMEM;
    memcpy(e, entries, (size_t)count * sizeof *e);
    return install_index(r, e, count, end_pts, 0, truncated, 0, 0);
}

void mkvr_index_info(const MKVRReader *r, MKVRIndexInfo *out) {
    memset(out, 0, sizeof *out);
    if (r && r->indexed) *out = r->ix;
}

const MKVREntry *mkvr_index_entries(const MKVRReader *r) { return r && r->indexed ? r->e : NULL; }

// ---- decode ------------------------------------------------------------------------------

// Latest keyframe at or before the target in decode order that is not later in presentation.
static const MKVREntry *seek_key(const MKVRReader *r, int64_t ord) {
    const MKVREntry *t = &r->e[ord];
    for (int64_t d = t->decode_index; d >= 0; d--) {
        const MKVREntry *c = &r->e[r->dorder[d]];
        if (c->key && c->pts <= t->pts) return c;
    }
    return NULL;
}

// Decode index of the keyframe packet a seek landed on, or -1.
static int64_t landing_index(const MKVRReader *r, const AVPacket *pkt) {
    int64_t pts = pkt->pts != AV_NOPTS_VALUE ? pkt->pts : pkt->dts;
    for (int64_t i = 0; i < r->n; i++) {
        const MKVREntry *c = &r->e[i];
        if (!c->key) continue;
        if (pkt->pos >= 0 && c->pos >= 0 ? c->pos == pkt->pos : c->pts == pts) return c->decode_index;
    }
    return -1;
}

static void reset_position(MKVRReader *r) {
    avcodec_flush_buffers(r->dec);
    r->seq_valid = 0;
    r->seq_last_ord = -1;
    r->next_di = 0;
    r->landed = 0;
    r->eof = 0;
}

static MKVRStatus seek_to(MKVRReader *r, const MKVREntry *key) {
    reset_position(r);
    if (key->decode_index == 0 && !r->read_started) { r->read_started = 1; return MKVR_OK; }
    r->read_started = 1;
    if (av_seek_frame(r->fmt, r->sidx, key->pts, AVSEEK_FLAG_BACKWARD) >= 0) return MKVR_OK;
    // Fallback that is always exact: decode from the start of the file.
    MKVRStatus s = reopen_format(r);
    r->read_started = 1;
    return s;
}

static void src_color_props(AVFrame *f) {
    // swscale needs a defined matrix; unspecified follows the common height rule.
    if (f->colorspace == AVCOL_SPC_UNSPECIFIED) f->colorspace = f->height > 576 ? AVCOL_SPC_BT709 : AVCOL_SPC_BT470BG;
    if (f->color_range == AVCOL_RANGE_UNSPECIFIED) f->color_range = AVCOL_RANGE_MPEG;
}

// Scales the decoded picture to sw x sh RGBA (pixel aspect and size), then applies the orientation
// into ow x oh. The result is owned by out.
static MKVRStatus convert(MKVRReader *r, AVFrame *src, int ow, int oh, MKVRPicture *out) {
    const MKVRInfo *in = &r->info;
    int sw = in->orient_transpose ? oh : ow, sh = in->orient_transpose ? ow : oh;
    int oriented = in->orient_transpose || in->orient_flip_x || in->orient_flip_y;
    size_t scaled_bytes = (size_t)sw * (size_t)sh * 4, final_bytes = (size_t)ow * (size_t)oh * 4;
    MKVRStatus st = MKVR_ERR_CONVERT;
    uint8_t *scaled = NULL, *final = NULL;
    int counted_scaled = 0, counted_final = 0;
    AVFrame *dst = frame_alloc();
    SwsContext *sws = sws_alloc_context();
    if (sws) atomic_fetch_add(&g_sws_ctx, 1);
    if (!dst || !sws) { st = MKVR_ERR_NOMEM; goto done; }
    if ((st = cache_add(r, scaled_bytes)) != MKVR_OK) goto done;
    counted_scaled = 1;
    if (!(scaled = buffer_alloc(scaled_bytes))) { st = MKVR_ERR_NOMEM; goto done; }
    src_color_props(src);
    sws->flags = SWS_BICUBIC | SWS_ACCURATE_RND | SWS_FULL_CHR_H_INT;
    sws->threads = 1;
    dst->format = AV_PIX_FMT_RGBA;
    dst->width = sw;
    dst->height = sh;
    dst->colorspace = AVCOL_SPC_RGB;
    dst->color_range = AVCOL_RANGE_JPEG;
    dst->data[0] = scaled;  // caller-owned storage, no AVBufferRef
    dst->linesize[0] = sw * 4;
    if (sws_scale_frame(sws, dst, src) < 0) { st = MKVR_ERR_CONVERT; goto done; }
    if (oriented) {
        if ((st = cache_add(r, final_bytes)) != MKVR_OK) goto done;
        counted_final = 1;
        if (!(final = buffer_alloc(final_bytes))) { st = MKVR_ERR_NOMEM; goto done; }
        const uint32_t *s32 = (const uint32_t *)scaled;
        uint32_t *d32 = (uint32_t *)final;
        for (int y = 0; y < oh; y++) {
            for (int x = 0; x < ow; x++) {
                int u = in->orient_transpose ? y : x, v = in->orient_transpose ? x : y;
                if (in->orient_flip_x) u = sw - 1 - u;
                if (in->orient_flip_y) v = sh - 1 - v;
                d32[(size_t)y * ow + x] = s32[(size_t)v * sw + u];
            }
        }
        mkvr_rgba_free(scaled, scaled_bytes);
        scaled = NULL;
    } else {
        final = scaled;
        scaled = NULL;
    }
    out->rgba = final;
    out->bytes = final_bytes;
    out->bytes_per_row = (size_t)ow * 4;
    out->width = ow;
    out->height = oh;
    final = NULL;
    st = MKVR_OK;
done:
    // Ownership of the result passes to the caller, so nothing stays counted against the reader.
    if (counted_scaled) cache_sub(r, scaled_bytes);
    if (counted_final) cache_sub(r, final_bytes);
    mkvr_rgba_free(scaled, scaled_bytes);
    mkvr_rgba_free(final, final_bytes);
    if (sws) { sws_free_context(&sws); atomic_fetch_sub(&g_sws_ctx, 1); }
    frame_free(&dst);
    return st;
}

static void output_size(const MKVRReader *r, int32_t max_w, int32_t max_h, int *ow, int *oh) {
    double dw = r->info.display_width, dh = r->info.display_height;
    double lw = max_w > 0 ? max_w : INFINITY, lh = max_h > 0 ? max_h : INFINITY;
    double scale = fmin(1.0, fmin(lw / dw, lh / dh));
    *ow = scale < 1 ? (int)fmax(1, lround(dw * scale)) : (int)dw;
    *oh = scale < 1 ? (int)fmax(1, lround(dh * scale)) : (int)dh;
}

// Decodes forward from the current position until the frame decoded from the target's packet
// comes out. Frames are identified by their packet's decode index, never by time alone.
static MKVRStatus decode_until(MKVRReader *r, int64_t ord, int64_t max_landing, MKVRPollFn poll, void *ctx,
                               AVFrame *kept, size_t *kept_bytes, MKVRPicture *out) {
    const MKVREntry *t = &r->e[ord];
    MKVRStatus st = MKVR_OK;
    AVPacket *pkt = packet_alloc();
    AVFrame *work = frame_alloc();
    size_t work_bytes = 0;
    int have_pkt = 0;
    if (!pkt || !work) { st = MKVR_ERR_NOMEM; goto done; }
    // The in-flight decoder output frame counts against the cache from first use.
    {
        int b = av_image_get_buffer_size(r->dec->pix_fmt, r->dec->width, r->dec->height, 1);
        work_bytes = b > 0 ? (size_t)b : (size_t)r->info.track.coded_width * (size_t)r->info.track.coded_height * 4;
    }
    if ((st = cache_add(r, work_bytes)) != MKVR_OK) { work_bytes = 0; goto done; }
    for (;;) {
        for (;;) {
            int rr = avcodec_receive_frame(r->dec, work);
            if (rr == AVERROR(EAGAIN)) break;
            if (rr == AVERROR_EOF) { st = MKVR_ERR_NOT_FOUND; goto done; }
            if (rr < 0) { st = MKVR_ERR_DECODE; goto done; }
            out->frames_decoded++;
            intptr_t tag = (intptr_t)work->opaque;
            if (tag <= 0 || tag > r->n) { av_frame_unref(work); continue; }
            int64_t o = r->dorder[tag - 1];
            int64_t fpts = work->pts != AV_NOPTS_VALUE ? work->pts : work->best_effort_timestamp;
            if (fpts != AV_NOPTS_VALUE && fpts != r->e[o].pts) { av_frame_unref(work); st = MKVR_ERR_INDEX_DRIFT; goto done; }
            if (o == ord) {
                *kept_bytes = frame_bytes(work);
                if ((st = cache_add(r, *kept_bytes)) != MKVR_OK) { *kept_bytes = 0; av_frame_unref(work); goto done; }
                av_frame_move_ref(kept, work);
                out->drained = r->eof;
                goto done;
            }
            if (o > r->seq_last_ord) r->seq_last_ord = o;
            int64_t opts = r->e[o].pts;
            av_frame_unref(work);
            // Output is in presentation order: a later picture means the target was never produced.
            if (opts > t->pts) { st = MKVR_ERR_NOT_FOUND; goto done; }
        }
        if (r->eof) { st = MKVR_ERR_NOT_FOUND; goto done; }
        if (!have_pkt) {
            int rc = av_read_frame(r->fmt, pkt);
            if (rc < 0) { avcodec_send_packet(r->dec, NULL); r->eof = 1; continue; }  // drain delayed frames
            if (pkt->stream_index != r->sidx || pkt->size <= 0) { av_packet_unref(pkt); continue; }
            if (poll_cancel(poll, ctx, -1)) { av_packet_unref(pkt); st = MKVR_ERR_CANCELLED; goto done; }
            int64_t di;
            if (!r->landed) {
                if (!(pkt->flags & AV_PKT_FLAG_KEY)) { av_packet_unref(pkt); continue; }
                di = landing_index(r, pkt);
                if (di < 0 || di > max_landing) { av_packet_unref(pkt); st = MKVR_ERR_SEEK; goto done; }
                r->landed = 1;
            } else {
                di = r->next_di;
            }
            if (di >= r->n) {  // past the indexed (readable) part: end of stream
                av_packet_unref(pkt);
                avcodec_send_packet(r->dec, NULL);
                r->eof = 1;
                continue;
            }
            const MKVREntry *pe = &r->e[r->dorder[di]];
            int64_t ppts = pkt->pts != AV_NOPTS_VALUE ? pkt->pts : pkt->dts;
            if ((pkt->pos >= 0 && pe->pos >= 0 && pkt->pos != pe->pos) || ppts != pe->pts) {
                av_packet_unref(pkt);
                st = MKVR_ERR_INDEX_DRIFT;
                goto done;
            }
            pkt->opaque = (void *)(intptr_t)(di + 1);
            r->next_di = di + 1;
            out->packets_read++;
            have_pkt = 1;
        }
        int sr = avcodec_send_packet(r->dec, pkt);
        if (sr == AVERROR(EAGAIN)) continue;  // receive first, then resend the same packet
        av_packet_unref(pkt);
        have_pkt = 0;
        if (sr < 0) { st = MKVR_ERR_DECODE; goto done; }
    }
done:
    cache_sub(r, work_bytes);
    packet_free(&pkt);
    frame_free(&work);
    return st;
}

MKVRStatus mkvr_read(MKVRReader *r, int64_t ord, int32_t max_w, int32_t max_h, int32_t sequential,
                     MKVRPollFn poll, void *ctx, MKVRPicture *out) {
    if (!out) return MKVR_ERR_BAD_ARG;
    memset(out, 0, sizeof *out);
    if (!r) return MKVR_ERR_BAD_ARG;
    if (!r->indexed) return MKVR_ERR_NO_INDEX;
    if (ord < 0 || ord >= r->n) return MKVR_ERR_ORDINAL_RANGE;
    out->ordinal = ord;
    out->pts = r->e[ord].pts;
    r->cache_peak_read = r->cache_now;

    const MKVREntry *key = seek_key(r, ord);
    if (!key) return MKVR_ERR_SEEK;
    int cont = sequential && r->seq_valid && !r->eof && ord > r->seq_last_ord && key->decode_index <= r->next_di;
    MKVRStatus st = MKVR_OK;
    if (!cont) {
        if ((st = seek_to(r, key)) != MKVR_OK) { reset_position(r); return st; }
        out->seeked = 1;
        out->keyframe_pts = key->pts;
    }
    r->seq_valid = 0;
    if (poll_cancel(poll, ctx, -1)) { reset_position(r); return MKVR_ERR_CANCELLED; }

    AVFrame *kept = frame_alloc();
    size_t kept_bytes = 0;
    if (!kept) { reset_position(r); return MKVR_ERR_NOMEM; }
    st = decode_until(r, ord, key->decode_index, poll, ctx, kept, &kept_bytes, out);
    if (st == MKVR_OK) {
        int ow, oh;
        output_size(r, max_w, max_h, &ow, &oh);
        st = convert(r, kept, ow, oh, out);
    }
    cache_sub(r, kept_bytes);
    frame_free(&kept);
    out->peak_cache_bytes = r->cache_peak_read;
    if (st == MKVR_OK) {
        r->seq_valid = sequential != 0;
        r->seq_last_ord = ord;
    } else {
        reset_position(r);  // leave the decoder clean after failure or cancellation
        mkvr_picture_free(out);
    }
    return st;
}
