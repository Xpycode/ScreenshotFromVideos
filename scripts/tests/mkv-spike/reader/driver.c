// Standalone driver for the experiment reader. Reads a command script (stdin or a file), emits one
// machine-readable line per command on stdout and one PNG per single-picture request into <outdir>.
// It never reads manifest.json or any pixel marker.
//
// Usage: mkvread <outdir> [script]
// Commands (one per line, key=value tokens; '#' starts a comment):
//   open <generation> <path to end of line>
//   index                                  build ordinal information and print it
//   read <label> ordinal=N pts=P tb=NUM/DEN [gen=G] [stream=S] [fp=HEX] [w=W] [h=H] [cancel_after=K]
//   at <label> t=NUM/DEN [gen=G] [stream=S]      clip-relative instant in exact rational seconds
//   stride <label> step=N [gen=G]                ordinals 0, N, 2N, ... (keys come from the index)
//   stats | close | ties-selftest
// Identity fields default to the track the reader verified at open; gen defaults to the open generation.
#include "reader.h"
#include <libavutil/log.h>

#include <inttypes.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static RdReader *g_r;
static uint64_t g_gen;
static const char *g_out;

static int g_cancel_after, g_cancel_calls;
static int cancel_cb(void *ctx) { (void)ctx; return g_cancel_after > 0 && ++g_cancel_calls >= g_cancel_after; }

static const char *arg(char **tok, int n, const char *key) {
    size_t k = strlen(key);
    for (int i = 0; i < n; i++)
        if (!strncmp(tok[i], key, k) && tok[i][k] == '=') return tok[i] + k + 1;
    return NULL;
}
static int64_t argi(char **tok, int n, const char *key, int64_t dflt) {
    const char *v = arg(tok, n, key);
    return v ? strtoll(v, NULL, 10) : dflt;
}
static int parse_rat(const char *s, int64_t *num, int64_t *den) {
    char *end;
    *num = strtoll(s, &end, 10);
    if (*end == '/') { *den = strtoll(end + 1, &end, 10); } else *den = 1;
    return *end == 0 && *den > 0;
}

static void print_key(const RdKey *k) {
    printf(" stream=%d ordinal=%" PRId64 " pts=%" PRId64 " tb=%d/%d clip_pts=%" PRId64 " clip_s=%.6f end_pts=%" PRId64
           " ties=%d tie_index=%d",
           k->stream_index, k->ordinal, k->pts, k->time_base.num, k->time_base.den, k->clip_pts,
           (double)k->clip_pts * k->time_base.num / k->time_base.den, k->display_end_pts, k->tie_count, k->tie_index);
}

static void do_picture(const char *label, const RdKeyRequest *req) {
    RdPicture pic;
    g_cancel_calls = 0;
    RdStatus s = rd_read_picture(g_r, req, &pic);
    printf("RESULT label=%s status=%s req_ordinal=%" PRId64, label, rd_status_name(s), req->ordinal);
    if (s == RD_OK) {
        char path[4096];
        snprintf(path, sizeof path, "%s/%s.png", g_out, label);
        RdStatus w = rd_write_png(&pic, path);
        print_key(&pic.key);
        printf(" w=%d h=%d peak_cache=%zu packets=%d frames=%d keyframe_pts=%" PRId64 " seek_exact=%d drained=%d png=%s%s",
               pic.width, pic.height, pic.peak_cache_bytes, pic.packets_read, pic.frames_decoded, pic.keyframe_pts,
               pic.seek_landed_exact, pic.drained, w == RD_OK ? path : "-", w == RD_OK ? "" : " png_error=1");
        rd_picture_free(&pic);
    }
    printf("\n");
}

static void print_stats(const char *what) {
    RdLive l = rd_live();
    printf("STATS %s format_ctx=%d codec_ctx=%d frames=%d packets=%d sws_ctx=%d buffers=%d", what, l.format_ctx,
           l.codec_ctx, l.frames, l.packets, l.sws_ctx, l.buffers);
    if (g_r) printf(" reader_peak_cache=%zu", rd_peak_cache_bytes(g_r));
    printf("\n");
}

