// Task 3.1 headless driver: scripted actions against the harness core with an offscreen libmpv surface (no window)
// and a PRIVATE named pasteboard (never the general pasteboard). Never reads markers or the manifest; the judge
// (judge.py) compares everything against the independent marker verifier afterwards.
//
// Usage: hx-cli OUT_DIR SCRIPT
// Environment: HX_PBREAD (path of pbread, run as a separate process after every Copy), HX_PBNAME (pasteboard name).
//
// Script commands (one per line, '#' comments). Player transport is the same as player-check:
//   open PATH [defer]        new generation (player + two readers); defer = full packet index suspended
//   replace PATH [defer]     replace the clip: the current session's player closes now; if it has a pending
//                            request, the session is kept (readers alive) until request-finish
//   settle | pump MS | sleep MS | seek MS | step +1|-1 | play | pause | speed X | hold | release | redraw
//   index                    build the suspended packet index now
//   shot ID                  record the surface and its key (no copy)
//   copy ID [want=ORD] [expect=OK|ERR_...] [keep-held]     Copy + Save; ID.screen.png = latched surface,
//                            ID.png = saved file, ID.pasteboard.png = pbread's independent readback
//   request-begin ID [gate=closed|open]   latch + asynchronous read
//   request-open-gate | request-cancel
//   request-finish ID [expect=...]        publish only if the request's generation is still current
//   stale-key-to-new ID      submit the old session's latched key to the new session's reader (must be refused)
//   bg-read PREFIX ORD,ORD,...  background reads on the second reader while the surface is pumped
//   measure-open ID PATH [defer]   player only: open -> first picture presented (ms)
//   measure-seek ID MS       seek -> first new picture presented (ms), on the current session
//   tie-selftest             hx_ordinal_for_pts on synthetic tied entries
//   trace-start | trace-stop FILE | fifo-watch PATH... | fifo-stop FILE | images FILE
//   close
#import <Foundation/Foundation.h>

#include "hx_core.h"

#include <mpv/client.h>
#include <mpv/render.h>
#include <spawn.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/resource.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

extern char **environ;

static FILE *g_log, *g_tsv, *g_meas, *g_bg;
static HxSession *g_s;           // session on screen
static HxSession *g_origin;      // previous session kept alive for a pending request
static HxSession *g_retired[8]; static int g_nretired;
static HxResult g_last_latched;  // last request's latched result (for stale-key-to-new)
static int64_t g_gen;
static char g_out[2048];
static char g_req[256] = "-";
static int g_errors;
static HxPasteboard *g_pb;
static const char *g_pbname, *g_pbread;

static void log_line(void *ctx, const char *line) {
    (void)ctx;
    fprintf(g_log, "%10.3f %s\n", hx_now_ms() / 1000.0, line);
    fflush(g_log);
}
static void logf_(const char *fmt, ...) __attribute__((format(printf, 1, 2)));
static void logf_(const char *fmt, ...) {
    char b[2048]; va_list ap; va_start(ap, fmt); vsnprintf(b, sizeof b, fmt, ap); va_end(ap);
    log_line(NULL, b);
}

static int pump_once(void) {
    if (!g_s || !hx_player(g_s)) return 0;
    int n = mkvp_pump(hx_player(g_s));
    if (mkvp_fatal(hx_player(g_s))) { logf_("FATAL %s", mkvp_fatal(hx_player(g_s))); fprintf(stderr, "FATAL\n"); exit(3); }
    return n;
}
static void pump_ms(int ms) {
    double t0 = hx_now_ms();
    while (hx_now_ms() - t0 < ms) { pump_once(); usleep(2000); }
}
static void settle(void) {
    MKVPlayer *p = hx_player(g_s);
    double t0 = hx_now_ms(), last = t0;
    while (hx_now_ms() - t0 < 4000 && hx_now_ms() - last < 250) {
        int64_t r0 = mkvp_events_seen(p, MPV_EVENT_PLAYBACK_RESTART), s0 = mkvp_events_seen(p, MPV_EVENT_SEEK);
        int n = pump_once();
        if (n || r0 != mkvp_events_seen(p, MPV_EVENT_PLAYBACK_RESTART) || s0 != mkvp_events_seen(p, MPV_EVENT_SEEK)) last = hx_now_ms();
        usleep(2000);
    }
}

