// libmpv player adapter for the direct-MKV spike (tasks 2.1, 2.4). See mkv_player.h and README.md.
//
// Threading: every function here is called from ONE thread (the "pump thread"). mpv's own core, demux,
// decoder and VO threads are internal. The render API (mpv_render_context_*) is only touched from the
// pump thread, with the offscreen CGL context made current on it.
#define GL_SILENCE_DEPRECATION 1
#include "mkv_player.h"

#include <dlfcn.h>
#include <math.h>
#include <pthread.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

#include <OpenGL/OpenGL.h>
#include <OpenGL/gl3.h>

#include <libavcodec/avcodec.h>
#include <libavformat/avformat.h>
#include <libavutil/avutil.h>
#include <mpv/client.h>
#include <mpv/render.h>
#include <mpv/render_gl.h>

// Task 2.4 needs the task 2.3 libmpv patch. Building against an unpatched header is a compile error, not a
// silent fallback to inference; an unpatched *library* at run time is caught by the FILLED check below.
#ifndef MPV_RENDER_HAS_DRAWN_FRAME_INFO
#error "mpv/render.h lacks MPV_RENDER_PARAM_DRAWN_FRAME_INFO: build against the task 2.3 patched libmpv (DEPS_RUN)"
#endif

// ------------------------------------------------------------------------------------------------
typedef struct {
    int pause, seeking, core_idle;  // -1 unknown
    double time_pos;                // NAN when unavailable
    long long est_frame;            // -1 when unavailable
    long long drops;                // vo frame-drop-count, -1 unknown
} Snap;

typedef struct {
    uint64_t seq;
    bool consumed_new;      // update() reported UPDATE_FRAME before this render
    uint64_t info_flags;    // NEXT_FRAME_INFO before the render
    int64_t info_target;
    Snap before, after;
    uint64_t update_after;  // update() flags right after the render
    uint64_t mpv_time_us;
    char why[200];          // result of the identity rule at the time of presentation
    int render_rc;
    mpv_render_drawn_frame_info tag;  // filled by mpv_render_context_render() for the frame it drew
    bool resolved;
    int64_t ordinal;        // when resolved; MKVP_ORDINAL_PENDING while the index is suspended
    int64_t pts_int;        // when resolved: integer PTS of the drawn picture in the stream time base
    int64_t restarts_at;    // PLAYBACK_RESTART count at the time
    int64_t seeks_issued_at;
} Present;

struct MKVPlayer {
    int64_t generation;
    MKVLogFn log;
    void *log_ctx;
    char path[4096];

    // verified track (libavformat)
    int stream_index;
    int tb_num, tb_den;
    int width, height;
    int64_t *pts_sorted;   // presentation-ordered integer PTS of the verified stream
    int npics;
    int tie_count;
    bool index_ready;      // false while the packet index is suspended (MKVP_OPEN_DEFER_INDEX)
    double clip_origin_s;  // clip zero on the container timeline (rebase-start-time=no)
    int mpv_track_id;
    int auto_matched;

    // mpv
    mpv_handle *mpv;
    mpv_render_context *rc;
    CGLContextObj cgl;
    GLuint fbo, tex;
    uint8_t *rgba;         // top-down
    uint8_t *tmp;
    bool hold;
    bool redraw_requested;
    bool redraw_always;     // render on every pump (display-link style) instead of only on UPDATE_FRAME

    // bookkeeping
    uint64_t present_seq;
    Present last;
    bool have_last;
    int64_t ev_restart, ev_seek, ev_reconfig, ev_endfile, ev_loaded;
    int64_t seeks_issued;   // frame-producing commands issued (seek / step)
    bool eof;
    char fatal[300];        // set when a render call returned without the drawn-frame tag
};

static int do_render(MKVPlayer *p, uint64_t update_flags);
static void logf_(MKVPlayer *p, const char *fmt, ...) __attribute__((format(printf, 2, 3)));
static void logf_(MKVPlayer *p, const char *fmt, ...) {
    if (!p->log) return;
    char buf[1024];
    va_list ap; va_start(ap, fmt); vsnprintf(buf, sizeof buf, fmt, ap); va_end(ap);
    p->log(p->log_ctx, buf);
}
static void seterr(char *err, size_t n, const char *fmt, ...) __attribute__((format(printf, 3, 4)));
static void seterr(char *err, size_t n, const char *fmt, ...) {
    if (!err || !n) return;
    va_list ap; va_start(ap, fmt); vsnprintf(err, n, fmt, ap); va_end(ap);
}

static int cmp_i64(const void *a, const void *b) {
    int64_t x = *(const int64_t *)a, y = *(const int64_t *)b;
    return (x > y) - (x < y);
}

