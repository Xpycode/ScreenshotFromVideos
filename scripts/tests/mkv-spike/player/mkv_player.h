// libmpv player adapter for the direct-MKV spike (tasks 2.1, 2.4).
//
// One clip generation per MKVPlayer. The adapter owns an offscreen OpenGL render target (CGL, no window),
// drives mpv through the render API, and answers one question: which source picture is on the surface
// right now? Since task 2.4 the answer comes from the drawn-frame tag that the patched libmpv (task 2.3,
// MPV_RENDER_PARAM_DRAWN_FRAME_INFO) fills in each render call from the very frame that call draws.
// See README.md.
#ifndef MKV_PLAYER_H
#define MKV_PLAYER_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

typedef struct MKVPlayer MKVPlayer;

// Frame key agreed for tasks 2.1/2.2/3.1: clip generation + verified physical track (FFmpeg stream
// index) + presentation ordinal + integer PTS with its rational time base.
typedef struct {
    int64_t generation;
    int stream_index;
    int64_t ordinal;     // index in presentation (PTS-sorted) order of the verified stream's packets;
                         // MKVP_ORDINAL_PENDING (-1) while the packet index is suspended (task 3.1): the key is
                         // then generation + stream + integer PTS/time base, and the ordinal is resolved later
    int64_t pts;         // integer PTS in time_base units (container timeline, not rebased)
    int tb_num, tb_den;  // stream time base
    int64_t clip_us;     // clip-zero time of the picture: pts * tb - clip origin, microseconds
} MKVKey;

#define MKVP_ORDINAL_PENDING (-1)

typedef struct {
    bool resolved;       // false: identity not established; reason says why
    MKVKey key;          // valid only when resolved
    char reason[200];
    uint64_t present_seq;  // presentation sequence number this answer is about
    bool presented_new_frame;  // the render call that produced the surface consumed a new mpv frame
    char detail[400];    // raw signals recorded at that presentation (for evidence)
    // Drawn-frame tag of the render call that produced the surface (task 2.4).
    uint64_t tag_flags;  // MPV_RENDER_DRAWN_FRAME_* bits
    uint64_t frame_id;   // mpv vo_frame id (0: no picture); unique per video output only
    double tag_pts;      // seconds, player timeline (valid when tag_flags has PTS)
    int core_pause;      // mpv "pause" right after that render call (1 paused, 0 playing, -1 unknown); logging only
    long long vo_drops;  // mpv frame-drop-count right after that render call (-1 unknown); logging only
} MKVIdentity;

// Text form of a drawn-frame flag set, e.g. "FILLED|PICTURE|PTS|REDRAW|SAME".
void mkvp_tag_flags_str(uint64_t flags, char *out, size_t n);

typedef void (*MKVLogFn)(void *ctx, const char *line);

// Open a clip. Resolves the verified track with libavformat (default non-cover video stream, else first
// supported in file order), builds the packet PTS index for it, starts mpv paused on that track.
// Returns NULL and fills err on failure, including when the loaded libmpv does not fill the drawn-frame tag
// (an unpatched library ignores the parameter; checked with one render call before the file is loaded).
MKVPlayer *mkvp_open(const char *path, int64_t generation, MKVLogFn log, void *log_ctx, char *err, size_t errlen);
// Task 3.1: open with the full packet index suspended (MKVP_OPEN_DEFER_INDEX). Only the stream headers are read
// (avformat_find_stream_info) to select and verify the track; the first picture is shown without the index. Keys
// carry the integer PTS (tag pts on the stream's tick grid, within a quarter tick) and MKVP_ORDINAL_PENDING until
// mkvp_build_index() runs; after that, identify() resolves the ordinal by exact PTS (equal-PTS tie: UNRESOLVED).
#define MKVP_OPEN_DEFER_INDEX 1u
MKVPlayer *mkvp_open_ex(const char *path, int64_t generation, unsigned flags, MKVLogFn log, void *log_ctx, char *err,
                        size_t errlen);
// Build the suspended packet index now (own AVFormatContext, pump thread). 0 on success. No-op when already built.
int mkvp_build_index(MKVPlayer *p);
bool mkvp_index_ready(const MKVPlayer *p);
void mkvp_close(MKVPlayer *p);

// Verified track facts (from libavformat), for logs and cross-checks.
int mkvp_stream_index(const MKVPlayer *p);
int mkvp_mpv_track_id(const MKVPlayer *p);
int mkvp_picture_count(const MKVPlayer *p);
int mkvp_width(const MKVPlayer *p);
int mkvp_height(const MKVPlayer *p);
// 1 when mpv's own automatic choice (before the adapter forced vid) was the verified stream, 0 if not.
int mkvp_mpv_auto_choice_matched(const MKVPlayer *p);
int64_t mkvp_pts_at(const MKVPlayer *p, int ordinal);
double mkvp_clip_origin_s(const MKVPlayer *p);

// Transport. All asynchronous: the picture only changes when mkvp_pump() renders.
int mkvp_seek_clip_ms(MKVPlayer *p, double clip_ms);   // absolute, exact
int mkvp_set_pause(MKVPlayer *p, bool pause);
int mkvp_step(MKVPlayer *p, int direction);            // +1 frame-step, -1 frame-back-step
int mkvp_set_speed(MKVPlayer *p, double speed);        // playback speed (slow playback for screenshots)
// Replace the clip's content is done by closing this player and opening a new generation.

// Presentation barrier (test hook): while held, pump() never calls render, so the surface keeps the
// picture already presented while mpv decodes and queues whatever was requested.
void mkvp_set_hold(MKVPlayer *p, bool hold);
bool mkvp_is_held(const MKVPlayer *p);

// One cooperative step: drain mpv events, and render (consume a frame or redraw) unless held.
// Returns the number of render calls made. Call it repeatedly from one thread.
int mkvp_pump(MKVPlayer *p);
// Non-NULL once a render call came back without the drawn-frame tag (unpatched libmpv): a hard error.
const char *mkvp_fatal(const MKVPlayer *p);
// Force a redraw render (no new frame expected) even without an update flag. Ignored while held.
int mkvp_request_redraw(MKVPlayer *p);
// Display-link style host: render on every pump, not only when mpv reports a new frame.
void mkvp_set_redraw_always(MKVPlayer *p, bool on);
// Pump until nothing changes for settle_ms of wall time (or timeout_ms). Returns renders made.
int mkvp_pump_until_quiet(MKVPlayer *p, int settle_ms, int timeout_ms);

// Surface: tightly packed top-down RGBA of the last presented picture.
const uint8_t *mkvp_surface(const MKVPlayer *p, int *w, int *h);
uint64_t mkvp_present_seq(const MKVPlayer *p);

// Key for the picture on the surface: the drawn-frame tag of the render call that produced it, mapped through
// the libavformat packet index. Never answers from a pending seek target, the clock, or a deadline.
// UNRESOLVED only for "no picture", an equal-PTS tie, a picture without a timestamp or a timestamp that is
// not a packet PTS of the verified stream (the last two are not expected and the checker fails on them).
void mkvp_identify(MKVPlayer *p, MKVIdentity *out);

// Test-only escape hatches used by the check driver to show failing cases.
// Raw core view (what a naive adapter would report): time-pos mapped to a key, ignoring the surface.
void mkvp_naive_core_key(MKVPlayer *p, MKVIdentity *out);
int64_t mkvp_events_seen(const MKVPlayer *p, int event_id);

#endif