static void print_info(void) {
    RdInfo i;
    rd_info(g_r, &i);
    printf("INFO stream=%d fingerprint=%016" PRIx64 " codec=%d w=%d h=%d tb=%d/%d clip_zero_pts=%" PRId64 " pictures=%" PRId64
           " first_pts=%" PRId64 " leading_gap_ticks=%" PRId64 " end_pts=%" PRId64 " end_source=\"%s\" tie_groups=%d short_durations=%d keyframes=%d\n",
           i.stream_index, i.fingerprint, i.codec_id, i.width, i.height, i.time_base.num, i.time_base.den, i.clip_zero_pts,
           i.picture_count, i.first_pts, i.leading_gap_ticks, i.display_end_pts,
           i.display_end_source ? i.display_end_source : "", i.tie_groups, i.short_durations, i.keyframes);
}

static RdTrackIdentity identity_from(char **t, int n) {
    RdTrackIdentity id = rd_identity(g_r);
    id.stream_index = (int)argi(t, n, "stream", id.stream_index);
    { const char *v = arg(t, n, "fp"); if (v) id.fingerprint = strtoull(v, NULL, 16); }
    id.width = (int)argi(t, n, "w", id.width);
    id.height = (int)argi(t, n, "h", id.height);
    return id;
}

static void ties_selftest(void) {
    // Synthetic packet list with two pictures sharing pts 100, demuxed out of order.
    RdEntry e[4] = { { .pts = 200, .decode_index = 0 }, { .pts = 100, .decode_index = 1 },
                     { .pts = 100, .decode_index = 2 }, { .pts = 0, .decode_index = 3 } };
    rd_sort_entries(e, 4);
    int ok = e[0].pts == 0 && e[1].pts == 100 && e[1].decode_index == 1 && e[2].pts == 100 && e[2].decode_index == 2 &&
             e[3].pts == 200 && rd_count_ties(e, 4) == 1;
    printf("RESULT label=ties-selftest status=%s tie_groups=%d order=%d,%d,%d\n", ok ? "OK" : "FAIL", rd_count_ties(e, 4),
           e[1].decode_index, e[2].decode_index, e[0].decode_index);
}