// ---- libavformat: verified track + packet PTS index -----------------------------------------------
static int scan_packets(MKVPlayer *p, AVFormatContext *fc);
// Select and verify the track from the stream headers; with scan, also build the packet PTS index.
static int index_with_ffmpeg(MKVPlayer *p, bool scan, char *err, size_t errlen) {
    AVFormatContext *fc = NULL;
    AVDictionary *o = NULL;
    av_dict_set(&o, "protocol_whitelist", "file", 0);   // local file only (task 3.1 direct-file evidence)
    int rc = avformat_open_input(&fc, p->path, NULL, &o);
    av_dict_free(&o);
    if (rc < 0) { seterr(err, errlen, "libavformat cannot open the file (%d)", rc); return -1; }
    if ((rc = avformat_find_stream_info(fc, NULL)) < 0) {
        avformat_close_input(&fc);
        seterr(err, errlen, "libavformat cannot read stream info (%d)", rc);
        return -1;
    }
    // Default supported moving-picture track, else first supported in file order; cover art excluded.
    int pick = -1, first = -1;
    for (unsigned i = 0; i < fc->nb_streams; i++) {
        const AVStream *s = fc->streams[i];
        if (s->codecpar->codec_type != AVMEDIA_TYPE_VIDEO) continue;
        if (s->disposition & AV_DISPOSITION_ATTACHED_PIC) continue;
        if (!avcodec_find_decoder(s->codecpar->codec_id)) continue;
        if (first < 0) first = (int)i;
        if (pick < 0 && (s->disposition & AV_DISPOSITION_DEFAULT)) pick = (int)i;
    }
    if (pick < 0) pick = first;
    if (pick < 0) {
        avformat_close_input(&fc);
        seterr(err, errlen, "no supported moving-picture video track");
        return -1;
    }
    const AVStream *vs = fc->streams[pick];
    p->stream_index = pick;
    p->tb_num = vs->time_base.num;
    p->tb_den = vs->time_base.den;
    p->width = vs->codecpar->width;
    p->height = vs->codecpar->height;
    p->clip_origin_s = 0.0;
    if (scan) scan_packets(p, fc);
    avformat_close_input(&fc);
    return 0;
}

static int scan_packets(MKVPlayer *p, AVFormatContext *fc) {
    int pick = p->stream_index;
    size_t cap = 256, n = 0;
    int64_t *v = malloc(cap * sizeof *v);
    AVPacket *pkt = av_packet_alloc();
    while (av_read_frame(fc, pkt) >= 0) {
        if (pkt->stream_index == pick && pkt->pts != AV_NOPTS_VALUE && !(pkt->flags & AV_PKT_FLAG_DISCARD)) {
            if (n == cap) { cap *= 2; v = realloc(v, cap * sizeof *v); }
            v[n++] = pkt->pts;
        }
        av_packet_unref(pkt);
    }
    av_packet_free(&pkt);
    qsort(v, n, sizeof *v, cmp_i64);
    p->tie_count = 0;
    for (size_t i = 1; i < n; i++) if (v[i] == v[i - 1]) p->tie_count++;
    free(p->pts_sorted);
    p->pts_sorted = v;
    p->npics = (int)n;
    p->index_ready = true;
    return 0;
}

// Task 3.1: build the suspended index on its own libavformat handle (the player's mpv instance is untouched).
int mkvp_build_index(MKVPlayer *p) {
    if (p->index_ready) return 0;
    AVFormatContext *fc = NULL;
    AVDictionary *o = NULL;
    av_dict_set(&o, "protocol_whitelist", "file", 0);
    int rc = avformat_open_input(&fc, p->path, NULL, &o);
    av_dict_free(&o);
    if (rc < 0) { logf_(p, "index: libavformat cannot open the file (%d)", rc); return -1; }
    scan_packets(p, fc);
    avformat_close_input(&fc);
    logf_(p, "index built after open: pictures=%d ties=%d", p->npics, p->tie_count);
    return 0;
}
bool mkvp_index_ready(const MKVPlayer *p) { return p->index_ready; }

// Map a container-timeline time (seconds) to a presentation ordinal. -1 if no packet PTS lies within
// a quarter of a time-base tick (or 20 us, whichever is larger) or the match is a tied PTS.
static int64_t ordinal_for_time(const MKVPlayer *p, double sec, int *tie) {
    double tick = (double)p->tb_num / (double)p->tb_den;
    double want = sec / tick;
    int lo = 0, hi = p->npics - 1, best = -1;
    double bd = 1e300;
    while (lo <= hi) {                       // find nearest by binary search then check neighbours
        int mid = (lo + hi) / 2;
        double d = (double)p->pts_sorted[mid] - want;
        if (fabs(d) < bd) { bd = fabs(d); best = mid; }
        if (d < 0) lo = mid + 1; else hi = mid - 1;
    }
    for (int k = best - 1; k <= best + 1; k++) {
        if (k < 0 || k >= p->npics) continue;
        double d = fabs((double)p->pts_sorted[k] - want);
        if (d < bd) { bd = d; best = k; }
    }
    if (best < 0) return -1;
    double tol = fmax(0.25, 20e-6 / tick);
    if (bd > tol) return -1;
    *tie = (best > 0 && p->pts_sorted[best - 1] == p->pts_sorted[best]) ||
           (best + 1 < p->npics && p->pts_sorted[best + 1] == p->pts_sorted[best]);
    return best;
}

// ---- mpv helpers -------------------------------------------------------------------------------------
static void snap_take(MKVPlayer *p, Snap *s) {
    int f;
    s->pause = mpv_get_property(p->mpv, "pause", MPV_FORMAT_FLAG, &f) >= 0 ? f : -1;
    s->seeking = mpv_get_property(p->mpv, "seeking", MPV_FORMAT_FLAG, &f) >= 0 ? f : -1;
    s->core_idle = mpv_get_property(p->mpv, "core-idle", MPV_FORMAT_FLAG, &f) >= 0 ? f : -1;
    double d;
    s->time_pos = mpv_get_property(p->mpv, "time-pos", MPV_FORMAT_DOUBLE, &d) >= 0 ? d : NAN;
    int64_t i;
    s->est_frame = mpv_get_property(p->mpv, "estimated-frame-number", MPV_FORMAT_INT64, &i) >= 0 ? i : -1;
    s->drops = mpv_get_property(p->mpv, "frame-drop-count", MPV_FORMAT_INT64, &i) >= 0 ? i : -1;
}

