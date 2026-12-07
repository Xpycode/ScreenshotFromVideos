// Headless check driver for the libmpv player adapter (tasks 2.1, 2.4).
//
// Usage: player-check OUT_DIR SCRIPT_FILE
// Runs a line-oriented action script against MKVPlayer (offscreen render, no window) and records, per
// `shot`, the action ID, the seek request, the key the adapter reports, the naive core-clock key a careless
// adapter would report, and the surface pixels as a PNG. It never reads the marker or the manifest: the
// comparison against the independent verifier happens in check.sh.
//
// Script commands (one per line, '#' comments):
//   open PATH            open a clip (generation increments); fails the run if mpv refuses
//   settle               pump until nothing changes for 250 ms (max 4 s)
//   pump MS              pump for MS milliseconds
//   seek MS              seek request, clip milliseconds, absolute+exact (asynchronous)
//   step +1|-1           frame-step / frame-back-step
//   play | pause
//   speed X              playback speed
//   hold | release       presentation barrier
//   mode always|update   render on every pump (display-link host) or only when mpv reports a new frame
//   redraw               force one redraw render (surface should show the same picture)
//   sleep MS             wall-clock wait without pumping (lets mpv's threads run; the surface is untouched)
//   shot ID [expect=key|unresolved|no-picture] [control=naive-differs] [tag=redraw-new|same|new-id] [LABEL...]
//                        record identify() + the surface PNG; tag= is checked by check_tools.py against the
//                        drawn-frame flags/frame_id of this shot and the previous shot of the case
//   close
#include "mkv_player.h"

#include <mpv/client.h>

#include <ImageIO/ImageIO.h>
#include <CoreGraphics/CoreGraphics.h>
#include <CoreFoundation/CoreFoundation.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

static FILE *g_log, *g_tsv;
static MKVPlayer *g_p;
static int64_t g_generation;
static char g_out[2048];
static char g_last_request[256] = "-";
static int g_errors;

static void log_line(void *ctx, const char *line) {
    (void)ctx;
    struct timespec ts; clock_gettime(CLOCK_MONOTONIC, &ts);
    fprintf(g_log, "%9.3f %s\n", ts.tv_sec % 100000 + ts.tv_nsec / 1e9, line);
    fflush(g_log);
}

static void logf_(const char *fmt, ...) __attribute__((format(printf, 1, 2)));
static void logf_(const char *fmt, ...) {
    char b[1024]; va_list ap; va_start(ap, fmt); vsnprintf(b, sizeof b, fmt, ap); va_end(ap);
    log_line(NULL, b);
}

static int write_png(const char *path, const uint8_t *rgba, int w, int h) {
    CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CFDataRef data = CFDataCreate(NULL, rgba, (CFIndex)w * h * 4);
    CGDataProviderRef prov = CGDataProviderCreateWithCFData(data);
    CGImageRef img = CGImageCreate((size_t)w, (size_t)h, 8, 32, (size_t)w * 4, cs,
                                   kCGBitmapByteOrderDefault | kCGImageAlphaNoneSkipLast, prov, NULL, false,
                                   kCGRenderingIntentDefault);
    CFStringRef s = CFStringCreateWithCString(NULL, path, kCFStringEncodingUTF8);
    CFURLRef url = CFURLCreateWithFileSystemPath(NULL, s, kCFURLPOSIXPathStyle, false);
    CGImageDestinationRef dst = CGImageDestinationCreateWithURL(url, CFSTR("public.png"), 1, NULL);
    int ok = 0;
    if (dst && img) { CGImageDestinationAddImage(dst, img, NULL); ok = CGImageDestinationFinalize(dst); }
    if (dst) CFRelease(dst);
    CFRelease(url); CFRelease(s);
    if (img) CGImageRelease(img);
    CGDataProviderRelease(prov); CFRelease(data); CGColorSpaceRelease(cs);
    return ok ? 0 : -1;
}

static const char *core_state(const MKVIdentity *id) {
    return id->core_pause == 1 ? "paused" : id->core_pause == 0 ? "playing" : "unknown";
}

