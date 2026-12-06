#include "reader.h"

#include <errno.h>
#include <limits.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include <libavcodec/avcodec.h>
#include <libavformat/avformat.h>
#include <libavutil/avutil.h>
#include <libavutil/dict.h>
#include <libavutil/imgutils.h>
#include <libavutil/mathematics.h>
#include <libavutil/pixdesc.h>
#include <libswscale/swscale.h>

// Hard ceiling so a hostile or corrupt file cannot make the index grow without bound.
#define MAX_INDEX_PACKETS (8 * 1000 * 1000)

typedef __int128 i128;

static RdLive g_live;  // process-wide counters; the driver is single-threaded
RdLive rd_live(void) { return g_live; }

struct RdReader {
    uint64_t generation;
    char *path;
    AVFormatContext *fmt;
    AVCodecContext *dec;
    int sidx;
    RdTrackIdentity ident;
    AVRational tb;
    int64_t clip_zero;

    RdEntry *e;          // presentation order once indexed
    int64_t n;
    int indexed;
    int read_started;    // demuxer position is no longer the start of the file
    int64_t end_pts;
    const char *end_source;
    int tie_groups, short_durations, keyframes;

    size_t max_cache, cache_now, cache_peak, cache_peak_req;
    RdCancelFn cancel;
    void *cancel_ctx;
};

const char *rd_status_name(RdStatus s) {
    switch (s) {
    case RD_OK: return "OK";
    case RD_ERR_OPEN: return "ERR_OPEN";
    case RD_ERR_NO_VIDEO: return "ERR_NO_VIDEO";
    case RD_ERR_BAD_ARG: return "ERR_BAD_ARG";
    case RD_ERR_STALE_GENERATION: return "ERR_STALE_GENERATION";
    case RD_ERR_WRONG_TRACK: return "ERR_WRONG_TRACK";
    case RD_ERR_ORDINAL_RANGE: return "ERR_ORDINAL_RANGE";
    case RD_ERR_KEY_MISMATCH: return "ERR_KEY_MISMATCH";
    case RD_ERR_LEADING_GAP: return "ERR_LEADING_GAP";
    case RD_ERR_AT_OR_AFTER_END: return "ERR_AT_OR_AFTER_END";
    case RD_ERR_SEEK: return "ERR_SEEK";
    case RD_ERR_DECODE: return "ERR_DECODE";
    case RD_ERR_NOT_FOUND: return "ERR_NOT_FOUND";
    case RD_ERR_CANCELLED: return "ERR_CANCELLED";
    case RD_ERR_CACHE_LIMIT: return "ERR_CACHE_LIMIT";
    case RD_ERR_CONVERT: return "ERR_CONVERT";
    case RD_ERR_PNG: return "ERR_PNG";
    case RD_ERR_NOMEM: return "ERR_NOMEM";
    case RD_ERR_INDEX: return "ERR_INDEX";
    }
    return "ERR_UNKNOWN";
}

// ---- counted allocation wrappers -------------------------------------------------------

static AVFrame *frame_alloc(void) { AVFrame *f = av_frame_alloc(); if (f) g_live.frames++; return f; }
static void frame_free(AVFrame **f) { if (*f) { av_frame_free(f); g_live.frames--; } }
static AVPacket *packet_alloc(void) { AVPacket *p = av_packet_alloc(); if (p) g_live.packets++; return p; }
static void packet_free(AVPacket **p) { if (*p) { av_packet_free(p); g_live.packets--; } }

// ---- cache accounting ------------------------------------------------------------------

static RdStatus cache_add(RdReader *r, size_t n) {
    if (r->cache_now + n > r->max_cache) return RD_ERR_CACHE_LIMIT;
    r->cache_now += n;
    if (r->cache_now > r->cache_peak) r->cache_peak = r->cache_now;
    if (r->cache_now > r->cache_peak_req) r->cache_peak_req = r->cache_now;
    return RD_OK;
}
static void cache_sub(RdReader *r, size_t n) { r->cache_now = n > r->cache_now ? 0 : r->cache_now - n; }
static size_t frame_bytes(const AVFrame *f) {
    int n = av_image_get_buffer_size((enum AVPixelFormat)f->format, f->width, f->height, 1);
    return n > 0 ? (size_t)n : 0;
}

// ---- open / close ----------------------------------------------------------------------