static void snap_str(const Snap *s, char *out, size_t n) {
    snprintf(out, n, "pause=%d seeking=%d idle=%d time-pos=%.6f est-frame=%lld vo-drops=%lld", s->pause,
             s->seeking, s->core_idle, s->time_pos, s->est_frame, s->drops);
}

// critical: refusal is fatal. compiled_out_ok: "option not found" is accepted because the pinned build
// has the feature compiled out (Lua/JS scripting, ytdl hook, OSC), which isolates at least as well.
static void set_opt_ex(MKVPlayer *p, const char *name, const char *val, bool critical, bool compiled_out_ok, int *bad) {
    int rc = mpv_set_option_string(p->mpv, name, val);
    if (rc == MPV_ERROR_OPTION_NOT_FOUND && compiled_out_ok) {
        logf_(p, "option %s absent from this libmpv build (feature compiled out): ok", name);
    } else if (rc < 0) {
        logf_(p, "option %s=%s FAILED: %s", name, val, mpv_error_string(rc));
        if (critical) (*bad)++;
    }
}
static void set_opt(MKVPlayer *p, const char *name, const char *val, bool critical, int *bad) {
    set_opt_ex(p, name, val, critical, false, bad);
}

static void drain_events(MKVPlayer *p) {
    for (;;) {
        mpv_event *e = mpv_wait_event(p->mpv, 0);
        if (e->event_id == MPV_EVENT_NONE) break;
        switch (e->event_id) {
        case MPV_EVENT_PLAYBACK_RESTART: p->ev_restart++; p->redraw_requested = true; logf_(p, "event playback-restart #%lld", (long long)p->ev_restart); break;
        case MPV_EVENT_SEEK: p->ev_seek++; logf_(p, "event seek #%lld", (long long)p->ev_seek); break;
        case MPV_EVENT_VIDEO_RECONFIG: p->ev_reconfig++; logf_(p, "event video-reconfig"); break;
        case MPV_EVENT_FILE_LOADED: p->ev_loaded++; logf_(p, "event file-loaded"); break;
        case MPV_EVENT_END_FILE: p->ev_endfile++; logf_(p, "event end-file"); break;
        case MPV_EVENT_LOG_MESSAGE: {
            mpv_event_log_message *m = e->data;
            size_t l = strlen(m->text);
            logf_(p, "mpv[%s/%s] %.*s", m->prefix, m->level, (int)(l && m->text[l - 1] == '\n' ? l - 1 : l), m->text);
            break;
        }
        default: break;
        }
    }
}

static const char *kPlayerThreadNote = "single pump thread";

// ---- GL ---------------------------------------------------------------------------------------------
static void *gl_proc(void *ctx, const char *name) {
    (void)ctx;
    return dlsym(RTLD_DEFAULT, name);
}

static int gl_setup(MKVPlayer *p, char *err, size_t errlen) {
    CGLPixelFormatObj pix = NULL; GLint npix = 0; CGLError ce;
    CGLPixelFormatAttribute accel[] = {kCGLPFAOpenGLProfile, (CGLPixelFormatAttribute)kCGLOGLPVersion_3_2_Core,
                                       kCGLPFAAccelerated, kCGLPFAAllowOfflineRenderers, (CGLPixelFormatAttribute)0};
    CGLPixelFormatAttribute soft[] = {kCGLPFAOpenGLProfile, (CGLPixelFormatAttribute)kCGLOGLPVersion_3_2_Core,
                                      kCGLPFAAllowOfflineRenderers, (CGLPixelFormatAttribute)0};
    ce = CGLChoosePixelFormat(accel, &pix, &npix);
    if (ce != kCGLNoError || !pix) { logf_(p, "accelerated CGL pixel format unavailable (%s); trying any renderer", CGLErrorString(ce)); ce = CGLChoosePixelFormat(soft, &pix, &npix); }
    if (ce != kCGLNoError || !pix) { seterr(err, errlen, "no CGL pixel format: %s", CGLErrorString(ce)); return -1; }
    ce = CGLCreateContext(pix, NULL, &p->cgl);
    CGLDestroyPixelFormat(pix);
    if (ce != kCGLNoError) { seterr(err, errlen, "CGLCreateContext: %s", CGLErrorString(ce)); return -1; }
    CGLSetCurrentContext(p->cgl);
    glGenTextures(1, &p->tex);
    glBindTexture(GL_TEXTURE_2D, p->tex);
    glTexImage2D(GL_TEXTURE_2D, 0, GL_RGBA8, p->width, p->height, 0, GL_RGBA, GL_UNSIGNED_BYTE, NULL);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_NEAREST);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_NEAREST);
    glGenFramebuffers(1, &p->fbo);
    glBindFramebuffer(GL_FRAMEBUFFER, p->fbo);
    glFramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D, p->tex, 0);
    if (glCheckFramebufferStatus(GL_FRAMEBUFFER) != GL_FRAMEBUFFER_COMPLETE) {
        seterr(err, errlen, "offscreen framebuffer incomplete");
        return -1;
    }
    glClearColor(0.f, 0.f, 0.f, 1.f);
    glClear(GL_COLOR_BUFFER_BIT);
    p->rgba = calloc((size_t)p->width * p->height, 4);
    p->tmp = calloc((size_t)p->width * p->height, 4);
    return 0;
}

// ---- open / close -----------------------------------------------------------------------------------
MKVPlayer *mkvp_open(const char *path, int64_t generation, MKVLogFn log, void *log_ctx, char *err, size_t errlen) {
    return mkvp_open_ex(path, generation, 0, log, log_ctx, err, errlen);
}

