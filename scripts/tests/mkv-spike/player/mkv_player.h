// libmpv player adapter for the direct-MKV spike (task 2.1).
//
// One clip generation per MKVPlayer. The adapter owns an offscreen OpenGL render target (CGL, no window),
// drives mpv through the render API, and answers one question: which source picture is on the surface
// right now? See README.md for what the pinned libmpv can and cannot establish.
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
    int64_t ordinal;     // index in presentation (PTS-sorted) order of the verified stream's packets
    int64_t pts;         // integer PTS in time_base units (container timeline, not rebased)
    int tb_num, tb_den;  // stream time base
    int64_t clip_us;     // clip-zero time of the picture: pts * tb - clip origin, microseconds
} MKVKey;

typedef struct {
    bool resolved;       // false: identity not established; reason says why
    MKVKey key;          // valid only when resolved
    char reason[200];
    uint64_t present_seq;  // presentation sequence number this answer is about
    bool presented_new_frame;  // the render call that produced the surface consumed a new mpv frame
    char detail[400];    // raw signals recorded at that presentation (for evidence)
} MKVIdentity;

typedef void (*MKVLogFn)(void *ctx, const char *line);

// Open a clip. Resolves the verified track with libavformat (default non-cover video stream, else first
// supported in file order), builds the packet PTS index for it, starts mpv paused on that track.
// Returns NULL and fills err on failure.
MKVPlayer *mkvp_open(const char *path, int64_t generation, MKVLogFn log, void *log_ctx, char *err, size_t errlen);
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
// Replace the clip's content is done by closing this player and opening a new generation.

// Presentation barrier (test hook): while held, pump() never calls render, so the surface keeps the
// picture already presented while mpv decodes and queues whatever was requested.
void mkvp_set_hold(MKVPlayer *p, bool hold);
bool mkvp_is_held(const MKVPlayer *p);

// One cooperative step: drain mpv events, and render (consume a frame or redraw) unless held.
// Returns the number of render calls made. Call it repeatedly from one thread.
int mkvp_pump(MKVPlayer *p);
// Force a redraw render (no new frame expected) even without an update flag. Ignored while held.
int mkvp_request_redraw(MKVPlayer *p);
// Display-link style host: render on every pump, not only when mpv reports a new frame.
void mkvp_set_redraw_always(MKVPlayer *p, bool on);
// Pump until nothing changes for settle_ms of wall time (or timeout_ms). Returns renders made.
int mkvp_pump_until_quiet(MKVPlayer *p, int settle_ms, int timeout_ms);

// Surface: tightly packed top-down RGBA of the last presented picture.
const uint8_t *mkvp_surface(const MKVPlayer *p, int *w, int *h);
uint64_t mkvp_present_seq(const MKVPlayer *p);

// Key for the picture on the surface. Never answers from a pending seek target, the clock, or a deadline.
void mkvp_identify(MKVPlayer *p, MKVIdentity *out);

// Test-only escape hatches used by the check driver to show failing cases.
// Raw core view (what a naive adapter would report): time-pos mapped to a key, ignoring the surface.
void mkvp_naive_core_key(MKVPlayer *p, MKVIdentity *out);
int64_t mkvp_events_seen(const MKVPlayer *p, int event_id);

#endif