void rd_close(RdReader *r) {
    if (!r) return;
    if (r->dec) { avcodec_free_context(&r->dec); g_live.codec_ctx--; }
    if (r->fmt) { avformat_close_input(&r->fmt); g_live.format_ctx--; }
    free(r->e);
    free(r->path);
    free(r);
}

void rd_set_cancel(RdReader *r, RdCancelFn fn, void *ctx) { r->cancel = fn; r->cancel_ctx = ctx; }

static int supported_video(const AVStream *st) {
    if (st->codecpar->codec_type != AVMEDIA_TYPE_VIDEO) return 0;
    if (st->disposition & AV_DISPOSITION_ATTACHED_PIC) return 0;  // cover art
    if (st->codecpar->width <= 0 || st->codecpar->height <= 0) return 0;
    return avcodec_find_decoder(st->codecpar->codec_id) != NULL;
}

static uint64_t fnv(uint64_t h, const void *p, size_t n) {
    const uint8_t *b = p;
    for (size_t i = 0; i < n; i++) { h ^= b[i]; h *= 1099511628211ull; }
    return h;
}

static uint64_t fingerprint(const AVStream *st) {
    uint64_t h = 1469598103934665603ull;
    const AVCodecParameters *p = st->codecpar;
    h = fnv(h, p->extradata, p->extradata_size > 0 ? (size_t)p->extradata_size : 0);
    int32_t v[6] = { p->codec_id, p->profile, p->level, p->width, p->height, st->disposition };
    h = fnv(h, v, sizeof v);
    for (const AVDictionaryEntry *t = NULL; (t = av_dict_iterate(st->metadata, t));) {
        h = fnv(h, t->key, strlen(t->key));
        h = fnv(h, t->value, strlen(t->value));
    }
    return h;
}

RdStatus rd_open(const char *path, uint64_t generation, size_t max_cache_bytes, RdReader **out) {
    *out = NULL;
    RdReader *r = calloc(1, sizeof *r);
    if (!r) return RD_ERR_NOMEM;
    r->generation = generation;
    r->path = strdup(path);
    r->max_cache = max_cache_bytes;
    r->sidx = -1;

    // Local file only: no network or other protocol may be resolved from the container.
    AVDictionary *opts = NULL;
    av_dict_set(&opts, "protocol_whitelist", "file", 0);
    int rc = avformat_open_input(&r->fmt, path, NULL, &opts);
    av_dict_free(&opts);
    if (rc < 0) { r->fmt = NULL; rd_close(r); return RD_ERR_OPEN; }
    g_live.format_ctx++;
    if (avformat_find_stream_info(r->fmt, NULL) < 0) { rd_close(r); return RD_ERR_OPEN; }

    // Prefer the default supported moving-picture track, then the first supported one in file order.
    int first = -1, deflt = -1;
    for (unsigned i = 0; i < r->fmt->nb_streams; i++) {
        const AVStream *st = r->fmt->streams[i];
        if (!supported_video(st)) continue;
        if (first < 0) first = (int)i;
        if (deflt < 0 && (st->disposition & AV_DISPOSITION_DEFAULT)) deflt = (int)i;
    }
    r->sidx = deflt >= 0 ? deflt : first;
    if (r->sidx < 0) { rd_close(r); return RD_ERR_NO_VIDEO; }
    AVStream *st = r->fmt->streams[r->sidx];
    for (unsigned i = 0; i < r->fmt->nb_streams; i++)
        if ((int)i != r->sidx) r->fmt->streams[i]->discard = AVDISCARD_ALL;

    r->tb = st->time_base;
    r->ident = (RdTrackIdentity){ r->sidx, fingerprint(st), (int)st->codecpar->codec_id,
                                  st->codecpar->width, st->codecpar->height };
    // Clip zero is the container's zero (earliest stream start), not the first video PTS.
    int64_t start = r->fmt->start_time == AV_NOPTS_VALUE ? 0 : r->fmt->start_time;
    r->clip_zero = av_rescale_q(start, AV_TIME_BASE_Q, r->tb);

    const AVCodec *codec = avcodec_find_decoder(st->codecpar->codec_id);
    r->dec = avcodec_alloc_context3(codec);
    if (!r->dec) { rd_close(r); return RD_ERR_NOMEM; }
    g_live.codec_ctx++;
    if (avcodec_parameters_to_context(r->dec, st->codecpar) < 0) { rd_close(r); return RD_ERR_OPEN; }
    r->dec->pkt_timebase = st->time_base;
    r->dec->thread_count = 1;  // deterministic output order and bounded in-flight frames
    if (avcodec_open2(r->dec, codec, NULL) < 0) { rd_close(r); return RD_ERR_OPEN; }
    *out = r;
    return RD_OK;
}