MKVPlayer *mkvp_open_ex(const char *path, int64_t generation, unsigned flags, MKVLogFn log, void *log_ctx, char *err,
                        size_t errlen) {
    (void)kPlayerThreadNote;
    if (!path || path[0] != '/') { seterr(err, errlen, "clip path must be absolute"); return NULL; }
    MKVPlayer *p = calloc(1, sizeof *p);
    p->generation = generation;
    p->log = log; p->log_ctx = log_ctx;
    snprintf(p->path, sizeof p->path, "%s", path);
    p->stream_index = -1; p->mpv_track_id = -1;

    bool defer = (flags & MKVP_OPEN_DEFER_INDEX) != 0;
    if (index_with_ffmpeg(p, !defer, err, errlen) < 0) { free(p); return NULL; }
    if (defer)
        logf_(p, "verified track: ffmpeg stream %d tb %d/%d %dx%d; packet index SUSPENDED (keys carry pts, ordinal pending)",
              p->stream_index, p->tb_num, p->tb_den, p->width, p->height);
    else
        logf_(p, "verified track: ffmpeg stream %d tb %d/%d %dx%d pictures=%d ties=%d", p->stream_index, p->tb_num,
              p->tb_den, p->width, p->height, p->npics, p->tie_count);

    if (gl_setup(p, err, errlen) < 0) { mkvp_close(p); return NULL; }

    p->mpv = mpv_create();
    if (!p->mpv) { seterr(err, errlen, "mpv_create failed"); mkvp_close(p); return NULL; }
    int bad = 0;
    // No user configuration, scripts, sidecars, network helpers or automatic file discovery.
    set_opt(p, "config", "no", true, &bad);
    set_opt_ex(p, "load-scripts", "no", true, true, &bad);
    set_opt_ex(p, "ytdl", "no", true, true, &bad);
    set_opt(p, "load-auto-profiles", "no", false, &bad);
    set_opt(p, "load-stats-overlay", "no", false, &bad);
    set_opt(p, "load-osd-console", "no", false, &bad);
    set_opt(p, "load-select", "no", false, &bad);
    set_opt(p, "osc", "no", false, &bad);
    set_opt(p, "input-default-bindings", "no", false, &bad);
    set_opt(p, "input-vo-keyboard", "no", false, &bad);
    set_opt(p, "input-terminal", "no", false, &bad);
    set_opt(p, "terminal", "no", false, &bad);
    set_opt(p, "use-filedir-conf", "no", false, &bad);
    set_opt(p, "resume-playback", "no", false, &bad);
    set_opt(p, "save-position-on-quit", "no", false, &bad);
    // MKV_SPIKE_SIDECAR_POSITIVE_CONTROL=1 (task 3.1 test hook, never set in a product) turns automatic sidecar
    // loading ON, so the harness can show its open detector fires when mpv does open sibling files.
    {
        const char *pc = getenv("MKV_SPIKE_SIDECAR_POSITIVE_CONTROL");
        bool on = pc && !strcmp(pc, "1");
        if (on) logf_(p, "POSITIVE CONTROL: sub-auto=fuzzy audio-file-auto=fuzzy autoload-files=yes (isolation deliberately off)");
        set_opt(p, "sub-auto", on ? "fuzzy" : "no", true, &bad);
        set_opt(p, "audio-file-auto", on ? "fuzzy" : "no", true, &bad);
    }
    set_opt(p, "autocreate-playlist", "no", true, &bad);
    set_opt(p, "cover-art-auto", "no", false, &bad);
    {   // the task 3.1 positive control needs file discovery on as well (autoload-files gates sub-auto/audio-file-auto)
        const char *pc = getenv("MKV_SPIKE_SIDECAR_POSITIVE_CONTROL");
        set_opt(p, "autoload-files", pc && !strcmp(pc, "1") ? "yes" : "no", false, &bad);
    }
    set_opt(p, "access-references", "no", true, &bad);
    set_opt(p, "ordered-chapters", "no", false, &bad);
    set_opt(p, "load-unsafe-playlists", "no", false, &bad);
    set_opt(p, "directory-mode", "ignore", false, &bad);
    set_opt(p, "audio-display", "no", false, &bad);
    // Audio is off unless MKV_SPIKE_AUDIO=yes: with an audio track mpv derives time-pos from the audio clock
    // once video reaches EOF (playloop.c handle_playback_time), so the last picture cannot be identified.
    {
        const char *a = getenv("MKV_SPIKE_AUDIO");
        if (!a || strcmp(a, "yes") != 0) set_opt(p, "aid", "no", true, &bad);
    }
    set_opt(p, "sid", "no", false, &bad);
    set_opt(p, "idle", "yes", true, &bad);
    set_opt(p, "vo", "libmpv", true, &bad);
    set_opt(p, "ao", getenv("MKV_SPIKE_AO") ? getenv("MKV_SPIKE_AO") : "null", false, &bad);
    set_opt(p, "hwdec", getenv("MKV_SPIKE_HWDEC") ? getenv("MKV_SPIKE_HWDEC") : "no", false, &bad);
    set_opt(p, "keep-open", "always", true, &bad);
    set_opt(p, "pause", "yes", true, &bad);
    set_opt(p, "hr-seek", "yes", true, &bad);
    set_opt(p, "hr-seek-framedrop", "no", false, &bad);
    set_opt(p, "framedrop", "no", false, &bad);
    set_opt(p, "video-sync", "audio", false, &bad);
    // Container timeline: time-pos and seeks use the demuxer's own timestamps. Clip zero is container zero.
    set_opt(p, "rebase-start-time", getenv("MKV_SPIKE_REBASE") ? getenv("MKV_SPIKE_REBASE") : "no", true, &bad);
    set_opt(p, "msg-level", "all=warn", false, &bad);
    if (bad) { seterr(err, errlen, "mpv refused %d required isolation option(s); see log", bad); mkvp_close(p); return NULL; }

    int rc = mpv_initialize(p->mpv);
    if (rc < 0) { seterr(err, errlen, "mpv_initialize: %s", mpv_error_string(rc)); mkvp_close(p); return NULL; }
    mpv_request_log_messages(p->mpv, "warn");

    mpv_opengl_init_params gip = {.get_proc_address = gl_proc, .get_proc_address_ctx = NULL};
    mpv_render_param rp[] = {
        {MPV_RENDER_PARAM_API_TYPE, (void *)MPV_RENDER_API_TYPE_OPENGL},
        {MPV_RENDER_PARAM_OPENGL_INIT_PARAMS, &gip},
        {MPV_RENDER_PARAM_INVALID, NULL}};
    rc = mpv_render_context_create(&p->rc, p->mpv, rp);
    if (rc < 0) { seterr(err, errlen, "mpv_render_context_create: %s", mpv_error_string(rc)); mkvp_close(p); return NULL; }

    // Prove the loaded library fills the drawn-frame tag before any picture exists: this first presentation
    // must come back FILLED with "no picture" (background only). An unpatched libmpv fails here.
    do_render(p, 0);
    if (p->fatal[0]) { seterr(err, errlen, "%s", p->fatal); mkvp_close(p); return NULL; }
    if (p->last.render_rc < 0 || (p->last.tag.flags & MPV_RENDER_DRAWN_FRAME_PICTURE)) {
        seterr(err, errlen, "drawn-frame self-check before load: rc=%d flags=%llx (expected FILLED, no picture)",
               p->last.render_rc, (unsigned long long)p->last.tag.flags);
        mkvp_close(p); return NULL;
    }
    logf_(p, "drawn-frame tag self-check: FILLED, no picture before load (presentation #%llu)", (unsigned long long)p->present_seq);

    const char *cmd[] = {"loadfile", path, "replace", NULL};
    rc = mpv_command(p->mpv, cmd);
    if (rc < 0) { seterr(err, errlen, "loadfile: %s", mpv_error_string(rc)); mkvp_close(p); return NULL; }

    // Wait for file-loaded.
    for (int i = 0; i < 1000 && !p->ev_loaded && !p->ev_endfile; i++) {
        mpv_event *e = mpv_wait_event(p->mpv, 0.01);
        if (e->event_id == MPV_EVENT_FILE_LOADED) p->ev_loaded++;
        else if (e->event_id == MPV_EVENT_END_FILE) p->ev_endfile++;
        else if (e->event_id == MPV_EVENT_LOG_MESSAGE) { mpv_event_log_message *m = e->data; logf_(p, "mpv[%s/%s] %s", m->prefix, m->level, m->text); }
    }
    if (!p->ev_loaded) { seterr(err, errlen, "mpv did not load the file"); mkvp_close(p); return NULL; }

    // Map the verified FFmpeg stream onto an mpv track by ff-index; cross-check mpv's own choice.
    int64_t ntr = 0;
    mpv_get_property(p->mpv, "track-list/count", MPV_FORMAT_INT64, &ntr);
    int auto_sel_ff = -2;
    for (int i = 0; i < (int)ntr; i++) {
        char k[96]; char *type = NULL; int64_t id = -1, ff = -1; int sel = 0, art = 0;
        snprintf(k, sizeof k, "track-list/%d/type", i);  mpv_get_property(p->mpv, k, MPV_FORMAT_STRING, &type);
        snprintf(k, sizeof k, "track-list/%d/id", i);    mpv_get_property(p->mpv, k, MPV_FORMAT_INT64, &id);
        snprintf(k, sizeof k, "track-list/%d/ff-index", i); mpv_get_property(p->mpv, k, MPV_FORMAT_INT64, &ff);
        snprintf(k, sizeof k, "track-list/%d/selected", i); mpv_get_property(p->mpv, k, MPV_FORMAT_FLAG, &sel);
        snprintf(k, sizeof k, "track-list/%d/albumart", i); mpv_get_property(p->mpv, k, MPV_FORMAT_FLAG, &art);
        logf_(p, "mpv track %d: type=%s id=%lld ff-index=%lld selected=%d albumart=%d", i, type ? type : "?",
              (long long)id, (long long)ff, sel, art);
        if (type && !strcmp(type, "video")) {
            if (sel) auto_sel_ff = (int)ff;
            if (ff == p->stream_index && !art) p->mpv_track_id = (int)id;
        }
        mpv_free(type);
    }
    p->auto_matched = (auto_sel_ff == p->stream_index);
    double dst = NAN;
    mpv_get_property(p->mpv, "demuxer-start-time", MPV_FORMAT_DOUBLE, &dst);
    logf_(p, "mpv demuxer-start-time=%.6f s (rebase-start-time is %s; clip zero is container zero)", dst,
          getenv("MKV_SPIKE_REBASE") ? getenv("MKV_SPIKE_REBASE") : "no");
    if (p->mpv_track_id < 0) { seterr(err, errlen, "mpv has no video track with ff-index %d", p->stream_index); mkvp_close(p); return NULL; }
    logf_(p, "mpv track id %d is verified stream %d; mpv's own automatic choice was ff-index %d (%s)", p->mpv_track_id,
          p->stream_index, auto_sel_ff, p->auto_matched ? "same" : "DIFFERENT");
    char idstr[16]; snprintf(idstr, sizeof idstr, "%d", p->mpv_track_id);
    mpv_set_property_string(p->mpv, "vid", idstr);
    p->seeks_issued = 1;   // the initial load produces the first picture
    return p;
}

