// spike_repro.c — task 3.2: re-runs the direct-MKV experiment's latency measurement (the ~265 ms first picture
// and ~214 ms seek of scripts/tests/mkv-spike/harness/hx_cli.m, "measure-open" and "measure-seek") with the
// experiment's own adapter, scripts/tests/mkv-spike/player/mkv_player.c, compiled UNCHANGED against today's
// arm64 media stack. The only additions are call wrappers, applied to mkv_player.c with -D at compile time:
//   mpv_initialize            -> also sets libmpv's `log-file` and any SPIKE_REPRO_OPTS (name=value;...)
//   mpv_get_property          -> timed (the adapter reads six properties before and after each render call)
//   mpv_render_context_render -> timed
// Every wrapper writes "ns<TAB>event<TAB>detail" to the trace file; ns is the mach clock in nanoseconds,
// the clock libmpv's own mp_time uses.
//
// Usage: spike_repro TRACE_FILE MPV_LOG_FILE_OR_- FIXTURE_A FIXTURE_B
// The driver loop copies hx_cli.m: measure-open polls mkvp_pump every 0.5 ms until a picture is drawn;
// measure-seek polls every 0.25 ms until a render draws a new frame_id that is not SAME_PICTURE.

#include <mach/mach_time.h>
#include <math.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#include <mpv/client.h>
#include <mpv/render.h>

#include "mkv_player.h"

static FILE *g_trace;
static const char *g_mpvlog;

static uint64_t now_ns(void) {
    static mach_timebase_info_data_t tb;
    if (!tb.denom) mach_timebase_info(&tb);
    return mach_absolute_time() * tb.numer / tb.denom;
}

static void trace(const char *event, const char *fmt, ...) __attribute__((format(printf, 2, 3)));
static void trace(const char *event, const char *fmt, ...) {
    char b[1024];
    va_list ap;
    va_start(ap, fmt);
    vsnprintf(b, sizeof b, fmt, ap);
    va_end(ap);
    fprintf(g_trace, "%llu\t%s\t%s\n", (unsigned long long)now_ns(), event, b);
    fflush(g_trace);
}

// ---- wrappers (mkv_player.c is compiled with -Dmpv_x=probe_mpv_x) -----------------------------------------
int probe_mpv_initialize(mpv_handle *ctx) {
    if (g_mpvlog && strcmp(g_mpvlog, "-") != 0) mpv_set_option_string(ctx, "log-file", g_mpvlog);
    const char *extra = getenv("SPIKE_REPRO_OPTS");
    if (extra && *extra) {
        char *copy = strdup(extra), *save = NULL;
        for (char *pair = strtok_r(copy, ";", &save); pair; pair = strtok_r(NULL, ";", &save)) {
            char *eq = strchr(pair, '=');
            if (!eq) continue;
            *eq = 0;
            int rc = mpv_set_option_string(ctx, pair, eq + 1);
            trace("extra-option", "%s=%s -> %d", pair, eq + 1, rc);
        }
        free(copy);
    }
    uint64_t t0 = now_ns();
    int rc = mpv_initialize(ctx);
    trace("mpv_initialize", "rc=%d dur_us=%.0f", rc, (now_ns() - t0) / 1e3);
    return rc;
}

int probe_mpv_get_property(mpv_handle *ctx, const char *name, mpv_format format, void *data) {
    uint64_t t0 = now_ns();
    int rc = mpv_get_property(ctx, name, format, data);
    uint64_t d = now_ns() - t0;
    trace("get_property", "%s dur_us=%.0f", name, d / 1e3);
    return rc;
}

int probe_mpv_render_context_render(mpv_render_context *ctx, mpv_render_param *params) {
    uint64_t t0 = now_ns();
    trace("render.begin", "-");
    int rc = mpv_render_context_render(ctx, params);
    trace("render.end", "rc=%d dur_us=%.0f", rc, (now_ns() - t0) / 1e3);
    return rc;
}

// ---- driver (copies hx_cli.m measure-open / measure-seek) --------------------------------------------------
static void log_line(void *ctx, const char *line) {
    (void)ctx;
    size_t n = strlen(line);
    trace("adapter", "%.*s", (int)(n && line[n - 1] == '\n' ? n - 1 : n), line);
}

static double ms_since(uint64_t t0) { return (now_ns() - t0) / 1e6; }