RdTrackIdentity rd_identity(const RdReader *r) { return r->ident; }
size_t rd_peak_cache_bytes(const RdReader *r) { return r->cache_peak; }

// ---- ordinal index ---------------------------------------------------------------------

static int cmp_entry(const void *a, const void *b) {
    const RdEntry *x = a, *y = b;
    if (x->pts != y->pts) return x->pts < y->pts ? -1 : 1;
    return x->decode_index - y->decode_index;  // ties keep decode order: reproducible
}

void rd_sort_entries(RdEntry *e, int64_t n) { qsort(e, (size_t)n, sizeof *e, cmp_entry); }

int rd_count_ties(const RdEntry *e, int64_t n) {
    int groups = 0;
    for (int64_t i = 1; i < n; i++)
        if (e[i].pts == e[i - 1].pts && (i < 2 || e[i - 2].pts != e[i].pts)) groups++;
    return groups;
}

static int cancelled(RdReader *r) { return r->cancel && r->cancel(r->cancel_ctx); }

RdStatus rd_ensure_index(RdReader *r) {
    if (r->indexed) return RD_OK;
    if (r->read_started) {
        // A previous request or an interrupted scan moved the demuxer; index from the start.
        if (av_seek_frame(r->fmt, r->sidx, INT64_MIN, AVSEEK_FLAG_BACKWARD) < 0 &&
            av_seek_frame(r->fmt, r->sidx, 0, AVSEEK_FLAG_BACKWARD) < 0)
            return RD_ERR_SEEK;
    }
    r->read_started = 1;
    AVPacket *pkt = packet_alloc();
    if (!pkt) return RD_ERR_NOMEM;
    RdEntry *e = NULL;
    int64_t n = 0, cap = 0;
    RdStatus st = RD_OK;
    for (;;) {
        int rc = av_read_frame(r->fmt, pkt);
        if (rc == AVERROR_EOF) break;
        if (rc < 0) { st = RD_ERR_INDEX; break; }
        if (pkt->stream_index != r->sidx || pkt->size <= 0) { av_packet_unref(pkt); continue; }
        if (cancelled(r)) { st = RD_ERR_CANCELLED; av_packet_unref(pkt); break; }
        if (n >= MAX_INDEX_PACKETS) { st = RD_ERR_INDEX; av_packet_unref(pkt); break; }
        if (n == cap) {
            cap = cap ? cap * 2 : 256;
            RdEntry *g = realloc(e, (size_t)cap * sizeof *e);
            if (!g) { st = RD_ERR_NOMEM; av_packet_unref(pkt); break; }
            e = g;
        }
        e[n] = (RdEntry){ .pts = pkt->pts, .dts = pkt->dts, .pos = pkt->pos, .duration = pkt->duration,
                          .decode_index = (int)n, .key = (pkt->flags & AV_PKT_FLAG_KEY) != 0 };
        if (pkt->pts == AV_NOPTS_VALUE) { e[n].pts = pkt->dts; e[n].pts_from_dts = 1; }
        if (e[n].pts == AV_NOPTS_VALUE) { st = RD_ERR_INDEX; av_packet_unref(pkt); break; }
        n++;
        av_packet_unref(pkt);
    }
    packet_free(&pkt);
    if (st != RD_OK || n == 0) { free(e); return st != RD_OK ? st : RD_ERR_INDEX; }
    rd_sort_entries(e, n);
    free(r->e);
    r->e = e;
    r->n = n;

    // Exclusive display end: last picture's pts + its packet duration; container duration when the packet has none.
    const RdEntry *last = &e[n - 1];
    if (last->duration > 0) { r->end_pts = last->pts + last->duration; r->end_source = "last pts + packet duration"; }
    else if (r->fmt->duration != AV_NOPTS_VALUE) {
        r->end_pts = r->clip_zero + av_rescale_q(r->fmt->duration, AV_TIME_BASE_Q, r->tb);
        r->end_source = "container duration";
    } else { r->end_pts = last->pts + 1; r->end_source = "last pts + 1 tick (no duration known)"; }

    r->tie_groups = rd_count_ties(e, n);
    r->short_durations = 0;
    r->keyframes = 0;
    for (int64_t i = 0; i < n; i++) {
        if (e[i].key) r->keyframes++;
        // Informational only: muxer block durations are not gap evidence (the fixtures carry a default
        // duration on held pictures); a picture stays current until the next distinct pts.
        if (e[i].duration > 0 && i + 1 < n && e[i + 1].pts > e[i].pts && e[i].pts + e[i].duration < e[i + 1].pts)
            r->short_durations++;
    }
    r->indexed = 1;
    return RD_OK;
}