void mkvp_close(MKVPlayer *p) {
    if (!p) return;
    if (p->cgl) CGLSetCurrentContext(p->cgl);
    if (p->rc) mpv_render_context_free(p->rc);
    if (p->mpv) mpv_terminate_destroy(p->mpv);
    if (p->cgl) {
        if (p->fbo) glDeleteFramebuffers(1, &p->fbo);
        if (p->tex) glDeleteTextures(1, &p->tex);
        CGLSetCurrentContext(NULL);
        CGLDestroyContext(p->cgl);
    }
    free(p->pts_sorted); free(p->rgba); free(p->tmp);
    free(p);
}

int mkvp_stream_index(const MKVPlayer *p) { return p->stream_index; }
int mkvp_mpv_track_id(const MKVPlayer *p) { return p->mpv_track_id; }
int mkvp_picture_count(const MKVPlayer *p) { return p->npics; }
int mkvp_width(const MKVPlayer *p) { return p->width; }
int mkvp_height(const MKVPlayer *p) { return p->height; }
int mkvp_mpv_auto_choice_matched(const MKVPlayer *p) { return p->auto_matched; }
int64_t mkvp_pts_at(const MKVPlayer *p, int ordinal) { return ordinal >= 0 && ordinal < p->npics ? p->pts_sorted[ordinal] : -1; }
double mkvp_clip_origin_s(const MKVPlayer *p) { return p->clip_origin_s; }
int64_t mkvp_events_seen(const MKVPlayer *p, int id) {
    switch (id) {
    case MPV_EVENT_PLAYBACK_RESTART: return p->ev_restart;
    case MPV_EVENT_SEEK: return p->ev_seek;
    case MPV_EVENT_VIDEO_RECONFIG: return p->ev_reconfig;
    default: return -1;
    }
}

