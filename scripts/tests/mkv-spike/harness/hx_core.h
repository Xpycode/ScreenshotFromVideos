// Task 3.1 harness core: wires the libmpv player adapter (task 2.4, which picture is on the surface) to the
// independent FFmpeg reader (task 2.2, one exact full-resolution picture) for Copy and Save.
//
// Rules this file enforces (see README.md):
// * The key comes only from the presented surface (mkvp_identify, the drawn-frame tag). Never from a seek
//   request, a pending target, the clock or screen pixels. The picture that is published is decoded by the
//   reader from that key; no surface pixels are ever copied.
// * The surface is held (presentation barrier) for the whole action, so the key and the surface cannot move.
// * An unresolved identity, a track mismatch, an ambiguous (tied) PTS or a stale generation fails with a
//   specific status BEFORE any file is written or the pasteboard is touched.
// * A result is published only if its generation is still the session's current generation.
//
// Threading: everything except the asynchronous read worker runs on the host's pump thread.
#ifndef HX_CORE_H
#define HX_CORE_H

#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>

#include "mkv_player.h"
#include "reader.h"

typedef enum {
    HX_OK = 0,
    HX_ERR_UNRESOLVED,        // the presented surface has no established key (e.g. no picture yet)
    HX_ERR_TRACK_MISMATCH,    // reader and player do not agree on the verified track
    HX_ERR_PTS_NOT_IN_STREAM, // ordinal pending and the reader's index has no packet with that PTS
    HX_ERR_AMBIGUOUS_TIE,     // ordinal pending and several pictures share that PTS
    HX_ERR_READ,              // reader refused or failed (rd status in the message)
    HX_ERR_SURFACE_MOVED,     // the surface changed during the action (barrier violated)
    HX_ERR_STALE_GENERATION,  // the clip was replaced before publication; nothing published
    HX_ERR_ENCODE,            // PNG encoding failed
    HX_ERR_WRITE,             // disk write failed
    HX_ERR_PASTEBOARD,        // pasteboard write failed
    HX_ERR_BUSY,              // an asynchronous request is already in flight
} HxStatus;
const char *hx_status_name(HxStatus s);

typedef struct HxSession HxSession;

// Publication target: the host's pasteboard. Implemented in hx_core.m with NSPasteboard: the headless driver
// passes a private named pasteboard, the visible app the general pasteboard of its own login.
typedef struct HxPasteboard HxPasteboard;
HxPasteboard *hx_pasteboard_named(const char *name);   // NULL name: general pasteboard
long hx_pasteboard_change_count(HxPasteboard *pb);
void hx_pasteboard_release(HxPasteboard *pb);           // releases a named pasteboard globally

typedef void (*HxLogFn)(void *ctx, const char *line);

typedef struct {
    char action[96];
    HxStatus status;
    char error[400];
    // latched at the start of the action, with the barrier held
    bool barrier_was_held;
    uint64_t present_seq;          // presentation whose key was latched
    uint64_t present_seq_after;    // must equal present_seq
    MKVIdentity ident;             // the surface's identity at the latch
    char ordinal_source[48];       // "player-index", "reader-index (player ordinal pending)"
    // read
    RdKey rkey;
    int width, height;
    size_t peak_cache_bytes;       // reader peak for this request
    int packets_read, frames_decoded;
    // publication
    long pb_count_before, pb_count_after;
    char disk_path[1200];
    bool published;
    double ms_latch, ms_read, ms_publish, ms_total;
} HxResult;

// Opens the player (optionally with the index suspended) and two independent readers on the same path and
// generation: one for Copy/Save, one for background reads. Fails if the reader and player disagree on the track.
HxSession *hx_open(const char *path, int64_t generation, unsigned player_flags, HxLogFn log, void *log_ctx, char *err,
                   size_t errlen);
void hx_close(HxSession *s);
MKVPlayer *hx_player(HxSession *s);
int64_t hx_generation(const HxSession *s);
const char *hx_path(const HxSession *s);

// Copy and save the presented picture. out_dir/<action>.png is written (atomically) only on success; the
// pasteboard is replaced only on success. surface_png (optional, headless evidence) receives the latched surface.
// keep_held: leave the barrier held after the action (lets a visible host screenshot the latched surface).
HxStatus hx_copy_save(HxSession *s, const char *action, const char *out_dir, HxPasteboard *pb, const char *surface_png,
                      bool keep_held, HxResult *res);

// Asynchronous variant for the clip-replacement case. hx_request_begin latches the key exactly like hx_copy_save
// and starts the read on a worker thread; the worker waits while the gate is closed. hx_request_finish joins it
// and publishes only if the request's generation is the current one of `current` (the session now on screen).
HxStatus hx_request_begin(HxSession *s, const char *action, bool gate_closed, HxResult *res);
void hx_request_open_gate(HxSession *s);
void hx_request_cancel(HxSession *s);           // the worker's cancel callback returns true from now on
bool hx_request_pending(const HxSession *s);
HxStatus hx_request_finish(HxSession *origin, HxSession *current, const char *out_dir, HxPasteboard *pb, HxResult *res);
// Close the player of a session whose clip is being replaced; its readers stay alive for a pending request.
void hx_retire_player(HxSession *s);
// Submit this session's last latched key to another session's reader (stale key to new reader).
RdStatus hx_submit_key_to(HxSession *origin_key_holder, HxSession *other_reader, const HxResult *latched);

// Background reads on the session's second reader, on a worker thread, while the host keeps pumping.
// ordinals: presentation ordinals from the background reader's own index. PNGs go to out_dir/<prefix>-<ord>.png.
int hx_background_start(HxSession *s, const int64_t *ordinals, int n, const char *out_dir, const char *prefix);
bool hx_background_done(HxSession *s);
int hx_background_join(HxSession *s, char *summary, size_t n);   // returns number of failed reads

// RGBA -> PNG bytes (ImageIO). Caller frees *out with free().
int hx_png_encode(const uint8_t *rgba, int w, int h, uint8_t **out, size_t *len);
int hx_write_file_atomic(const char *path, const uint8_t *bytes, size_t len);

// Ordinal lookup by exact integer PTS in presentation-ordered entries (used while the player's ordinal is
// pending). Returns the ordinal, -1 when absent, -2 when tied. Exposed for the tie self-test.
int64_t hx_ordinal_for_pts(const RdEntry *e, int64_t n, int64_t pts);

// ---- direct-file evidence ----
// In-process fd sampler (proc_pidinfo): every vnode and socket fd of this process, polled every period_us.
void hx_trace_start(int period_us);
void hx_trace_stop(const char *tsv_path);
// Blocking-open detector: FIFOs placed as sibling sidecars. Any open-for-read of one of them blocks until this
// watcher opens the write end, so an open cannot slip between samples. Records each hit.
void hx_fifo_watch_start(const char *const *paths, int n);
int hx_fifo_watch_stop(const char *tsv_path);   // returns number of FIFO opens observed
void hx_dump_loaded_images(const char *path);
bool hx_fifo_watch_active(void);
bool hx_trace_active(void);

double hx_now_ms(void);

#endif