static void key_cols(const MKVIdentity *id, char *out, size_t n) {
    if (id->resolved)
        snprintf(out, n, "stream=%d\tordinal=%lld\tpts=%lld/%d/%d\tclip_us=%lld\tgen=%lld", id->key.stream_index,
                 (long long)id->key.ordinal, (long long)id->key.pts, id->key.tb_num, id->key.tb_den,
                 (long long)id->key.clip_us, (long long)id->key.generation);
    else
        snprintf(out, n, "UNRESOLVED\t-\t-\t-\t-");
}

static FILE *g_pres;
static uint64_t g_pres_recorded;

// Every presentation is recorded with the key the adapter would report for it, so the verifier can audit
// every picture that reached the surface, not only the ones a script asks about.
static uint64_t g_last_hash;
static char g_last_claim[200];

static uint64_t fnv(const uint8_t *p, size_t n) {
    uint64_t h = 1469598103934665603ULL;
    for (size_t i = 0; i < n; i++) { h ^= p[i]; h *= 1099511628211ULL; }
    return h;
}

// Display-link style hosts render hundreds of times a second; only a change of pixels or of the claim
// (key or unresolved reason) is recorded.
static void record_presentation(void) {
    uint64_t seq = mkvp_present_seq(g_p);
    if (seq == g_pres_recorded) return;
    g_pres_recorded = seq;
    MKVIdentity ident;
    mkvp_identify(g_p, &ident);
    int w, h;
    const uint8_t *px = mkvp_surface(g_p, &w, &h);
    char claim[200];
    snprintf(claim, sizeof claim, "%d/%lld/%llu/%s", ident.resolved, (long long)ident.key.ordinal,
             (unsigned long long)ident.frame_id, ident.resolved ? "" : ident.reason);
    uint64_t hash = fnv(px, (size_t)w * h * 4);
    if (hash == g_last_hash && !strcmp(claim, g_last_claim)) return;
    g_last_hash = hash;
    snprintf(g_last_claim, sizeof g_last_claim, "%s", claim);
    char png[2300];
    snprintf(png, sizeof png, "%s/present-g%lld-%04llu.png", g_out, (long long)g_generation, (unsigned long long)seq);
    if (write_png(png, px, w, h) < 0) g_errors++;
    char k[300];
    key_cols(&ident, k, sizeof k);
    char fl[80];
    mkvp_tag_flags_str(ident.tag_flags, fl, sizeof fl);
    fprintf(g_pres, "g%lld-%04llu\t%llu\t%s\t%s\t%s\t%s\tframe_id=%llu\t%s\t%s\tvo_drops=%lld\n", (long long)g_generation,
            (unsigned long long)seq, (unsigned long long)seq, k, ident.reason, png,
            ident.presented_new_frame ? "new-picture" : "same-picture", (unsigned long long)ident.frame_id, fl,
            core_state(&ident), ident.vo_drops);
    fflush(g_pres);
}

static int pump_rec(void) {
    int n = mkvp_pump(g_p);
    if (n) record_presentation();
    if (mkvp_fatal(g_p)) { logf_("FATAL %s", mkvp_fatal(g_p)); fprintf(stderr, "FATAL %s\n", mkvp_fatal(g_p)); exit(3); }
    return n;
}

static long ms_since(const struct timespec *t0) {
    struct timespec t1; clock_gettime(CLOCK_MONOTONIC, &t1);
    return (t1.tv_sec - t0->tv_sec) * 1000 + (t1.tv_nsec - t0->tv_nsec) / 1000000;
}