// ---- transport ---------------------------------------------------------------------------------------
int mkvp_seek_clip_ms(MKVPlayer *p, double clip_ms) {
    char t[64];
    snprintf(t, sizeof t, "%.6f", p->clip_origin_s + clip_ms / 1000.0);
    const char *cmd[] = {"seek", t, "absolute+exact", NULL};
    p->seeks_issued++;
    int rc = mpv_command(p->mpv, cmd);
    logf_(p, "command seek %s absolute+exact -> %s", t, mpv_error_string(rc));
    return rc;
}
int mkvp_set_pause(MKVPlayer *p, bool pause) {
    int f = pause ? 1 : 0;
    int rc = mpv_set_property(p->mpv, "pause", MPV_FORMAT_FLAG, &f);
    logf_(p, "set pause=%d -> %s", f, mpv_error_string(rc));
    return rc;
}
int mkvp_step(MKVPlayer *p, int direction) {
    const char *cmd[] = {direction >= 0 ? "frame-step" : "frame-back-step", NULL};
    p->seeks_issued++;
    int rc = mpv_command(p->mpv, cmd);
    logf_(p, "command %s -> %s", cmd[0], mpv_error_string(rc));
    return rc;
}
int mkvp_set_speed(MKVPlayer *p, double speed) {
    int rc = mpv_set_property(p->mpv, "speed", MPV_FORMAT_DOUBLE, &speed);
    logf_(p, "set speed=%.3f -> %s", speed, mpv_error_string(rc));
    return rc;
}
// Releasing always schedules one redraw: if the hold outlasted the VO's 200 ms wait in flip_page, mpv has
// silently promoted the pending frame to its current frame without an UPDATE_FRAME flag (vo_libmpv.c
// flip_page "Cleanup after the API user is not reacting"), so only a redraw shows it.
void mkvp_set_hold(MKVPlayer *p, bool hold) {
    p->hold = hold;
    if (!hold) p->redraw_requested = true;
    logf_(p, "barrier %s", hold ? "HELD" : "released");
}
bool mkvp_is_held(const MKVPlayer *p) { return p->hold; }

// ---- identity rule -----------------------------------------------------------------------------------
// The key of a presentation is taken from the drawn-frame tag that mpv_render_context_render() filled for
// that very call (task 2.3 patch: copied under ctx->lock from the vo_frame the call then hands to the
// renderer). Core state (pause, seeking, time-pos) is NOT consulted; it is only logged.
static void decide(MKVPlayer *p, Present *r) {
    r->resolved = false; r->ordinal = -1;
    const mpv_render_drawn_frame_info *t = &r->tag;
    if (!(t->flags & MPV_RENDER_DRAWN_FRAME_PICTURE)) { snprintf(r->why, sizeof r->why, "no picture: the render call drew only the background"); return; }
    if (!(t->flags & MPV_RENDER_DRAWN_FRAME_PTS)) { snprintf(r->why, sizeof r->why, "drawn picture has no timestamp (frame_id %llu)", (unsigned long long)t->frame_id); return; }
    if (!p->index_ready) {
        // Index suspended: the key is the integer PTS on the stream's tick grid; the ordinal is pending.
        double ticks = t->pts * (double)p->tb_den / (double)p->tb_num;
        double tol = fmax(0.25, 20e-6 * (double)p->tb_den / (double)p->tb_num);
        int64_t pi = (int64_t)llround(ticks);
        if (fabs(ticks - (double)pi) > tol) { snprintf(r->why, sizeof r->why, "drawn pts %.6f is not on the stream's tick grid", t->pts); return; }
        r->resolved = true; r->ordinal = MKVP_ORDINAL_PENDING; r->pts_int = pi;
        snprintf(r->why, sizeof r->why, "drawn-frame tag (index suspended: ordinal pending)");
        return;
    }
    int tie = 0;
    // Tag pts is on the player timeline; with rebase-start-time=no that is the container timeline.
    int64_t ord = ordinal_for_time(p, t->pts, &tie);
    if (ord < 0) { snprintf(r->why, sizeof r->why, "drawn pts %.6f is not a packet PTS of the verified stream", t->pts); return; }
    if (tie) { snprintf(r->why, sizeof r->why, "equal-PTS tie: pictures with pts %lld cannot be told apart", (long long)p->pts_sorted[ord]); return; }
    r->resolved = true; r->ordinal = ord; r->pts_int = p->pts_sorted[ord];
    snprintf(r->why, sizeof r->why, "drawn-frame tag");
}

