//
//  MKVPlayerShim.c
//  ScreenshotFromVideos
//
//  OpenGL render side of the MKV player (direct-MKV task 2.2). Ported from the experiment's
//  scripts/tests/mkv-spike/player/mkv_player.c (gl_setup, do_render): the same CGL 3.2 core
//  offscreen context and the same render call with MPV_RENDER_PARAM_DRAWN_FRAME_INFO. What changed:
//  the target is an IOSurface-backed texture (so Core Animation can show it without a readback)
//  instead of a texture read back with glReadPixels, and the mpv handle, options and events live in
//  Swift (MKVPlaybackController). See MKVPlayerShim.h for the threading rule.
//
#define GL_SILENCE_DEPRECATION 1
// Xcode imports the OpenGL headers as a Clang module, where the macro above has no effect; the
// OpenGL path is deliberate (mpv 0.42's own macOS outputs need Metal/Vulkan), so silence it here.
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
#include "MKVPlayerShim.h"

#include <dlfcn.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include <OpenGL/CGLIOSurface.h>
#include <OpenGL/OpenGL.h>
#include <OpenGL/gl3.h>
#include <OpenGL/gl3ext.h>

#include <mpv/client.h>
#include <mpv/render.h>
#include <mpv/render_gl.h>

// The drawn-frame tag is the identity source; building against unpatched headers is an error,
// and an unpatched library at run time is caught by the FILLED check in the Swift caller.
#ifndef MPV_RENDER_HAS_DRAWN_FRAME_INFO
#error "mpv/render.h lacks MPV_RENDER_PARAM_DRAWN_FRAME_INFO: build against the patched media stack"
#endif

_Static_assert(MKVPS_DRAWN_FILLED == MPV_RENDER_DRAWN_FRAME_FILLED, "flag mirror");
_Static_assert(MKVPS_DRAWN_PICTURE == MPV_RENDER_DRAWN_FRAME_PICTURE, "flag mirror");
_Static_assert(MKVPS_DRAWN_PTS == MPV_RENDER_DRAWN_FRAME_PTS, "flag mirror");
_Static_assert(MKVPS_DRAWN_REDRAW == MPV_RENDER_DRAWN_FRAME_REDRAW, "flag mirror");
_Static_assert(MKVPS_DRAWN_SAME_PICTURE == MPV_RENDER_DRAWN_FRAME_SAME_PICTURE, "flag mirror");
_Static_assert(MKVPS_DRAWN_SKIPPED == MPV_RENDER_DRAWN_FRAME_SKIPPED, "flag mirror");
_Static_assert(MKVPS_UPDATE_FRAME == MPV_RENDER_UPDATE_FRAME, "flag mirror");

#define MKVPS_MAX_TARGETS 16

typedef struct {
    IOSurfaceRef surface;  // retained while cached
    GLuint texture, framebuffer;
    int width, height;
} Target;

struct MKVPShimRenderer {
    CGLContextObj cgl;
    mpv_render_context *render;
    Target targets[MKVPS_MAX_TARGETS];
};

static void set_error(char *error, size_t length, const char *format, ...) __attribute__((format(printf, 3, 4)));
static void set_error(char *error, size_t length, const char *format, ...) {
    if (!error || !length) return;
    va_list ap;
    va_start(ap, format);
    vsnprintf(error, length, format, ap);
    va_end(ap);
}

static void *gl_proc(void *context, const char *name) {
    (void)context;
    return dlsym(RTLD_DEFAULT, name);
}