static void run_line(char *line) {
    char *tok[32];
    int n = 0;
    char *hash = strchr(line, '#');
    if (hash && (hash == line)) return;
    char *cmd = strtok(line, " \t\r\n");
    if (!cmd) return;
    if (!strcmp(cmd, "open")) {
        char *gen = strtok(NULL, " \t");
        char *path = strtok(NULL, "\r\n");
        if (!gen || !path) { printf("RESULT label=open status=ERR_BAD_ARG\n"); return; }
        rd_close(g_r);  // replacing the clip releases the previous generation's handles first
        g_r = NULL;
        g_gen = strtoull(gen, NULL, 10);
        RdStatus s = rd_open(path, g_gen, 64u << 20, &g_r);
        printf("RESULT label=open status=%s gen=%" PRIu64 "\n", rd_status_name(s), g_gen);
        if (s == RD_OK) rd_set_cancel(g_r, cancel_cb, NULL);
        return;
    }
    if (!strcmp(cmd, "close")) { rd_close(g_r); g_r = NULL; print_stats("after-close"); return; }
    if (!strcmp(cmd, "stats")) { print_stats("now"); return; }
    if (!strcmp(cmd, "ties-selftest")) { ties_selftest(); return; }
    char *label = strtok(NULL, " \t\r\n");
    char *t;
    while (n < 32 && (t = strtok(NULL, " \t\r\n"))) tok[n++] = t;
    if (!g_r) { printf("RESULT label=%s status=ERR_NO_READER\n", label ? label : cmd); return; }
    if (!strcmp(cmd, "index")) {
        RdStatus s = rd_ensure_index(g_r);
        printf("RESULT label=index status=%s\n", rd_status_name(s));
        if (s != RD_OK) return;
        print_info();
        int64_t c;
        const RdEntry *e = rd_entries(g_r, &c);
        for (int64_t i = 0; i < c; i++)
            printf("PIC ordinal=%" PRId64 " pts=%" PRId64 " dts=%" PRId64 " dur=%" PRId64 " key=%d decode_index=%d\n", i,
                   e[i].pts, e[i].dts, e[i].duration, e[i].key, e[i].decode_index);
        return;
    }
    if (!label) { printf("RESULT label=%s status=ERR_BAD_ARG\n", cmd); return; }
    uint64_t gen = (uint64_t)argi(tok, n, "gen", (int64_t)g_gen);
    g_cancel_after = (int)argi(tok, n, "cancel_after", 0);
    if (!strcmp(cmd, "read")) {
        RdKeyRequest req = { gen, identity_from(tok, n), argi(tok, n, "ordinal", -1), argi(tok, n, "pts", 0), { 0, 1 } };
        int64_t a = 0, b = 1;
        if (!arg(tok, n, "tb") || !parse_rat(arg(tok, n, "tb"), &a, &b)) { printf("RESULT label=%s status=ERR_BAD_ARG\n", label); return; }
        req.time_base = (AVRational){ (int)a, (int)b };
        do_picture(label, &req);
    } else if (!strcmp(cmd, "at")) {
        int64_t a, b;
        if (!arg(tok, n, "t") || !parse_rat(arg(tok, n, "t"), &a, &b)) { printf("RESULT label=%s status=ERR_BAD_ARG\n", label); return; }
        RdKey k;
        RdStatus s = rd_resolve_time(g_r, gen, identity_from(tok, n), a, b, &k);
        if (s != RD_OK) { printf("RESULT label=%s status=%s at=%" PRId64 "/%" PRId64 "\n", label, rd_status_name(s), a, b); return; }
        RdKeyRequest req = { gen, identity_from(tok, n), k.ordinal, k.pts, k.time_base };
        printf("AT label=%s t=%" PRId64 "/%" PRId64 "\n", label, a, b);
        do_picture(label, &req);
    } else if (!strcmp(cmd, "stride")) {
        int64_t step = argi(tok, n, "step", 0);
        RdStatus s = step > 0 ? rd_ensure_index(g_r) : RD_ERR_BAD_ARG;
        if (s != RD_OK) { printf("RESULT label=%s status=%s\n", label, rd_status_name(s)); return; }
        int64_t c;
        const RdEntry *e = rd_entries(g_r, &c);
        RdInfo info;
        rd_info(g_r, &info);
        for (int64_t o = 0; o < c; o += step) {
            char l[256];
            snprintf(l, sizeof l, "%s-%03" PRId64, label, o);
            RdKeyRequest req = { gen, identity_from(tok, n), o, e[o].pts, info.time_base };
            do_picture(l, &req);
        }
    } else printf("RESULT label=%s status=ERR_BAD_ARG\n", cmd);
}

int main(int argc, char **argv) {
    if (argc < 2 || argc > 3) { fprintf(stderr, "usage: mkvread <outdir> [script]\n"); return 2; }
    g_out = argv[1];
    av_log_set_level(AV_LOG_ERROR);
    FILE *in = argc == 3 ? fopen(argv[2], "r") : stdin;
    if (!in) { fprintf(stderr, "cannot open script\n"); return 2; }
    char line[8192];
    while (fgets(line, sizeof line, in)) { run_line(line); fflush(stdout); }
    rd_close(g_r);
    g_r = NULL;
    print_stats("at-exit");
    RdLive l = rd_live();
    return (l.format_ctx | l.codec_ctx | l.frames | l.packets | l.sws_ctx | l.buffers) ? 1 : 0;
}