// Runs pbread as a separate process: the pasteboard is read back by a process that did not write it.
static void pb_readback(const char *id, char *line, size_t n) {
    char out[2300]; snprintf(out, sizeof out, "%s/%s.pasteboard.png", g_out, id);
    snprintf(line, n, "-");
    if (!g_pbread) return;
    int fds[2]; if (pipe(fds) != 0) return;
    posix_spawn_file_actions_t fa; posix_spawn_file_actions_init(&fa);
    posix_spawn_file_actions_adddup2(&fa, fds[1], 1);
    posix_spawn_file_actions_addclose(&fa, fds[0]);
    const char *argv[] = {g_pbread, "--name", g_pbname, out, NULL};
    pid_t pid;
    if (posix_spawn(&pid, g_pbread, &fa, NULL, (char *const *)argv, environ) != 0) { close(fds[0]); close(fds[1]); return; }
    close(fds[1]);
    ssize_t r = read(fds[0], line, n - 1);
    line[r > 0 ? r : 0] = 0;
    char *nl = strchr(line, '\n'); if (nl) *nl = 0;
    for (char *q = line; *q; q++) if (*q == '\t') *q = ' ';   // keep actions.tsv columns aligned
    close(fds[0]);
    int st; waitpid(pid, &st, 0);
    posix_spawn_file_actions_destroy(&fa);
}

static const char *core_state(const MKVIdentity *id) { return id->core_pause == 1 ? "paused" : id->core_pause == 0 ? "playing" : "unknown"; }

static void row(const char *kind, const char *id, const char *want, const char *expect, const HxResult *r, const char *screen,
                const char *pbline) {
    const MKVKey *k = &r->ident.key;
    char fl[80]; mkvp_tag_flags_str(r->ident.tag_flags, fl, sizeof fl);
    fprintf(g_tsv,
            "%s\t%s\t%s\t%s\t%s\t%s\t%d\t%llu\t%llu\t%d\t%lld\t%d\t%lld\t%lld\t%d/%d\t%s\t%lld\t%lld\t%d\t%d\t%zu\t%ld\t%ld\t%s\t%s\t%s\t%.2f\t%.2f\t%s\t%llu\t%s\t%s\t%s\n",
            id, kind, want, expect, hx_status_name(r->status), r->error[0] ? r->error : "-", r->barrier_was_held,
            (unsigned long long)r->present_seq, (unsigned long long)r->present_seq_after, r->ident.resolved,
            (long long)k->generation, k->stream_index, (long long)k->ordinal, (long long)k->pts, k->tb_num, k->tb_den,
            r->ordinal_source[0] ? r->ordinal_source : "-", (long long)r->rkey.ordinal, (long long)r->rkey.pts, r->width,
            r->height, r->peak_cache_bytes, r->pb_count_before, r->pb_count_after, r->disk_path[0] ? r->disk_path : "-",
            screen ? screen : "-", pbline ? pbline : "-", r->ms_total, r->ms_read, fl, (unsigned long long)r->ident.frame_id,
            core_state(&r->ident), g_req, r->ident.resolved ? "-" : r->ident.reason);
    fflush(g_tsv);
}

static void parse_opts(char *rest, const char **want, const char **expect, bool *keep, const char **gate) {
    for (char *t = strtok(rest, " "); t; t = strtok(NULL, " ")) {
        if (!strncmp(t, "want=", 5)) *want = t + 5;
        else if (!strncmp(t, "expect=", 7)) *expect = t + 7;
        else if (!strcmp(t, "keep-held")) *keep = true;
        else if (!strncmp(t, "gate=", 5) && gate) *gate = t + 5;
    }
}

static void open_session(const char *path, bool defer, bool replace) {
    char err[400] = "";
    HxSession *old = g_s;
    if (old) {
        if (hx_request_pending(old)) {
            hx_retire_player(old);
            if (g_origin && g_nretired < 8) g_retired[g_nretired++] = g_origin;
            g_origin = old;
            logf_("replace: generation %lld retired with a request pending (readers kept until request-finish)", (long long)hx_generation(old));
        } else hx_close(old);
    }
    g_s = hx_open(path, ++g_gen, defer ? MKVP_OPEN_DEFER_INDEX : 0, log_line, NULL, err, sizeof err);
    if (!g_s) { logf_("OPEN FAILED: %s", err); fprintf(stderr, "open failed: %s\n", err); g_errors++; return; }
    fprintf(g_tsv, "#open\tgen=%lld\t%s\t%s\tstream=%d\tindex=%s\n", (long long)g_gen, replace ? "replace" : "open", path,
            mkvp_stream_index(hx_player(g_s)), defer ? "suspended" : "built");
    snprintf(g_req, sizeof g_req, "%s", replace ? "replace" : "open");
}