void rd_info(RdReader *r, RdInfo *o) {
    memset(o, 0, sizeof *o);
    o->stream_index = r->ident.stream_index; o->fingerprint = r->ident.fingerprint;
    o->codec_id = r->ident.codec_id; o->width = r->ident.width; o->height = r->ident.height;
    o->time_base = r->tb; o->clip_zero_pts = r->clip_zero;
    if (r->indexed) {
        o->picture_count = r->n; o->first_pts = r->e[0].pts; o->display_end_pts = r->end_pts;
        o->leading_gap_ticks = r->e[0].pts - r->clip_zero;
        o->tie_groups = r->tie_groups; o->short_durations = r->short_durations; o->keyframes = r->keyframes;
        o->display_end_source = r->end_source;
    }
}

const RdEntry *rd_entries(RdReader *r, int64_t *count) { *count = r->indexed ? r->n : 0; return r->e; }

// ---- key construction and validation ---------------------------------------------------

static void fill_key(RdReader *r, int64_t ord, RdKey *k) {
    int64_t g0 = ord, g1 = ord;
    while (g0 > 0 && r->e[g0 - 1].pts == r->e[ord].pts) g0--;
    while (g1 + 1 < r->n && r->e[g1 + 1].pts == r->e[ord].pts) g1++;
    int64_t next = g1 + 1 < r->n ? r->e[g1 + 1].pts : r->end_pts;
    k->stream_index = r->sidx;
    k->ordinal = ord;
    k->pts = r->e[ord].pts;
    k->time_base = r->tb;
    k->clip_pts = k->pts - r->clip_zero;
    k->display_end_pts = next;
    k->tie_count = (int)(g1 - g0 + 1);
    k->tie_index = (int)(ord - g0);
}

static RdStatus check_request(RdReader *r, uint64_t gen, RdTrackIdentity t) {
    if (gen != r->generation) return RD_ERR_STALE_GENERATION;
    if (t.stream_index != r->ident.stream_index || t.fingerprint != r->ident.fingerprint ||
        t.codec_id != r->ident.codec_id || t.width != r->ident.width || t.height != r->ident.height)
        return RD_ERR_WRONG_TRACK;
    return RD_OK;
}

RdStatus rd_resolve_time(RdReader *r, uint64_t gen, RdTrackIdentity t, int64_t num, int64_t den, RdKey *key) {
    RdStatus s = check_request(r, gen, t);
    if (s != RD_OK) return s;
    if (den <= 0 || num < 0) return RD_ERR_BAD_ARG;
    if ((s = rd_ensure_index(r)) != RD_OK) return s;
    // Exact integer comparison of tick values against the instant num/den seconds:
    // pts <= clip_zero + num/den / tb  <=>  pts * D <= clip_zero * D + num * tb.den  with D = den * tb.num.
    i128 D = (i128)den * r->tb.num;
    i128 A = (i128)r->clip_zero * D + (i128)num * r->tb.den;
    if (A >= (i128)r->end_pts * D) return RD_ERR_AT_OR_AFTER_END;
    int64_t lo = -1;
    for (int64_t i = 0; i < r->n; i++) {
        if ((i128)r->e[i].pts * D <= A) lo = i; else break;
    }
    if (lo < 0) return RD_ERR_LEADING_GAP;
    fill_key(r, lo, key);
    return RD_OK;
}

// ---- decode ----------------------------------------------------------------------------

static void src_color_props(AVFrame *f) {
    // sws needs a defined matrix; unspecified follows the common height rule.
    if (f->colorspace == AVCOL_SPC_UNSPECIFIED)
        f->colorspace = f->height > 576 ? AVCOL_SPC_BT709 : AVCOL_SPC_BT470BG;
    if (f->color_range == AVCOL_RANGE_UNSPECIFIED) f->color_range = AVCOL_RANGE_MPEG;
}