MKVPShimRenderer *mkvps_renderer_create(struct mpv_handle *mpv, MKVPShimUpdateCallback update, void *update_context,
                                        char *error, size_t error_length) {
    MKVPShimRenderer *r = calloc(1, sizeof *r);
    if (!r) { set_error(error, error_length, "out of memory"); return NULL; }

    CGLPixelFormatObj pixel_format = NULL;
    GLint count = 0;
    CGLPixelFormatAttribute accelerated[] = {kCGLPFAOpenGLProfile, (CGLPixelFormatAttribute)kCGLOGLPVersion_3_2_Core,
                                             kCGLPFAAccelerated, kCGLPFAAllowOfflineRenderers,
                                             (CGLPixelFormatAttribute)0};
    CGLPixelFormatAttribute any[] = {kCGLPFAOpenGLProfile, (CGLPixelFormatAttribute)kCGLOGLPVersion_3_2_Core,
                                     kCGLPFAAllowOfflineRenderers, (CGLPixelFormatAttribute)0};
    CGLError cgl_error = CGLChoosePixelFormat(accelerated, &pixel_format, &count);
    if (cgl_error != kCGLNoError || !pixel_format) cgl_error = CGLChoosePixelFormat(any, &pixel_format, &count);
    if (cgl_error != kCGLNoError || !pixel_format) {
        set_error(error, error_length, "no OpenGL pixel format: %s", CGLErrorString(cgl_error));
        free(r);
        return NULL;
    }
    cgl_error = CGLCreateContext(pixel_format, NULL, &r->cgl);
    CGLDestroyPixelFormat(pixel_format);
    if (cgl_error != kCGLNoError) {
        set_error(error, error_length, "CGLCreateContext: %s", CGLErrorString(cgl_error));
        free(r);
        return NULL;
    }
    CGLSetCurrentContext(r->cgl);

    mpv_opengl_init_params gl_init = {.get_proc_address = gl_proc, .get_proc_address_ctx = NULL};
    mpv_render_param params[] = {
        {MPV_RENDER_PARAM_API_TYPE, (void *)MPV_RENDER_API_TYPE_OPENGL},
        {MPV_RENDER_PARAM_OPENGL_INIT_PARAMS, &gl_init},
        {MPV_RENDER_PARAM_INVALID, NULL}};
    int rc = mpv_render_context_create(&r->render, (mpv_handle *)mpv, params);
    if (rc < 0) {
        set_error(error, error_length, "mpv_render_context_create: %s", mpv_error_string(rc));
        CGLSetCurrentContext(NULL);
        CGLDestroyContext(r->cgl);
        free(r);
        return NULL;
    }
    mpv_render_context_set_update_callback(r->render, update, update_context);
    return r;
}

uint64_t mkvps_renderer_update(MKVPShimRenderer *r) {
    if (!r || !r->render) return 0;
    CGLSetCurrentContext(r->cgl);
    return mpv_render_context_update(r->render);
}

static void release_target(Target *t) {
    if (t->framebuffer) glDeleteFramebuffers(1, &t->framebuffer);
    if (t->texture) glDeleteTextures(1, &t->texture);
    if (t->surface) CFRelease(t->surface);
    memset(t, 0, sizeof *t);
}

// The framebuffer drawing into `surface`, created on first use. Returns NULL when GL refuses it.
static Target *target_for(MKVPShimRenderer *r, IOSurfaceRef surface) {
    int width = (int)IOSurfaceGetWidth(surface), height = (int)IOSurfaceGetHeight(surface);
    Target *free_slot = NULL;
    for (int i = 0; i < MKVPS_MAX_TARGETS; i++) {
        Target *t = &r->targets[i];
        if (t->surface == surface && t->width == width && t->height == height) return t;
        if (!t->surface && !free_slot) free_slot = t;
    }
    if (!free_slot) {  // the pool outgrew the cache: recycle the first slot
        free_slot = &r->targets[0];
        release_target(free_slot);
    }
    Target *t = free_slot;
    glGenTextures(1, &t->texture);
    glBindTexture(GL_TEXTURE_RECTANGLE, t->texture);
    CGLError cgl_error = CGLTexImageIOSurface2D(r->cgl, GL_TEXTURE_RECTANGLE, GL_RGBA, width, height, GL_BGRA,
                                                GL_UNSIGNED_INT_8_8_8_8_REV, surface, 0);
    glBindTexture(GL_TEXTURE_RECTANGLE, 0);
    if (cgl_error != kCGLNoError) {
        glDeleteTextures(1, &t->texture);
        t->texture = 0;
        return NULL;
    }
    glGenFramebuffers(1, &t->framebuffer);
    glBindFramebuffer(GL_FRAMEBUFFER, t->framebuffer);
    glFramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_RECTANGLE, t->texture, 0);
    if (glCheckFramebufferStatus(GL_FRAMEBUFFER) != GL_FRAMEBUFFER_COMPLETE) {
        glBindFramebuffer(GL_FRAMEBUFFER, 0);
        release_target(t);
        return NULL;
    }
    glBindFramebuffer(GL_FRAMEBUFFER, 0);
    CFRetain(surface);
    t->surface = surface;
    t->width = width;
    t->height = height;
    return t;
}