int main(int argc, char **argv) {
    @autoreleasepool {
    if (argc != 3) { fprintf(stderr, "usage: hx-cli OUT_DIR SCRIPT\n"); return 2; }
    snprintf(g_out, sizeof g_out, "%s", argv[1]);
    char p[2300];
    snprintf(p, sizeof p, "%s/harness.log", g_out); g_log = fopen(p, "a");
    snprintf(p, sizeof p, "%s/actions.tsv", g_out); g_tsv = fopen(p, "a");
    snprintf(p, sizeof p, "%s/measurements.tsv", g_out); g_meas = fopen(p, "a");
    snprintf(p, sizeof p, "%s/background.tsv", g_out); g_bg = fopen(p, "a");
    FILE *sf = fopen(argv[2], "r");
    if (!g_log || !g_tsv || !g_meas || !sf || !g_bg) { fprintf(stderr, "cannot open output or script\n"); return 2; }
    fprintf(g_tsv, "action\tkind\twant\texpect\tstatus\terror\tbarrier_was_held\tpresent_seq\tpresent_seq_after\tresolved\tkey_gen\tkey_stream\tkey_ordinal\tkey_pts\ttb\tordinal_source\tread_ordinal\tread_pts\twidth\theight\tpeak_cache\tpb_before\tpb_after\tdisk\tscreen\tpasteboard\tms_total\tms_read\ttag\tframe_id\tcore\trequest\treason\n");
    static char pbn[200];
    snprintf(pbn, sizeof pbn, "%s", getenv("HX_PBNAME") ? getenv("HX_PBNAME") : "");
    if (!pbn[0]) snprintf(pbn, sizeof pbn, "com.lucesumbrarum.mkvspike.harness.%d", getpid());
    g_pbname = pbn;
    g_pbread = getenv("HX_PBREAD");
    g_pb = hx_pasteboard_named(g_pbname);   // private named pasteboard: the general clipboard is never touched
    logf_("pasteboard: private named pasteboard %s (change count %ld)", g_pbname, hx_pasteboard_change_count(g_pb));

    char line[8192];
    int lineno = 0;
    while (fgets(line, sizeof line, sf)) {
        lineno++;
        size_t l = strlen(line);
        while (l && (line[l - 1] == '\n' || line[l - 1] == '\r')) line[--l] = 0;
        if (!l || line[0] == '#') continue;
        char *arg = strchr(line, ' ');
        if (arg) { *arg++ = 0; while (*arg == ' ') arg++; } else arg = line + l;
        logf_("--- %s %s", line, arg);
        MKVPlayer *pl = g_s ? hx_player(g_s) : NULL;
        if (!strcmp(line, "open") || !strcmp(line, "replace")) {
            char path[4096]; snprintf(path, sizeof path, "%s", arg);
            bool defer = false;
            size_t pl2 = strlen(path);
            if (pl2 > 6 && !strcmp(path + pl2 - 6, " defer")) { path[pl2 - 6] = 0; defer = true; }
            open_session(path, defer, !strcmp(line, "replace"));
            if (!g_s) break;
        } else if (!strcmp(line, "measure-open")) {
            char id[96], path[4096]; bool defer = false;
            char *sp = strchr(arg, ' '); if (!sp) { g_errors++; break; }
            snprintf(id, sizeof id, "%.*s", (int)(sp - arg), arg);
            snprintf(path, sizeof path, "%s", sp + 1);
            size_t pl2 = strlen(path);
            if (pl2 > 6 && !strcmp(path + pl2 - 6, " defer")) { path[pl2 - 6] = 0; defer = true; }
            char err[300] = "";
            double t0 = hx_now_ms();
            MKVPlayer *m = mkvp_open_ex(path, 900 + lineno, defer ? MKVP_OPEN_DEFER_INDEX : 0, log_line, NULL, err, sizeof err);
            double t_open = hx_now_ms() - t0, t_first = -1;
            MKVIdentity mi = {0};
            while (m && hx_now_ms() - t0 < 5000) {
                if (mkvp_pump(m)) {
                    mkvp_identify(m, &mi);
                    if (mi.tag_flags & MPV_RENDER_DRAWN_FRAME_PICTURE) { t_first = hx_now_ms() - t0; break; }
                }
                usleep(500);
            }
            fprintf(g_meas, "first-picture\t%s\tmkv-libmpv\t%s\tindex=%s\topen_call_ms=%.2f\tfirst_picture_ms=%.2f\tkey_ordinal=%lld\tkey_pts=%lld\n",
                    id, path, defer ? "suspended" : "built", t_open, t_first, mi.resolved ? (long long)mi.key.ordinal : -9,
                    mi.resolved ? (long long)mi.key.pts : -9);
            fflush(g_meas);
            if (m) mkvp_close(m); else g_errors++;
        } else if (!strcmp(line, "tie-selftest")) {
            RdEntry e[5] = {{.pts = 0}, {.pts = 40}, {.pts = 40}, {.pts = 80}, {.pts = 120}};
            int64_t a = hx_ordinal_for_pts(e, 5, 40), b = hx_ordinal_for_pts(e, 5, 80), c = hx_ordinal_for_pts(e, 5, 41);
            bool ok = a == -2 && b == 3 && c == -1;
            fprintf(g_meas, "selftest\ttie\tpts40=%lld(tie expected -2)\tpts80=%lld(expected 3)\tpts41=%lld(absent expected -1)\t%s\n",
                    (long long)a, (long long)b, (long long)c, ok ? "PASS" : "FAIL");
            if (!ok) g_errors++;
        } else if (!strcmp(line, "trace-start")) {
            hx_trace_start(atoi(arg) > 0 ? atoi(arg) : 1000);
        } else if (!strcmp(line, "trace-stop")) {
            hx_trace_stop(arg);
        } else if (!strcmp(line, "fifo-watch")) {
            const char *ps[16]; int n = 0;
            char *save = NULL;
            for (char *t = strtok_r(arg, "|", &save); t && n < 16; t = strtok_r(NULL, "|", &save)) ps[n++] = t;
            hx_fifo_watch_start(ps, n);
        } else if (!strcmp(line, "fifo-stop")) {
            int hits = hx_fifo_watch_stop(arg);
            logf_("fifo detector hits: %d", hits);
        } else if (!strcmp(line, "images")) {
            hx_dump_loaded_images(arg);
        } else if (!g_s || !pl) {
            if (!strcmp(line, "close")) continue;
            fprintf(stderr, "line %d: %s needs an open clip\n", lineno, line); g_errors++; break;
        } else if (!strcmp(line, "settle")) settle();
        else if (!strcmp(line, "pump")) pump_ms(atoi(arg));
        else if (!strcmp(line, "sleep")) usleep((useconds_t)atoi(arg) * 1000);
        else if (!strcmp(line, "seek")) { snprintf(g_req, sizeof g_req, "seek %s", arg); mkvp_seek_clip_ms(pl, atof(arg)); }
        else if (!strcmp(line, "step")) { snprintf(g_req, sizeof g_req, "step %s", arg); mkvp_step(pl, atoi(arg)); }
        else if (!strcmp(line, "play")) { snprintf(g_req, sizeof g_req, "play"); mkvp_set_pause(pl, false); }
        else if (!strcmp(line, "pause")) { snprintf(g_req, sizeof g_req, "pause"); mkvp_set_pause(pl, true); }
        else if (!strcmp(line, "speed")) mkvp_set_speed(pl, atof(arg));
        else if (!strcmp(line, "hold")) mkvp_set_hold(pl, true);
        else if (!strcmp(line, "release")) mkvp_set_hold(pl, false);
        else if (!strcmp(line, "redraw")) { mkvp_request_redraw(pl); pump_once(); }
        else if (!strcmp(line, "index")) { if (mkvp_build_index(pl) != 0) g_errors++; }
        else if (!strcmp(line, "shot")) {
            HxResult r = {0};
            snprintf(r.action, sizeof r.action, "%s", arg);
            r.present_seq = r.present_seq_after = mkvp_present_seq(pl);
            mkvp_identify(pl, &r.ident);
            int w, h; const uint8_t *px = mkvp_surface(pl, &w, &h);
            char sp[2300]; snprintf(sp, sizeof sp, "%s/%s.screen.png", g_out, arg);
            uint8_t *png; size_t len;
            if (hx_png_encode(px, w, h, &png, &len) == 0) { hx_write_file_atomic(sp, png, len); free(png); }
            r.status = HX_OK;
            row("shot", arg, "-", "-", &r, sp, "-");
        } else if (!strcmp(line, "copy")) {
            char id[96]; char *rest = strchr(arg, ' ');
            snprintf(id, sizeof id, "%.*s", rest ? (int)(rest - arg) : (int)strlen(arg), arg);
            const char *want = "-", *expect = "OK"; bool keep = false;
            char rbuf[512] = ""; if (rest) snprintf(rbuf, sizeof rbuf, "%s", rest + 1);
            parse_opts(rbuf, &want, &expect, &keep, NULL);
            char sp[2300]; snprintf(sp, sizeof sp, "%s/%s.screen.png", g_out, id);
            HxResult r;
            hx_copy_save(g_s, id, g_out, g_pb, sp, keep, &r);
            char pbl[1024]; pb_readback(id, pbl, sizeof pbl);
            row("copy", id, want, expect, &r, sp, pbl);
        } else if (!strcmp(line, "request-begin")) {
            char id[96]; char *rest = strchr(arg, ' ');
            snprintf(id, sizeof id, "%.*s", rest ? (int)(rest - arg) : (int)strlen(arg), arg);
            const char *want = "-", *expect = "OK", *gate = "open"; bool keep = false;
            char rbuf[512] = ""; if (rest) snprintf(rbuf, sizeof rbuf, "%s", rest + 1);
            parse_opts(rbuf, &want, &expect, &keep, &gate);
            HxResult r;
            int w, h; const uint8_t *px = mkvp_surface(pl, &w, &h);
            char sp[2300]; snprintf(sp, sizeof sp, "%s/%s.screen.png", g_out, id);
            uint8_t *png; size_t len;
            if (hx_png_encode(px, w, h, &png, &len) == 0) { hx_write_file_atomic(sp, png, len); free(png); }
            hx_request_begin(g_s, id, !strcmp(gate, "closed"), &r);
            g_last_latched = r;
            row("request-begin", id, want, expect, &r, sp, "-");
        } else if (!strcmp(line, "request-open-gate")) {
            hx_request_open_gate(g_origin ? g_origin : g_s);
        } else if (!strcmp(line, "request-cancel")) {
            hx_request_cancel(g_origin ? g_origin : g_s);
        } else if (!strcmp(line, "request-finish")) {
            char id[96]; char *rest = strchr(arg, ' ');
            snprintf(id, sizeof id, "%.*s", rest ? (int)(rest - arg) : (int)strlen(arg), arg);
            const char *want = "-", *expect = "OK"; bool keep = false;
            char rbuf[512] = ""; if (rest) snprintf(rbuf, sizeof rbuf, "%s", rest + 1);
            parse_opts(rbuf, &want, &expect, &keep, NULL);
            HxSession *origin = g_origin ? g_origin : g_s;
            HxResult r;
            hx_request_finish(origin, g_s, g_out, g_pb, &r);
            char pbl[1024]; pb_readback(id, pbl, sizeof pbl);
            snprintf(r.action, sizeof r.action, "%s", id);
            row("request-finish", id, want, expect, &r, "-", pbl);
        } else if (!strcmp(line, "stale-key-to-new")) {
            HxSession *origin = g_origin ? g_origin : NULL;
            RdStatus st = origin ? hx_submit_key_to(origin, g_s, &g_last_latched) : RD_ERR_BAD_ARG;
            HxResult r = g_last_latched;
            snprintf(r.action, sizeof r.action, "%s", arg);
            r.status = st == RD_OK ? HX_OK : HX_ERR_READ;
            snprintf(r.error, sizeof r.error, "new-generation reader answered %s to the old generation's key", rd_status_name(st));
            r.disk_path[0] = 0; r.published = false;
            row("stale-key", arg, "-", "ERR_READ", &r, "-", "-");
            if (origin) { hx_close(origin); g_origin = NULL; }
        } else if (!strcmp(line, "bg-read")) {
            char prefix[96]; char *rest = strchr(arg, ' ');
            if (!rest) { g_errors++; break; }
            snprintf(prefix, sizeof prefix, "%.*s", (int)(rest - arg), arg);
            int64_t ords[64]; int n = 0;
            for (char *t = strtok(rest + 1, ","); t && n < 64; t = strtok(NULL, ",")) ords[n++] = atoll(t);
            MKVIdentity before, after;
            mkvp_identify(pl, &before);
            uint64_t seq0 = mkvp_present_seq(pl);
            double t0 = hx_now_ms();
            hx_background_start(g_s, ords, n, g_out, prefix);
            int pumps = 0, renders = 0;
            while (!hx_background_done(g_s)) { renders += pump_once(); pumps++; usleep(1000); }
            char summary[8192];
            int fails = hx_background_join(g_s, summary, sizeof summary);
            settle();
            mkvp_identify(pl, &after);
            uint64_t seq1 = mkvp_present_seq(pl);
            fprintf(g_bg, "%s", summary);
            fprintf(g_bg, "bg-summary\t%s\treads=%d\tfailed=%d\tms=%.1f\tpumps_during=%d\trenders_during=%d\tsurface_seq=%llu->%llu\tkey_ordinal=%lld->%lld\tkey_pts=%lld->%lld\n",
                    prefix, n, fails, hx_now_ms() - t0, pumps, renders, (unsigned long long)seq0, (unsigned long long)seq1,
                    (long long)before.key.ordinal, (long long)after.key.ordinal, (long long)before.key.pts, (long long)after.key.pts);
            fflush(g_bg);
        } else if (!strcmp(line, "measure-seek")) {
            char id[96]; char *rest = strchr(arg, ' ');
            if (!rest) { g_errors++; break; }
            snprintf(id, sizeof id, "%.*s", (int)(rest - arg), arg);
            double ms = atof(rest + 1);
            MKVIdentity a0; mkvp_identify(pl, &a0);
            uint64_t fid0 = a0.frame_id;
            double t0 = hx_now_ms(), t1 = -1;
            mkvp_seek_clip_ms(pl, ms);
            MKVIdentity a1 = {0};
            while (hx_now_ms() - t0 < 4000) {
                if (pump_once()) {
                    mkvp_identify(pl, &a1);
                    if ((a1.tag_flags & MPV_RENDER_DRAWN_FRAME_PICTURE) && a1.frame_id != fid0 && !(a1.tag_flags & MPV_RENDER_DRAWN_FRAME_SAME_PICTURE)) { t1 = hx_now_ms() - t0; break; }
                }
                usleep(250);
            }
            settle();
            fprintf(g_meas, "seek\t%s\tmkv-libmpv\ttarget_ms=%.0f\tseek_to_new_picture_ms=%.2f\tkey_ordinal=%lld\tkey_pts=%lld\n", id, ms, t1,
                    a1.resolved ? (long long)a1.key.ordinal : -9, a1.resolved ? (long long)a1.key.pts : -9);
            fflush(g_meas);
        } else if (!strcmp(line, "close")) {
            hx_close(g_s); g_s = NULL;
        } else { fprintf(stderr, "line %d: unknown command %s\n", lineno, line); g_errors++; break; }
    }
    if (hx_fifo_watch_active()) { char f[2300]; snprintf(f, sizeof f, "%s/fifo.tsv", g_out); hx_fifo_watch_stop(f); }
    if (hx_trace_active()) { char f[2300]; snprintf(f, sizeof f, "%s/trace.tsv", g_out); hx_trace_stop(f); }
    if (g_origin) hx_close(g_origin);
    for (int i = 0; i < g_nretired; i++) hx_close(g_retired[i]);
    if (g_s) hx_close(g_s);
    struct rusage ru; getrusage(RUSAGE_SELF, &ru);
    fprintf(g_meas, "process\tmax_rss_bytes=%ld\n", (long)ru.ru_maxrss);
    RdLive lv = rd_live();
    fprintf(g_meas, "reader-live-after-close\tformat=%d\tcodec=%d\tframes=%d\tpackets=%d\tsws=%d\tbuffers=%d\n", lv.format_ctx,
            lv.codec_ctx, lv.frames, lv.packets, lv.sws_ctx, lv.buffers);
    hx_pasteboard_release(g_pb);
    fclose(sf); fclose(g_tsv); fclose(g_meas); fclose(g_bg); fclose(g_log);
    return g_errors ? 1 : 0;
    }
}