static RdStatus convert_rgba(RdReader *r, AVFrame *src, RdPicture *out) {
    RdStatus st = RD_ERR_CONVERT;
    AVFrame *dst = frame_alloc();
    SwsContext *sws = sws_alloc_context();
    if (!dst || !sws) { frame_free(&dst); if (sws) sws_free_context(&sws); return RD_ERR_NOMEM; }
    g_live.sws_ctx++;
    size_t bytes = (size_t)src->width * (size_t)src->height * 4;
    if (cache_add(r, bytes) != RD_OK) { st = RD_ERR_CACHE_LIMIT; goto done; }
    uint8_t *rgba = malloc(bytes);
    if (!rgba) { cache_sub(r, bytes); st = RD_ERR_NOMEM; goto done; }
    g_live.buffers++;
    src_color_props(src);
    sws->flags = SWS_BICUBIC | SWS_ACCURATE_RND | SWS_FULL_CHR_H_INT;
    sws->threads = 1;
    dst->format = AV_PIX_FMT_RGBA;
    dst->width = src->width;
    dst->height = src->height;
    dst->colorspace = AVCOL_SPC_RGB;
    dst->color_range = AVCOL_RANGE_JPEG;
    dst->data[0] = rgba;  // caller-owned storage, no AVBufferRef
    dst->linesize[0] = src->width * 4;
    if (sws_scale_frame(sws, dst, src) < 0) { free(rgba); g_live.buffers--; cache_sub(r, bytes); goto done; }
    out->rgba = rgba;
    out->rgba_bytes = bytes;
    out->width = src->width;
    out->height = src->height;
    cache_sub(r, bytes);  // ownership passes to the caller; it no longer counts against the reader cache
    st = RD_OK;
done:
    sws_free_context(&sws);
    g_live.sws_ctx--;
    frame_free(&dst);
    return st;
}

static RdStatus decode_target(RdReader *r, int64_t ord, RdPicture *out) {
    const RdEntry *t = &r->e[ord];
    int64_t g0 = ord;
    while (g0 > 0 && r->e[g0 - 1].pts == t->pts) g0--;
    int want_tie = (int)(ord - g0);

    // Preceding decodable keyframe: the latest key packet at or before the target in decode order.
    const RdEntry *k = NULL;
    for (int64_t i = 0; i < r->n; i++)
        if (r->e[i].key && r->e[i].decode_index <= t->decode_index && (!k || r->e[i].decode_index > k->decode_index))
            k = &r->e[i];
    if (!k) return RD_ERR_SEEK;
    out->keyframe_pts = k->pts;

    r->read_started = 1;
    if (av_seek_frame(r->fmt, r->sidx, k->pts, AVSEEK_FLAG_BACKWARD) < 0) return RD_ERR_SEEK;
    avcodec_flush_buffers(r->dec);  // decoder state from any earlier request must not leak into this one

    RdStatus st = RD_OK;
    AVPacket *pkt = packet_alloc();
    AVFrame *work = frame_alloc(), *kept = frame_alloc();
    if (!pkt || !work || !kept) { st = RD_ERR_NOMEM; goto done; }
    // The in-flight decoder output frame counts against the cache from first use.
    size_t work_bytes = (size_t)av_image_get_buffer_size(r->dec->pix_fmt, r->dec->width, r->dec->height, 1);
    if ((st = cache_add(r, work_bytes)) != RD_OK) goto done;
    size_t kept_bytes = 0;

    int landed = 0, eof = 0, found = 0, seen = 0;
    while (!found) {
        if (!eof) {
            int rc = av_read_frame(r->fmt, pkt);
            if (rc < 0) {
                eof = 1;
                avcodec_send_packet(r->dec, NULL);  // drain delayed frames through EOF
            } else {
                if (pkt->stream_index != r->sidx) { av_packet_unref(pkt); continue; }
                if (cancelled(r)) { st = RD_ERR_CANCELLED; av_packet_unref(pkt); goto done; }
                if (!landed) {
                    if (!(pkt->flags & AV_PKT_FLAG_KEY)) { av_packet_unref(pkt); continue; }
                    if (pkt->pos > k->pos) { st = RD_ERR_SEEK; av_packet_unref(pkt); goto done; }
                    landed = 1;
                    out->seek_landed_exact = pkt->pos == k->pos;
                }
                out->packets_read++;
                int sr = avcodec_send_packet(r->dec, pkt);
                av_packet_unref(pkt);
                if (sr < 0 && sr != AVERROR(EAGAIN)) { st = RD_ERR_DECODE; goto done; }
            }
        }
        for (;;) {
            int rr = avcodec_receive_frame(r->dec, work);
            if (rr == AVERROR(EAGAIN)) break;
            if (rr == AVERROR_EOF) { if (!found) st = RD_ERR_NOT_FOUND; eof = 2; break; }
            if (rr < 0) { st = RD_ERR_DECODE; goto done; }
            out->frames_decoded++;
            int64_t fp = work->pts != AV_NOPTS_VALUE ? work->pts : work->best_effort_timestamp;
            if (fp == t->pts) {
                if (seen++ == want_tie) {
                    kept_bytes = frame_bytes(work);
                    if ((st = cache_add(r, kept_bytes)) != RD_OK) goto done;
                    av_frame_ref(kept, work);
                    found = 1;
                    out->drained = eof != 0;
                    av_frame_unref(work);
                    break;
                }
            } else if (fp > t->pts) {
                // Decoders emit in presentation order, so the wanted picture is missing from the stream.
                st = RD_ERR_NOT_FOUND;
                av_frame_unref(work);
                goto done;
            }
            av_frame_unref(work);
        }
        if (eof == 2 && !found) { if (st == RD_OK) st = RD_ERR_NOT_FOUND; goto done; }
    }
    st = convert_rgba(r, kept, out);
done:
    if (kept && kept->buf[0]) cache_sub(r, frame_bytes(kept));
    cache_sub(r, (size_t)av_image_get_buffer_size(r->dec->pix_fmt, r->dec->width, r->dec->height, 1));
    packet_free(&pkt);
    frame_free(&work);
    frame_free(&kept);
    if (st != RD_OK) avcodec_flush_buffers(r->dec);  // leave the decoder clean after failure or cancellation
    return st;
}

