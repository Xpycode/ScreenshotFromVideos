// Task 2.2 experiment reader: one exact full-resolution picture from a local video file
// through FFmpeg, on its own demux/decode handle. Knows nothing about fixture markers or
// the manifest; it must work on unmarked footage.
#ifndef MKV_READER_H
#define MKV_READER_H

#include <stddef.h>
#include <stdint.h>
#include <libavutil/rational.h>

typedef enum {
    RD_OK = 0,
    RD_ERR_OPEN,
    RD_ERR_NO_VIDEO,
    RD_ERR_BAD_ARG,
    RD_ERR_STALE_GENERATION,
    RD_ERR_WRONG_TRACK,
    RD_ERR_ORDINAL_RANGE,
    RD_ERR_KEY_MISMATCH,
    RD_ERR_LEADING_GAP,
    RD_ERR_AT_OR_AFTER_END,
    RD_ERR_SEEK,
    RD_ERR_DECODE,
    RD_ERR_NOT_FOUND,
    RD_ERR_CANCELLED,
    RD_ERR_CACHE_LIMIT,
    RD_ERR_CONVERT,
    RD_ERR_PNG,
    RD_ERR_NOMEM,
    RD_ERR_INDEX
} RdStatus;

const char *rd_status_name(RdStatus s);

// Verified physical track. stream_index alone is not trusted: codec, coded dimensions and a
// fingerprint of the track's own header data (codec extradata, title, language, profile, flags)
// must also match what the opener verified. FFmpeg 9.1 does not expose the Matroska track number
// (AVStream.id is 0 for every track), so the fingerprint stands in for it.
typedef struct {
    int stream_index;
    uint64_t fingerprint;
    int codec_id;   // AVCodecID
    int width, height;
} RdTrackIdentity;

// One packet of the selected track, listed in presentation order after sorting.
typedef struct {
    int64_t pts;       // integer, in the stream time base
    int64_t dts;
    int64_t pos;       // byte position of the packet in the file
    int64_t duration;  // 0 when the container gave none
    int decode_index;  // order in which the packets were demuxed
    int key;
    int pts_from_dts;  // pts was missing and dts was used
} RdEntry;

// Raw source key of one picture. Identity is (stream_index, ordinal, pts, time_base);
// never rounded through floating seconds.
typedef struct {
    int stream_index;
    int64_t ordinal;         // presentation-order index within the selected track
    int64_t pts;
    AVRational time_base;
    int64_t clip_pts;        // pts minus clip zero, same time base
    int64_t display_end_pts; // pts at which this picture stops being the current one
    int tie_count;           // pictures sharing this pts (1 = no tie)
    int tie_index;           // position of this picture inside its tie group
} RdKey;

// Request keyed by clip generation, verified track, ordinal and integer pts + time base.
typedef struct {
    uint64_t generation;
    RdTrackIdentity track;
    int64_t ordinal;
    int64_t pts;
    AVRational time_base;
} RdKeyRequest;

typedef struct {
    RdKey key;
    int width, height;
    uint8_t *rgba;          // owned by the caller: free with rd_picture_free
    size_t rgba_bytes;
    size_t peak_cache_bytes; // peak decoded-image bytes held by this request
    int packets_read, frames_decoded;
    int64_t keyframe_pts;    // keyframe decoding started from
    int seek_landed_exact;   // first packet after the seek was the planned keyframe packet
    int drained;             // target was only produced while draining at EOF
} RdPicture;

typedef struct {
    int stream_index, codec_id, width, height;
    uint64_t fingerprint;
    AVRational time_base;
    int64_t clip_zero_pts;     // container/clip zero in stream ticks
    int64_t picture_count;     // valid once the index exists
    int64_t first_pts;
    int64_t display_end_pts;   // exclusive end, valid once the index exists
    int64_t leading_gap_ticks;
    int tie_groups, short_durations, keyframes;
    const char *display_end_source;
} RdInfo;

typedef struct RdReader RdReader;
typedef int (*RdCancelFn)(void *ctx);  // return nonzero to cancel; polled once per packet

// Live-object counters (leak evidence). All zero after every reader is closed.
typedef struct { int format_ctx, codec_ctx, frames, packets, sws_ctx, buffers; } RdLive;
RdLive rd_live(void);

RdStatus rd_open(const char *path, uint64_t generation, size_t max_cache_bytes, RdReader **out);
void rd_close(RdReader *r);                       // releases every handle; safe on NULL
void rd_set_cancel(RdReader *r, RdCancelFn fn, void *ctx);
RdStatus rd_ensure_index(RdReader *r);            // builds ordinal information on demand
void rd_info(RdReader *r, RdInfo *out);
RdTrackIdentity rd_identity(const RdReader *r);
size_t rd_peak_cache_bytes(const RdReader *r);    // lifetime peak
const RdEntry *rd_entries(RdReader *r, int64_t *count); // presentation order, after index

// Resolve a clip-relative instant (seconds num/den, exact) to a key.
RdStatus rd_resolve_time(RdReader *r, uint64_t generation, RdTrackIdentity track,
                         int64_t num, int64_t den, RdKey *key);
// Read the picture named by a key request. Validates generation, track, ordinal range and pts/time base.
RdStatus rd_read_picture(RdReader *r, const RdKeyRequest *req, RdPicture *out);
void rd_picture_free(RdPicture *p);
RdStatus rd_write_png(const RdPicture *p, const char *path);

// Pure helper exposed for the tie self-test: sort entries into presentation order (stable by decode order).
void rd_sort_entries(RdEntry *e, int64_t n);
int rd_count_ties(const RdEntry *e, int64_t n);
#endif
