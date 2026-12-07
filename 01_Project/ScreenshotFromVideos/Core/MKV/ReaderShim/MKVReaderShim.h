// MKVReaderShim: exact picture reads from a local Matroska file through FFmpeg (direct-MKV task 2.1).
// Ported from the experiment's scripts/tests/mkv-spike/reader/reader.c. One MKVRReader owns one
// AVFormatContext and one decoder, so every reader has its own read position. A reader is not
// thread-safe: the Swift side confines each one to a single serial queue.
//
// This header exposes no FFmpeg types, so the Swift module needs no FFmpeg headers.
#ifndef SFV_MKV_READER_SHIM_H
#define SFV_MKV_READER_SHIM_H

#include <stddef.h>
#include <stdint.h>

typedef enum {
    MKVR_OK = 0,
    MKVR_ERR_BAD_ARG,
    MKVR_ERR_OPEN,           // not a readable Matroska file (missing, damaged header, other format)
    MKVR_ERR_NO_VIDEO,       // streams exist, but no moving-picture track and no audio
    MKVR_ERR_AUDIO_ONLY,     // audio, but no moving-picture track (cover art does not count)
    MKVR_ERR_UNSUPPORTED,    // a moving-picture track exists, but none is H.264 8-bit; MKVRInfo names it
    MKVR_ERR_TRACK_CHANGED,  // the expected stream index or header fingerprint no longer matches
    MKVR_ERR_NO_INDEX,
    MKVR_ERR_INDEX,          // no decodable picture, or a timestamp is missing
    MKVR_ERR_ORDINAL_RANGE,
    MKVR_ERR_SEEK,
    MKVR_ERR_INDEX_DRIFT,    // packets read back disagree with the index (file changed while open)
    MKVR_ERR_DECODE,
    MKVR_ERR_NOT_FOUND,      // the decoder never produced the picture (damaged stream)
    MKVR_ERR_CANCELLED,
    MKVR_ERR_CACHE_LIMIT,
    MKVR_ERR_CONVERT,
    MKVR_ERR_NOMEM
} MKVRStatus;

typedef struct MKVRReader MKVRReader;

/// Verified physical track. FFmpeg reports AVStream.id 0 for every Matroska track, so the stream
/// index is paired with a fingerprint of the track header (extradata, profile, level, size,
/// disposition, metadata such as title and language).
typedef struct {
    int32_t stream_index;
    uint64_t fingerprint;
    int32_t codec_id;
    int32_t coded_width, coded_height;
} MKVRTrack;

typedef struct {
    MKVRTrack track;
    int32_t time_base_num, time_base_den;
    /// Picture size after pixel aspect and orientation.
    int32_t display_width, display_height;
    /// Orientation from the display matrix (Matroska Projection), as FFmpeg's CLI applies it:
    /// output (x, y) reads source (u, v) = transpose ? (y, x) : (x, y), then flip_x/flip_y mirror u/v.
    int32_t orient_transpose, orient_flip_x, orient_flip_y;
    /// Counterclockwise turn of the coded picture in degrees (0, 90, 180, 270), for reports.
    int32_t rotation_ccw;
    int32_t sar_num, sar_den;
    int32_t bit_depth;
    int32_t has_audio;           // an audio track with an available decoder
    int32_t color_primaries, color_trc, color_space, color_range;  // AVColor* values
    int64_t start_time_us;       // container start; INT64_MIN when unknown
    int64_t duration_us;         // container duration; INT64_MIN when unknown
    int32_t frame_rate_num, frame_rate_den;  // nominal (display only); 0/0 when unknown
    int32_t nb_streams, video_tracks, audio_tracks, attached_pictures;
    /// Index of the chosen track among the moving-picture tracks (cover art excluded), in file order.
    int32_t video_position;
    char codec_name[32];         // FFmpeg name of the chosen, or refused, video track ("h264", "hevc")
    char profile_name[48];
} MKVRInfo;

/// One packet of the selected track. Listed in presentation order (PTS, ties by decode order).
typedef struct {
    int64_t pts;          // integer, stream time base (dts when the packet had no pts)
    int64_t dts;
    int64_t pos;          // byte position in the file
    int64_t duration;     // 0 when the container gave none (informational only)
    int32_t decode_index; // demux order among the indexed packets
    int32_t key;
} MKVREntry;