RdStatus rd_read_picture(RdReader *r, const RdKeyRequest *req, RdPicture *out) {
    memset(out, 0, sizeof *out);
    RdStatus s = check_request(r, req->generation, req->track);
    if (s != RD_OK) return s;
    if ((s = rd_ensure_index(r)) != RD_OK) return s;
    if (req->ordinal < 0 || req->ordinal >= r->n) return RD_ERR_ORDINAL_RANGE;
    // The request's own pts and time base must name the same picture the ordinal does.
    if (req->time_base.num != r->tb.num || req->time_base.den != r->tb.den ||
        req->pts != r->e[req->ordinal].pts)
        return RD_ERR_KEY_MISMATCH;
    r->cache_peak_req = r->cache_now;
    fill_key(r, req->ordinal, &out->key);
    s = decode_target(r, req->ordinal, out);
    out->peak_cache_bytes = r->cache_peak_req;
    if (s != RD_OK) rd_picture_free(out);
    return s;
}

void rd_picture_free(RdPicture *p) {
    if (p->rgba) { free(p->rgba); g_live.buffers--; p->rgba = NULL; }
}

RdStatus rd_write_png(const RdPicture *p, const char *path) {
    RdStatus st = RD_ERR_PNG;
    const AVCodec *codec = avcodec_find_encoder(AV_CODEC_ID_PNG);
    if (!codec || !p->rgba) return RD_ERR_PNG;
    AVCodecContext *enc = avcodec_alloc_context3(codec);
    AVFrame *f = frame_alloc();
    AVPacket *pk = packet_alloc();
    FILE *fp = NULL;
    if (enc) g_live.codec_ctx++;
    if (!enc || !f || !pk) goto done;
    enc->width = p->width; enc->height = p->height;
    enc->pix_fmt = AV_PIX_FMT_RGBA;
    enc->time_base = (AVRational){ 1, 1 };
    if (avcodec_open2(enc, codec, NULL) < 0) goto done;
    f->format = AV_PIX_FMT_RGBA; f->width = p->width; f->height = p->height;
    f->data[0] = p->rgba; f->linesize[0] = p->width * 4;
    if (avcodec_send_frame(enc, f) < 0) goto done;
    avcodec_send_frame(enc, NULL);
    if (avcodec_receive_packet(enc, pk) < 0) goto done;
    fp = fopen(path, "wb");
    if (!fp || fwrite(pk->data, 1, (size_t)pk->size, fp) != (size_t)pk->size) goto done;
    if (fclose(fp) != 0) { fp = NULL; goto done; }
    fp = NULL;
    st = RD_OK;
done:
    if (fp) fclose(fp);
    if (enc) { avcodec_free_context(&enc); g_live.codec_ctx--; }
    packet_free(&pk);
    frame_free(&f);
    return st;
}
