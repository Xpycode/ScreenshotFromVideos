//
//  MKVPlayerShim.h
//  ScreenshotFromVideos
//
//  The OpenGL side of the MKV player (direct-MKV plan, task 2.2), ported from the experiment's
//  scripts/tests/mkv-spike/player/mkv_player.c. It owns an offscreen CGL context and libmpv's
//  render context, renders each picture into an IOSurface the caller supplies, and returns the
//  drawn-frame tag that the patched libmpv filled for that very render call
//  (MPV_RENDER_PARAM_DRAWN_FRAME_INFO). The tag, not the clock, names the picture.
//
//  This header deliberately avoids the libmpv and FFmpeg headers (they belong to the MediaStackC
//  module); the mpv handle is passed as an opaque pointer.
//
//  Threading: every function except create's update callback is called from ONE serial queue
//  (the render queue). The update callback runs on a libmpv thread and must only schedule work.
//

#ifndef SFV_MKV_PLAYER_SHIM_H
#define SFV_MKV_PLAYER_SHIM_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include <IOSurface/IOSurfaceRef.h>

struct mpv_handle;
typedef struct MKVPShimRenderer MKVPShimRenderer;

/// The drawn-frame tag of one render call (copied from mpv_render_drawn_frame_info).
typedef struct {
    /// mpv_render_drawn_frame_flag bits; MPV_RENDER_DRAWN_FRAME_FILLED (1) is set by a patched libmpv.
    uint64_t flags;
    /// mpv's vo_frame id of the drawn picture (0: no picture). Unique per video output only.
    uint64_t frame_id;
    /// Presentation timestamp of the drawn picture in seconds, on the player timeline.
    double pts;
    /// Return value of mpv_render_context_render (negative: libmpv error code).
    int render_rc;
} MKVPShimDrawnFrame;

#define MKVPS_DRAWN_FILLED (1ull << 0)
#define MKVPS_DRAWN_PICTURE (1ull << 1)
#define MKVPS_DRAWN_PTS (1ull << 2)
#define MKVPS_DRAWN_REDRAW (1ull << 3)
#define MKVPS_DRAWN_SAME_PICTURE (1ull << 4)
#define MKVPS_DRAWN_SKIPPED (1ull << 5)

/// libmpv's render-update callback. Called on a libmpv thread; must not call libmpv.
typedef void (*MKVPShimUpdateCallback)(void *context);

/// Creates the offscreen CGL context (OpenGL 3.2 core) and the libmpv OpenGL render context.
/// Returns NULL and fills `error` on failure. Must be called before `loadfile`.
MKVPShimRenderer *mkvps_renderer_create(struct mpv_handle *mpv, MKVPShimUpdateCallback update, void *update_context,
                                        char *error, size_t error_length);

/// mpv_render_context_update: returns MKVPS_UPDATE_FRAME when a new frame waits to be rendered.
uint64_t mkvps_renderer_update(MKVPShimRenderer *renderer);
#define MKVPS_UPDATE_FRAME (1ull << 0)

/// Renders into `surface` (32-bit BGRA, any size) and fills `drawn` with the tag of the frame this call drew.
/// `block` passes MPV_RENDER_PARAM_BLOCK_FOR_TARGET_TIME (1: wait for the frame's display time).
/// The GL work is finished (glFinish) before returning, so the surface holds exactly that picture.
/// Reports the swap to libmpv afterwards. Returns the render call's result (negative on error).
int mkvps_renderer_render(MKVPShimRenderer *renderer, IOSurfaceRef surface, int block, MKVPShimDrawnFrame *drawn);

/// Forgets the GL objects cached for a surface (call before releasing a pooled surface).
void mkvps_renderer_forget_surface(MKVPShimRenderer *renderer, IOSurfaceRef surface);

/// Frees the libmpv render context, then the GL objects and the CGL context. After it returns, libmpv
/// never calls the update callback again. Must run before mpv_terminate_destroy. NULL is ignored.
void mkvps_renderer_free(MKVPShimRenderer *renderer);

/// Text form of a drawn-frame flag set, e.g. "FILLED|PICTURE|PTS|REDRAW|SAME".
void mkvps_flags_string(uint64_t flags, char *out, size_t length);

#endif