void mkvp_tag_flags_str(uint64_t f, char *out, size_t n) {
    snprintf(out, n, "%s%s%s%s%s%s", f & MPV_RENDER_DRAWN_FRAME_FILLED ? "FILLED" : "NOT-FILLED",
             f & MPV_RENDER_DRAWN_FRAME_PICTURE ? "|PICTURE" : "", f & MPV_RENDER_DRAWN_FRAME_PTS ? "|PTS" : "",
             f & MPV_RENDER_DRAWN_FRAME_REDRAW ? "|REDRAW" : "", f & MPV_RENDER_DRAWN_FRAME_SAME_PICTURE ? "|SAME" : "",
             f & MPV_RENDER_DRAWN_FRAME_SKIPPED ? "|SKIPPED" : "");
}

// ---- rendering ---------------------------------------------------------------------------------------
static int do_render(MKVPlayer *p, uint64_t update_flags) {
    CGLSetCurrentContext(p->cgl);
    Present r = {0};
    r.consumed_new = (update_flags & MPV_RENDER_UPDATE_FRAME) != 0;
    mpv_render_frame_info info = {0};
    mpv_render_param ip = {MPV_RENDER_PARAM_NEXT_FRAME_INFO, &info};
    mpv_render_context_get_info(p->rc, ip);
    r.info_flags = info.flags; r.info_target = info.target_time;
    r.restarts_at = p->ev_restart; r.seeks_issued_at = p->seeks_issued;
    snap_take(p, &r.before);

    mpv_opengl_fbo fbo = {.fbo = (int)p->fbo, .w = p->width, .h = p->height, .internal_format = 0};
    int flip = 0;   // with an FBO target mpv's non-flipped output reads back top-down through glReadPixels here
    int block = 1;
    mpv_render_drawn_frame_info tag;
    memset(&tag, 0, sizeof tag);   // an unpatched libmpv ignores the parameter: FILLED then stays 0
    mpv_render_param params[] = {
        {MPV_RENDER_PARAM_OPENGL_FBO, &fbo},
        {MPV_RENDER_PARAM_FLIP_Y, &flip},
        {MPV_RENDER_PARAM_BLOCK_FOR_TARGET_TIME, &block},
        {MPV_RENDER_PARAM_DRAWN_FRAME_INFO, &tag},
        {MPV_RENDER_PARAM_INVALID, NULL}};
    int rc = mpv_render_context_render(p->rc, params);
    // The surface is this call's output: read it back before anything else can render.
    glBindFramebuffer(GL_FRAMEBUFFER, p->fbo);
    glPixelStorei(GL_PACK_ALIGNMENT, 1);
    glReadPixels(0, 0, p->width, p->height, GL_RGBA, GL_UNSIGNED_BYTE, p->tmp);
    size_t row = (size_t)p->width * 4;
    memcpy(p->rgba, p->tmp, row * (size_t)p->height);
    mpv_render_context_report_swap(p->rc);

    r.update_after = mpv_render_context_update(p->rc);
    snap_take(p, &r.after);
    r.seq = ++p->present_seq;
    r.render_rc = rc;
    r.tag = tag;
    if (rc < 0) {
        snprintf(r.why, sizeof r.why, "render call failed: %s", mpv_error_string(rc));
    } else if (!(tag.flags & MPV_RENDER_DRAWN_FRAME_FILLED)) {
        snprintf(p->fatal, sizeof p->fatal,
                 "loaded libmpv did not fill MPV_RENDER_PARAM_DRAWN_FRAME_INFO (FILLED unset): not the task 2.3 patched library");
        snprintf(r.why, sizeof r.why, "FATAL: %s", p->fatal);
    } else {
        decide(p, &r);
    }
    p->last = r; p->have_last = true;
    char b[200], a[200], fl[80];
    snap_str(&r.before, b, sizeof b); snap_str(&r.after, a, sizeof a);
    mkvp_tag_flags_str(tag.flags, fl, sizeof fl);
    logf_(p, "present #%llu tag(frame_id=%llu flags=%s pts=%.6f) same_picture=%d new=%d info(flags=%llx target=%lld) update_after=%llx | before: %s | after: %s | %s ord=%lld",
          (unsigned long long)r.seq, (unsigned long long)tag.frame_id, fl, tag.pts,
          (tag.flags & MPV_RENDER_DRAWN_FRAME_SAME_PICTURE) ? 1 : 0, r.consumed_new, (unsigned long long)r.info_flags,
          (long long)r.info_target, (unsigned long long)r.update_after, b, a, r.resolved ? "RESOLVED" : r.why,
          (long long)r.ordinal);
    return 1;
}