// Pump until nothing (presentation, seek or restart event) has happened for quiet_ms.
static void settle_rec(int quiet_ms, int timeout_ms) {
    struct timespec t0, last;
    clock_gettime(CLOCK_MONOTONIC, &t0);
    last = t0;
    while (ms_since(&t0) < timeout_ms && ms_since(&last) < quiet_ms) {
        int64_t r0 = mkvp_events_seen(g_p, MPV_EVENT_PLAYBACK_RESTART), s0 = mkvp_events_seen(g_p, MPV_EVENT_SEEK);
        int n = pump_rec();
        if (n || r0 != mkvp_events_seen(g_p, MPV_EVENT_PLAYBACK_RESTART) || s0 != mkvp_events_seen(g_p, MPV_EVENT_SEEK))
            clock_gettime(CLOCK_MONOTONIC, &last);
        struct timespec s = {0, 2000000}; nanosleep(&s, NULL);
    }
}

static void do_shot(const char *id, const char *expect, const char *control, const char *tagx, const char *label) {
    MKVIdentity ident, naive;
    mkvp_identify(g_p, &ident);
    mkvp_naive_core_key(g_p, &naive);
    int w, h;
    const uint8_t *px = mkvp_surface(g_p, &w, &h);
    char png[2300];
    snprintf(png, sizeof png, "%s/%s.png", g_out, id);
    if (write_png(png, px, w, h) < 0) { logf_("PNG write failed for %s", id); g_errors++; }
    char k[300], nk[300];
    key_cols(&ident, k, sizeof k);
    key_cols(&naive, nk, sizeof nk);
    
    char fl[80];
    mkvp_tag_flags_str(ident.tag_flags, fl, sizeof fl);
    fprintf(g_tsv, "%s\t%s\t%s\t%s\t%llu\t%s\t%s\t%s\t%s\t%s\tframe_id=%llu\t%s\tvo_drops=%lld\t%s\t%s\n", id, expect, control,
            g_last_request, (unsigned long long)ident.present_seq, k, nk, ident.reason, png, label,
            (unsigned long long)ident.frame_id, fl, ident.vo_drops, tagx, core_state(&ident));
    fflush(g_tsv);
    logf_("SHOT %s request=[%s] present#%llu reported=%s | naive-core=%s | reason=%s | %s", id, g_last_request,
          (unsigned long long)ident.present_seq, ident.resolved ? "KEY" : "UNRESOLVED", naive.resolved ? "key" : "none",
          ident.reason, ident.detail);
}