typedef struct {
    int64_t count;
    int64_t display_end_pts;     // exclusive end of the last picture
    int32_t truncated;           // reading stopped early (cut or damaged file); entries are the readable prefix.
                                 // 1: read error or damaged packet, 2: the header declares a longer duration
                                 // than any track's data reaches
    int32_t skipped_leading;     // packets before the first keyframe, left out (undecodable)
    int32_t keyframes;
    int32_t tie_groups;          // groups of pictures sharing one PTS
    int32_t pts_from_dts;
    int32_t display_end_source;  // 0 last pts + packet duration, 1 container end, 2 last pts + 1 tick
    int64_t declared_end_us;     // container start + duration from the header; INT64_MIN when unknown
    int64_t data_end_us;         // latest packet end over all tracks; INT64_MIN when none
} MKVRIndexInfo;

/// Polled once per packet. progress is 0...1 while indexing and -1 otherwise.
/// Return nonzero to cancel.
typedef int32_t (*MKVRPollFn)(void *ctx, double progress);

typedef struct {
    uint8_t *rgba;          // RGBX, 8 bits per channel; free with mkvr_rgba_free (or mkvr_picture_free)
    size_t bytes;
    size_t bytes_per_row;
    int32_t width, height;
    int64_t ordinal, pts;
    int64_t keyframe_pts;   // keyframe the decode started from (when it seeked)
    int32_t seeked;         // 0: continued the previous in-order read without seeking
    int32_t packets_read, frames_decoded;
    int32_t drained;        // produced only while draining at end of stream
    size_t peak_cache_bytes;
} MKVRPicture;

/// Process-wide counts of live objects (leak evidence). All zero once every reader is closed and
/// every picture buffer is freed.
typedef struct {
    int32_t readers, format_ctx, codec_ctx, frames, packets, sws_ctx, buffers;
} MKVRLive;

MKVRLive mkvr_live(void);
const char *mkvr_status_name(MKVRStatus status);

/// Opens a local file as Matroska only (no probing of other formats, `file` protocol only).
/// want_stream < 0 selects the track: the default supported moving-picture track, else the first
/// supported in file order, ignoring cover art. want_stream >= 0 requires that stream with
/// want_fingerprint (MKVR_ERR_TRACK_CHANGED otherwise). info is filled as far as known, also on
/// MKVR_ERR_UNSUPPORTED. max_cache_bytes bounds the decoded pictures a read may hold at once.
MKVRStatus mkvr_open(const char *path, int32_t want_stream, uint64_t want_fingerprint,
                     size_t max_cache_bytes, MKVRInfo *info, MKVRReader **out);
void mkvr_close(MKVRReader *reader);

/// Demuxes every packet of the selected track (no decoding) and sorts them into presentation order.
MKVRStatus mkvr_build_index(MKVRReader *reader, MKVRPollFn poll, void *ctx);
/// Installs an index built by another reader of the same track (copied).
MKVRStatus mkvr_adopt_index(MKVRReader *reader, const MKVREntry *entries, int64_t count,
                            int64_t display_end_pts, int32_t truncated);
void mkvr_index_info(const MKVRReader *reader, MKVRIndexInfo *out);
/// Presentation-order entries (mkvr_index_info count); NULL before an index exists.
const MKVREntry *mkvr_index_entries(const MKVRReader *reader);

size_t mkvr_peak_cache_bytes(const MKVRReader *reader);
size_t mkvr_cache_limit(const MKVRReader *reader);

/// Decodes exactly the picture at a presentation ordinal, oriented and pixel-aspect corrected,
/// scaled to fit max_width x max_height (0 = full size; never enlarged). With sequential set,
/// a read that follows an earlier sequential read of a lower ordinal continues decoding instead
/// of seeking. Identity comes from the packet each output frame was decoded from.
MKVRStatus mkvr_read(MKVRReader *reader, int64_t ordinal, int32_t max_width, int32_t max_height,
                     int32_t sequential, MKVRPollFn poll, void *ctx, MKVRPicture *out);
void mkvr_picture_free(MKVRPicture *picture);
void mkvr_rgba_free(void *rgba, size_t bytes);

#endif