int mkvp_pump(MKVPlayer *p) {
    drain_events(p);
    CGLSetCurrentContext(p->cgl);
    uint64_t f = mpv_render_context_update(p->rc);
    bool need = (f & MPV_RENDER_UPDATE_FRAME) || p->redraw_requested || p->redraw_always;
    if (p->hold || !need) return 0;
    p->redraw_requested = false;
    return do_render(p, f);
}

int mkvp_request_redraw(MKVPlayer *p) { p->redraw_requested = true; return 0; }
const char *mkvp_fatal(const MKVPlayer *p) { return p->fatal[0] ? p->fatal : NULL; }
void mkvp_set_redraw_always(MKVPlayer *p, bool on) { p->redraw_always = on; logf_(p, "render-every-pump %s", on ? "on" : "off"); }

static int64_t now_ms(void) {
    struct timespec ts; clock_gettime(CLOCK_MONOTONIC, &ts);
    return (int64_t)ts.tv_sec * 1000 + ts.tv_nsec / 1000000;
}

int mkvp_pump_until_quiet(MKVPlayer *p, int settle_ms, int timeout_ms) {
    int total = 0;
    int64_t start = now_ms(), last_activity = start;
    while (now_ms() - start < timeout_ms) {
        int64_t restarts = p->ev_restart, seeks = p->ev_seek;
        int n = mkvp_pump(p);
        total += n;
        if (n || restarts != p->ev_restart || seeks != p->ev_seek) last_activity = now_ms();
        if (now_ms() - last_activity >= settle_ms) break;
        struct timespec ts = {0, 2 * 1000 * 1000};
        nanosleep(&ts, NULL);
    }
    return total;
}

const uint8_t *mkvp_surface(const MKVPlayer *p, int *w, int *h) {
    if (w) *w = p->width;
    if (h) *h = p->height;
    return p->rgba;
}
uint64_t mkvp_present_seq(const MKVPlayer *p) { return p->present_seq; }

static void fill_key(const MKVPlayer *p, int64_t ordinal, int64_t pts, MKVKey *k) {
    k->generation = p->generation;
    k->stream_index = p->stream_index;
    k->ordinal = ordinal;
    k->pts = pts;
    k->tb_num = p->tb_num; k->tb_den = p->tb_den;
    double sec = (double)k->pts * p->tb_num / p->tb_den - p->clip_origin_s;
    k->clip_us = (int64_t)llround(sec * 1e6);
}

void mkvp_identify(MKVPlayer *p, MKVIdentity *out) {
    memset(out, 0, sizeof *out);
    if (!p->have_last) { snprintf(out->reason, sizeof out->reason, "nothing presented yet"); return; }
    const Present *r = &p->last;
    out->present_seq = r->seq;
    char b[200], a[200];
    snap_str(&r->before, b, sizeof b); snap_str(&r->after, a, sizeof a);
    char fl[80];
    mkvp_tag_flags_str(r->tag.flags, fl, sizeof fl);
    snprintf(out->detail, sizeof out->detail, "tag(frame_id=%llu %s pts=%.6f) new=%d info=%llx upd_after=%llx restarts=%lld issued=%lld [%s | %s]",
             (unsigned long long)r->tag.frame_id, fl, r->tag.pts, r->consumed_new,
             (unsigned long long)r->info_flags, (unsigned long long)r->update_after, (long long)r->restarts_at,
             (long long)r->seeks_issued_at, b, a);
    out->tag_flags = r->tag.flags;
    out->frame_id = r->tag.frame_id;
    out->tag_pts = r->tag.pts;
    out->core_pause = r->after.pause;
    out->vo_drops = r->after.drops;
    out->presented_new_frame = (r->tag.flags & MPV_RENDER_DRAWN_FRAME_PICTURE) && !(r->tag.flags & MPV_RENDER_DRAWN_FRAME_SAME_PICTURE);
    if (!r->resolved) { snprintf(out->reason, sizeof out->reason, "%s", r->why); return; }
    int64_t ord = r->ordinal;
    if (ord == MKVP_ORDINAL_PENDING && p->index_ready) {
        // Drawn while the index was suspended; the index exists now: exact integer PTS lookup, ties refused.
        int64_t hit = -1, hits = 0;
        for (int i = 0; i < p->npics; i++) if (p->pts_sorted[i] == r->pts_int) { if (hit < 0) hit = i; hits++; }
        if (hits == 0) { snprintf(out->reason, sizeof out->reason, "pts %lld drawn before the index is not a packet PTS of the verified stream", (long long)r->pts_int); return; }
        if (hits > 1) { snprintf(out->reason, sizeof out->reason, "equal-PTS tie: pictures with pts %lld cannot be told apart", (long long)r->pts_int); return; }
        ord = hit;
    }
    out->resolved = true;
    fill_key(p, ord, r->pts_int, &out->key);
    snprintf(out->reason, sizeof out->reason, "%s", r->why);
}

void mkvp_naive_core_key(MKVPlayer *p, MKVIdentity *out) {
    memset(out, 0, sizeof *out);
    Snap s; snap_take(p, &s);
    int tie = 0;
    int64_t ord = isnan(s.time_pos) ? -1 : ordinal_for_time(p, s.time_pos + p->clip_origin_s, &tie);
    out->present_seq = p->present_seq;
    snap_str(&s, out->detail, sizeof out->detail);
    if (ord < 0) { snprintf(out->reason, sizeof out->reason, "no key from core time-pos"); return; }
    out->resolved = true;
    fill_key(p, ord, p->pts_sorted[ord], &out->key);
    snprintf(out->reason, sizeof out->reason, "core time-pos only");
}