int mkvps_renderer_render(MKVPShimRenderer *r, IOSurfaceRef surface, int block, MKVPShimDrawnFrame *drawn) {
    memset(drawn, 0, sizeof *drawn);
    if (!r || !r->render || !surface) { drawn->render_rc = MPV_ERROR_INVALID_PARAMETER; return drawn->render_rc; }
    CGLSetCurrentContext(r->cgl);
    Target *t = target_for(r, surface);
    if (!t) { drawn->render_rc = MPV_ERROR_GENERIC; return drawn->render_rc; }

    // Top-down rows: with an FBO target and no flip, row 0 in memory is the top of the picture
    // (the experiment read the same orientation back with glReadPixels), which is how Core
    // Animation shows an IOSurface.
    mpv_opengl_fbo fbo = {.fbo = (int)t->framebuffer, .w = t->width, .h = t->height, .internal_format = 0};
    int flip = 0;
    mpv_render_drawn_frame_info tag;
    memset(&tag, 0, sizeof tag);  // an unpatched libmpv ignores the parameter: FILLED then stays 0
    mpv_render_param params[] = {
        {MPV_RENDER_PARAM_OPENGL_FBO, &fbo},
        {MPV_RENDER_PARAM_FLIP_Y, &flip},
        {MPV_RENDER_PARAM_BLOCK_FOR_TARGET_TIME, &block},
        {MPV_RENDER_PARAM_DRAWN_FRAME_INFO, &tag},
        {MPV_RENDER_PARAM_INVALID, NULL}};
    int rc = mpv_render_context_render(r->render, params);
    // The surface is this call's output: finish the GL work before anyone can show or read it.
    glFinish();
    mpv_render_context_report_swap(r->render);

    drawn->flags = tag.flags;
    drawn->frame_id = tag.frame_id;
    drawn->pts = tag.pts;
    drawn->render_rc = rc;
    return rc;
}

void mkvps_renderer_forget_surface(MKVPShimRenderer *r, IOSurfaceRef surface) {
    if (!r || !surface) return;
    CGLSetCurrentContext(r->cgl);
    for (int i = 0; i < MKVPS_MAX_TARGETS; i++)
        if (r->targets[i].surface == surface) release_target(&r->targets[i]);
}

void mkvps_renderer_free(MKVPShimRenderer *r) {
    if (!r) return;
    CGLSetCurrentContext(r->cgl);
    // libmpv's rule: the render context goes before the mpv core; after this returns the update
    // callback is never called again.
    if (r->render) mpv_render_context_free(r->render);
    r->render = NULL;
    for (int i = 0; i < MKVPS_MAX_TARGETS; i++) release_target(&r->targets[i]);
    CGLSetCurrentContext(NULL);
    CGLDestroyContext(r->cgl);
    free(r);
}

void mkvps_flags_string(uint64_t f, char *out, size_t n) {
    snprintf(out, n, "%s%s%s%s%s%s", f & MKVPS_DRAWN_FILLED ? "FILLED" : "NOT-FILLED",
             f & MKVPS_DRAWN_PICTURE ? "|PICTURE" : "", f & MKVPS_DRAWN_PTS ? "|PTS" : "",
             f & MKVPS_DRAWN_REDRAW ? "|REDRAW" : "", f & MKVPS_DRAWN_SAME_PICTURE ? "|SAME" : "",
             f & MKVPS_DRAWN_SKIPPED ? "|SKIPPED" : "");
}