static void settle(MKVPlayer *p) {
    uint64_t t0 = now_ns(), last = t0;
    while (ms_since(t0) < 4000 && (now_ns() - last) / 1e6 < 250) {
        int64_t r0 = mkvp_events_seen(p, MPV_EVENT_PLAYBACK_RESTART), s0 = mkvp_events_seen(p, MPV_EVENT_SEEK);
        int n = mkvp_pump(p);
        if (n || r0 != mkvp_events_seen(p, MPV_EVENT_PLAYBACK_RESTART) || s0 != mkvp_events_seen(p, MPV_EVENT_SEEK))
            last = now_ns();
        usleep(2000);
    }
}

static int measure_open(const char *id, const char *path, int generation) {
    char err[300] = "";
    trace("measure-open.begin", "%s", id);
    uint64_t t0 = now_ns();
    MKVPlayer *m = mkvp_open_ex(path, generation, 0, log_line, NULL, err, sizeof err);
    double t_open = ms_since(t0), t_first = -1;
    MKVIdentity mi = {0};
    while (m && ms_since(t0) < 5000) {
        if (mkvp_pump(m)) {
            mkvp_identify(m, &mi);
            if (mi.tag_flags & MPV_RENDER_DRAWN_FRAME_PICTURE) { t_first = ms_since(t0); break; }
        }
        usleep(500);
    }
    trace("measure-open.result", "%s open_call_ms=%.2f first_picture_ms=%.2f err=%s", id, t_open, t_first, err);
    printf("first-picture\t%s\topen_call_ms=%.2f\tfirst_picture_ms=%.2f\n", id, t_open, t_first);
    if (m) mkvp_close(m);
    return t_first < 0;
}

static int measure_seeks(const char *id, const char *path, const double *targets, int n) {
    char err[300] = "";
    MKVPlayer *p = mkvp_open_ex(path, 77, 0, log_line, NULL, err, sizeof err);
    if (!p) { printf("FAIL open %s: %s\n", id, err); return 1; }
    settle(p);
    int failures = 0;
    for (int i = 0; i < n; i++) {
        MKVIdentity a0 = {0};
        mkvp_identify(p, &a0);
        uint64_t fid0 = a0.frame_id;
        trace("measure-seek.begin", "%s target_ms=%.0f", id, targets[i]);
        uint64_t t0 = now_ns();
        double t1 = -1;
        mkvp_seek_clip_ms(p, targets[i]);
        MKVIdentity a1 = {0};
        while (ms_since(t0) < 4000) {
            if (mkvp_pump(p)) {
                mkvp_identify(p, &a1);
                if ((a1.tag_flags & MPV_RENDER_DRAWN_FRAME_PICTURE) && a1.frame_id != fid0 &&
                    !(a1.tag_flags & MPV_RENDER_DRAWN_FRAME_SAME_PICTURE)) { t1 = ms_since(t0); break; }
            }
            usleep(250);
        }
        char fl[80];
        mkvp_tag_flags_str(a1.tag_flags, fl, sizeof fl);
        trace("measure-seek.result", "%s target_ms=%.0f seek_to_new_picture_ms=%.2f flags=%s", id, targets[i], t1, fl);
        printf("seek\t%s\ttarget_ms=%.0f\tseek_to_new_picture_ms=%.2f\tflags=%s\tvo_drops=%lld\n", id, targets[i], t1, fl,
               a1.vo_drops);
        if (t1 < 0) failures++;
        settle(p);
    }
    mkvp_close(p);
    return failures;
}

int main(int argc, char **argv) {
    if (argc < 5) { fprintf(stderr, "usage: spike_repro TRACE MPVLOG|- FIXTURE_A FIXTURE_B\n"); return 2; }
    g_trace = fopen(argv[1], "w");
    if (!g_trace) { perror(argv[1]); return 2; }
    g_mpvlog = argv[2];
    int failures = 0;
    // As in the experiment's script: three opens of A, then seeks on A and on B.
    failures += measure_open("M-A-1", argv[3], 901);
    failures += measure_open("M-A-2", argv[3], 902);
    failures += measure_open("M-A-3", argv[3], 903);
    failures += measure_open("M-B-1", argv[4], 904);
    const double a[] = {400, 2400, 2900, 0, 2433, 400, 2900};
    const double b[] = {1000, 3000, 500};
    failures += measure_seeks("S-A", argv[3], a, 7);
    failures += measure_seeks("S-B", argv[4], b, 3);
    fclose(g_trace);
    printf(failures ? "FAIL %d\n" : "OK\n", failures);
    return failures ? 1 : 0;
}