int main(int argc, char **argv) {
    if (argc != 3) { fprintf(stderr, "usage: player-check OUT_DIR SCRIPT\n"); return 2; }
    snprintf(g_out, sizeof g_out, "%s", argv[1]);
    char p[2300];
    snprintf(p, sizeof p, "%s/adapter.log", g_out); g_log = fopen(p, "a");
    snprintf(p, sizeof p, "%s/results.tsv", g_out); g_tsv = fopen(p, "a");
    snprintf(p, sizeof p, "%s/presentations.tsv", g_out); g_pres = fopen(p, "a");
    FILE *sf = fopen(argv[2], "r");
    if (!g_log || !g_tsv || !g_pres || !sf) { fprintf(stderr, "cannot open output or script\n"); return 2; }
    setvbuf(g_log, NULL, _IOLBF, 0);

    char line[4096];
    int lineno = 0;
    while (fgets(line, sizeof line, sf)) {
        lineno++;
        size_t l = strlen(line);
        while (l && (line[l - 1] == '\n' || line[l - 1] == '\r')) line[--l] = 0;
        if (!l || line[0] == '#') continue;
        char *arg = strchr(line, ' ');
        if (arg) { *arg++ = 0; while (*arg == ' ') arg++; } else arg = line + l;
        logf_("--- %s %s", line, arg);
        if (!strcmp(line, "open")) {
            char err[300] = "";
            if (g_p) mkvp_close(g_p);
            g_p = mkvp_open(arg, ++g_generation, log_line, NULL, err, sizeof err);
            if (!g_p) { logf_("OPEN FAILED: %s", err); fprintf(stderr, "open failed: %s\n", err); g_errors++; break; }
            g_pres_recorded = 0; g_last_hash = 0; g_last_claim[0] = 0;
            snprintf(g_last_request, sizeof g_last_request, "open");
            record_presentation();   // the adapter's pre-load self-check render (no picture) is audited too
            fprintf(g_tsv, "#open\t%s\tstream=%d\tmpv_track=%d\tauto_choice_matched=%d\tpictures=%d\n", arg, mkvp_stream_index(g_p),
                    mkvp_mpv_track_id(g_p), mkvp_mpv_auto_choice_matched(g_p), mkvp_picture_count(g_p));
        } else if (!g_p) {
            fprintf(stderr, "line %d: %s before open\n", lineno, line); g_errors++; break;
        } else if (!strcmp(line, "settle")) {
            settle_rec(250, 4000);
        } else if (!strcmp(line, "pump")) {
            int ms = atoi(arg);
            struct timespec t0; clock_gettime(CLOCK_MONOTONIC, &t0);
            for (;;) {
                struct timespec t1; clock_gettime(CLOCK_MONOTONIC, &t1);
                if ((t1.tv_sec - t0.tv_sec) * 1000 + (t1.tv_nsec - t0.tv_nsec) / 1000000 >= ms) break;
                pump_rec();
                struct timespec s = {0, 2000000}; nanosleep(&s, NULL);
            }
        } else if (!strcmp(line, "sleep")) {
            struct timespec s = {atoi(arg) / 1000, (atoi(arg) % 1000) * 1000000L}; nanosleep(&s, NULL);
        } else if (!strcmp(line, "seek")) {
            snprintf(g_last_request, sizeof g_last_request, "seek %s ms", arg);
            if (mkvp_seek_clip_ms(g_p, atof(arg)) < 0) g_errors++;
        } else if (!strcmp(line, "step")) {
            snprintf(g_last_request, sizeof g_last_request, "step %s", arg);
            if (mkvp_step(g_p, atoi(arg)) < 0) g_errors++;
        } else if (!strcmp(line, "play")) {
            snprintf(g_last_request, sizeof g_last_request, "play");
            mkvp_set_pause(g_p, false);
        } else if (!strcmp(line, "speed")) {
            snprintf(g_last_request, sizeof g_last_request, "speed %s", arg);
            if (mkvp_set_speed(g_p, atof(arg)) < 0) g_errors++;
        } else if (!strcmp(line, "pause")) {
            snprintf(g_last_request, sizeof g_last_request, "pause");
            mkvp_set_pause(g_p, true);
        } else if (!strcmp(line, "hold")) {
            mkvp_set_hold(g_p, true);
        } else if (!strcmp(line, "release")) {
            mkvp_set_hold(g_p, false);
        } else if (!strcmp(line, "mode")) {
            mkvp_set_redraw_always(g_p, !strcmp(arg, "always"));
        } else if (!strcmp(line, "redraw")) {
            snprintf(g_last_request, sizeof g_last_request, "redraw");
            mkvp_request_redraw(g_p);
            pump_rec();
        } else if (!strcmp(line, "shot")) {
            // shot ID [expect=key|unresolved] [label...]
            char *label = strchr(arg, ' ');
            if (label) { *label++ = 0; } else label = arg + strlen(arg);
            const char *expect = "key", *control = "-", *tagx = "-";
            for (;;) {
                if (!strncmp(label, "expect=", 7)) expect = label + 7;
                else if (!strncmp(label, "control=", 8)) control = label + 8;
                else if (!strncmp(label, "tag=", 4)) tagx = label + 4;
                else break;
                char *sp = strchr(label, ' ');
                if (sp) { *sp = 0; label = sp + 1; } else { label = label + strlen(label); break; }
            }
            do_shot(arg, expect, control, tagx, label);
        } else if (!strcmp(line, "close")) {
            mkvp_close(g_p); g_p = NULL;
        } else {
            fprintf(stderr, "line %d: unknown command %s\n", lineno, line); g_errors++; break;
        }
    }
    if (g_p) mkvp_close(g_p);
    fclose(sf); fclose(g_tsv); fclose(g_pres); fclose(g_log);
    return g_errors ? 1 : 0;
}
