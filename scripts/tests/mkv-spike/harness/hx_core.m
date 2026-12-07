// Task 3.1 harness core. See hx_core.h and README.md.
#import <AppKit/AppKit.h>
#import <ImageIO/ImageIO.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

#include "hx_core.h"

#include <errno.h>
#include <fcntl.h>
#include <libproc.h>
#include <mach-o/dyld.h>
#include <pthread.h>
#include <stdatomic.h>
#include <stdlib.h>
#include <string.h>
#include <sys/proc_info.h>
#include <sys/socket.h>
#include <time.h>
#include <unistd.h>

double hx_now_ms(void) {
    struct timespec t; clock_gettime(CLOCK_MONOTONIC, &t);
    return t.tv_sec * 1e3 + t.tv_nsec / 1e6;
}

const char *hx_status_name(HxStatus s) {
    switch (s) {
    case HX_OK: return "OK";
    case HX_ERR_UNRESOLVED: return "ERR_UNRESOLVED_IDENTITY";
    case HX_ERR_TRACK_MISMATCH: return "ERR_TRACK_MISMATCH";
    case HX_ERR_PTS_NOT_IN_STREAM: return "ERR_PTS_NOT_IN_STREAM";
    case HX_ERR_AMBIGUOUS_TIE: return "ERR_AMBIGUOUS_TIE";
    case HX_ERR_READ: return "ERR_READ";
    case HX_ERR_SURFACE_MOVED: return "ERR_SURFACE_MOVED";
    case HX_ERR_STALE_GENERATION: return "ERR_STALE_GENERATION";
    case HX_ERR_ENCODE: return "ERR_ENCODE";
    case HX_ERR_WRITE: return "ERR_WRITE";
    case HX_ERR_PASTEBOARD: return "ERR_PASTEBOARD";
    case HX_ERR_BUSY: return "ERR_BUSY";
    }
    return "ERR_UNKNOWN";
}

// ---- pasteboard -----------------------------------------------------------------------------------------
struct HxPasteboard { void *pb; bool named; };

HxPasteboard *hx_pasteboard_named(const char *name) {
    HxPasteboard *h = calloc(1, sizeof *h);
    NSPasteboard *pb = name ? [NSPasteboard pasteboardWithName:[NSString stringWithUTF8String:name]]
                            : [NSPasteboard generalPasteboard];
    h->pb = (void *)CFBridgingRetain(pb);
    h->named = name != NULL;
    return h;
}
long hx_pasteboard_change_count(HxPasteboard *h) {
    return (long)[(__bridge NSPasteboard *)h->pb changeCount];
}
void hx_pasteboard_release(HxPasteboard *h) {
    if (!h) return;
    NSPasteboard *pb = CFBridgingRelease(h->pb);
    if (h->named) [pb releaseGlobally];
    free(h);
}
static bool pb_write_png(HxPasteboard *h, const uint8_t *png, size_t len) {
    NSPasteboard *pb = (__bridge NSPasteboard *)h->pb;
    [pb clearContents];
    return [pb setData:[NSData dataWithBytes:png length:len] forType:NSPasteboardTypePNG];
}

// ---- PNG and files --------------------------------------------------------------------------------------
int hx_png_encode(const uint8_t *rgba, int w, int h, uint8_t **out, size_t *len) {
    *out = NULL; *len = 0;
    CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CFDataRef data = CFDataCreate(NULL, rgba, (CFIndex)w * h * 4);
    CGDataProviderRef prov = CGDataProviderCreateWithCFData(data);
    CGImageRef img = CGImageCreate((size_t)w, (size_t)h, 8, 32, (size_t)w * 4, cs,
                                   kCGBitmapByteOrderDefault | kCGImageAlphaNoneSkipLast, prov, NULL, false,
                                   kCGRenderingIntentDefault);
    CFMutableDataRef md = CFDataCreateMutable(NULL, 0);
    CGImageDestinationRef dst = CGImageDestinationCreateWithData(md, (__bridge CFStringRef)UTTypePNG.identifier, 1, NULL);
    int rc = -1;
    if (dst && img) {
        CGImageDestinationAddImage(dst, img, NULL);
        if (CGImageDestinationFinalize(dst)) {
            *len = (size_t)CFDataGetLength(md);
            *out = malloc(*len);
            memcpy(*out, CFDataGetBytePtr(md), *len);
            rc = 0;
        }
    }
    if (dst) CFRelease(dst);
    CFRelease(md);
    if (img) CGImageRelease(img);
    CGDataProviderRelease(prov); CFRelease(data); CGColorSpaceRelease(cs);
    return rc;
}

int hx_write_file_atomic(const char *path, const uint8_t *bytes, size_t len) {
    char tmp[1300];
    snprintf(tmp, sizeof tmp, "%s.partial-%d", path, getpid());
    int fd = open(tmp, O_WRONLY | O_CREAT | O_EXCL, 0644);
    if (fd < 0) return -1;
    size_t off = 0;
    while (off < len) {
        ssize_t w = write(fd, bytes + off, len - off);
        if (w <= 0) { close(fd); unlink(tmp); return -1; }
        off += (size_t)w;
    }
    if (fsync(fd) != 0 || close(fd) != 0) { unlink(tmp); return -1; }
    if (rename(tmp, path) != 0) { unlink(tmp); return -1; }
    return 0;
}

// ---- session --------------------------------------------------------------------------------------------
struct HxSession {
    int64_t generation;
    char path[4096];
    MKVPlayer *player;
    RdReader *rd_copy, *rd_bg;
    RdTrackIdentity track;
    HxLogFn log; void *log_ctx;

    // asynchronous request (one at a time)
    pthread_t req_thread;
    bool req_active;
    pthread_mutex_t mu;
    pthread_cond_t cv;
    bool gate_closed;
    atomic_bool req_cancel;
    RdKeyRequest req;
    RdPicture req_pic;
    RdStatus req_status;
    HxResult req_res;
    bool req_we_held;

    // background reads
    pthread_t bg_thread;
    bool bg_active;
    atomic_bool bg_done;
    int64_t *bg_ords; int bg_n;
    char bg_dir[1024], bg_prefix[96];
    char bg_summary[8192];
    int bg_fail;
};

static void hlog(HxSession *s, const char *fmt, ...) __attribute__((format(printf, 2, 3)));
static void hlog(HxSession *s, const char *fmt, ...) {
    if (!s->log) return;
    char b[1500]; va_list ap; va_start(ap, fmt); vsnprintf(b, sizeof b, fmt, ap); va_end(ap);
    s->log(s->log_ctx, b);
}

static int req_cancel_cb(void *ctx) { HxSession *s = ctx; return atomic_load(&s->req_cancel) ? 1 : 0; }

HxSession *hx_open(const char *path, int64_t generation, unsigned player_flags, HxLogFn log, void *log_ctx, char *err,
                   size_t errlen) {
    HxSession *s = calloc(1, sizeof *s);
    s->generation = generation;
    snprintf(s->path, sizeof s->path, "%s", path);
    s->log = log; s->log_ctx = log_ctx;
    pthread_mutex_init(&s->mu, NULL);
    pthread_cond_init(&s->cv, NULL);
    s->player = mkvp_open_ex(path, generation, player_flags, (MKVLogFn)log, log_ctx, err, errlen);
    if (!s->player) { free(s); return NULL; }
    RdStatus st = rd_open(path, (uint64_t)generation, 64u << 20, &s->rd_copy);
    if (st == RD_OK) st = rd_open(path, (uint64_t)generation, 64u << 20, &s->rd_bg);
    if (st != RD_OK) { snprintf(err, errlen, "reader open: %s", rd_status_name(st)); hx_close(s); return NULL; }
    s->track = rd_identity(s->rd_copy);
    RdTrackIdentity t2 = rd_identity(s->rd_bg);
    if (s->track.stream_index != mkvp_stream_index(s->player) || s->track.width != mkvp_width(s->player) ||
        s->track.height != mkvp_height(s->player) || t2.fingerprint != s->track.fingerprint) {
        snprintf(err, errlen, "reader track (stream %d %dx%d) differs from the player's verified track (stream %d %dx%d)",
                 s->track.stream_index, s->track.width, s->track.height, mkvp_stream_index(s->player),
                 mkvp_width(s->player), mkvp_height(s->player));
        hx_close(s);
        return NULL;
    }
    rd_set_cancel(s->rd_copy, req_cancel_cb, s);
    hlog(s, "HX open gen=%lld stream=%d fingerprint=%016llx %dx%d (player and reader agree)", (long long)generation,
         s->track.stream_index, (unsigned long long)s->track.fingerprint, s->track.width, s->track.height);
    return s;
}

MKVPlayer *hx_player(HxSession *s) { return s->player; }
int64_t hx_generation(const HxSession *s) { return s->generation; }
const char *hx_path(const HxSession *s) { return s->path; }

void hx_close(HxSession *s) {
    if (!s) return;
    if (s->req_active) {
        atomic_store(&s->req_cancel, true);
        hx_request_open_gate(s);
        pthread_join(s->req_thread, NULL);
        rd_picture_free(&s->req_pic);
        s->req_active = false;
    }
    if (s->bg_active) { pthread_join(s->bg_thread, NULL); s->bg_active = false; }
    free(s->bg_ords);
    if (s->player) mkvp_close(s->player);
    rd_close(s->rd_copy);
    rd_close(s->rd_bg);
    pthread_mutex_destroy(&s->mu);
    pthread_cond_destroy(&s->cv);
    free(s);
}

int64_t hx_ordinal_for_pts(const RdEntry *e, int64_t n, int64_t pts) {
    int64_t hit = -1, hits = 0;
    for (int64_t i = 0; i < n; i++) if (e[i].pts == pts) { if (hit < 0) hit = i; hits++; }
    if (hits == 0) return -1;
    if (hits > 1) return -2;
    return hit;
}

// Latch the presented surface's key with the barrier held and turn it into a reader request.
static HxStatus latch(HxSession *s, const char *action, HxResult *res, bool *we_held, RdKeyRequest *req) {
    memset(res, 0, sizeof *res);
    snprintf(res->action, sizeof res->action, "%s", action);
    double t0 = hx_now_ms();
    MKVPlayer *p = s->player;
    res->barrier_was_held = mkvp_is_held(p);
    *we_held = false;
    if (!res->barrier_was_held) { mkvp_set_hold(p, true); *we_held = true; }
    res->present_seq = mkvp_present_seq(p);
    mkvp_identify(p, &res->ident);
    res->ms_latch = hx_now_ms() - t0;
    if (!res->ident.resolved) {
        snprintf(res->error, sizeof res->error, "presented surface has no established key: %s", res->ident.reason);
        return HX_ERR_UNRESOLVED;
    }
    const MKVKey *k = &res->ident.key;
    if (k->generation != s->generation) {
        snprintf(res->error, sizeof res->error, "key generation %lld is not the session's %lld", (long long)k->generation,
                 (long long)s->generation);
        return HX_ERR_STALE_GENERATION;
    }
    if (k->stream_index != s->track.stream_index) {
        snprintf(res->error, sizeof res->error, "key stream %d is not the reader's verified stream %d", k->stream_index,
                 s->track.stream_index);
        return HX_ERR_TRACK_MISMATCH;
    }
    memset(req, 0, sizeof *req);
    req->generation = (uint64_t)k->generation;
    req->track = s->track;
    req->pts = k->pts;
    req->time_base = (AVRational){k->tb_num, k->tb_den};
    req->ordinal = k->ordinal;
    if (k->ordinal == MKVP_ORDINAL_PENDING) {
        RdStatus st = rd_ensure_index(s->rd_copy);
        if (st != RD_OK) { snprintf(res->error, sizeof res->error, "reader index: %s", rd_status_name(st)); return HX_ERR_READ; }
        int64_t n = 0;
        const RdEntry *e = rd_entries(s->rd_copy, &n);
        int64_t o = hx_ordinal_for_pts(e, n, k->pts);
        if (o == -1) { snprintf(res->error, sizeof res->error, "pts %lld is not a packet PTS of stream %d", (long long)k->pts, k->stream_index); return HX_ERR_PTS_NOT_IN_STREAM; }
        if (o == -2) { snprintf(res->error, sizeof res->error, "pts %lld is shared by several pictures (equal-PTS tie); ordinal pending, selection ambiguous", (long long)k->pts); return HX_ERR_AMBIGUOUS_TIE; }
        req->ordinal = o;
        snprintf(res->ordinal_source, sizeof res->ordinal_source, "reader-index (player ordinal pending)");
    } else {
        snprintf(res->ordinal_source, sizeof res->ordinal_source, "player-index");
    }
    return HX_OK;
}

static HxStatus publish(HxSession *current, HxResult *res, const RdPicture *pic, const char *out_dir, HxPasteboard *pb) {
    double t0 = hx_now_ms();
    if (res->ident.key.generation != current->generation) {
        snprintf(res->error, sizeof res->error, "clip replaced: request generation %lld, current generation %lld; nothing published",
                 (long long)res->ident.key.generation, (long long)current->generation);
        return HX_ERR_STALE_GENERATION;
    }
    uint8_t *png = NULL; size_t len = 0;
    if (hx_png_encode(pic->rgba, pic->width, pic->height, &png, &len) < 0) { snprintf(res->error, sizeof res->error, "PNG encode failed"); return HX_ERR_ENCODE; }
    char path[1200];
    snprintf(path, sizeof path, "%s/%s.png", out_dir, res->action);
    if (hx_write_file_atomic(path, png, len) < 0) {
        snprintf(res->error, sizeof res->error, "write %s: %s", path, strerror(errno));
        free(png);
        return HX_ERR_WRITE;
    }
    snprintf(res->disk_path, sizeof res->disk_path, "%s", path);
    bool ok = pb_write_png(pb, png, len);
    free(png);
    if (!ok) { snprintf(res->error, sizeof res->error, "pasteboard refused the PNG"); return HX_ERR_PASTEBOARD; }
    res->published = true;
    res->ms_publish = hx_now_ms() - t0;
    return HX_OK;
}

static void fill_read(HxResult *res, const RdPicture *pic) {
    res->rkey = pic->key;
    res->width = pic->width; res->height = pic->height;
    res->peak_cache_bytes = pic->peak_cache_bytes;
    res->packets_read = pic->packets_read; res->frames_decoded = pic->frames_decoded;
}

static void finish_log(HxSession *s, HxResult *res) {
    const MKVKey *k = &res->ident.key;
    hlog(s, "HX action %s status=%s present#%llu->#%llu held_before=%d key gen=%lld stream=%d ordinal=%lld pts=%lld/%d/%d "
            "(%s) read ord=%lld %dx%d peak=%zu pb=%ld->%ld disk=%s err=%s",
         res->action, hx_status_name(res->status), (unsigned long long)res->present_seq,
         (unsigned long long)res->present_seq_after, res->barrier_was_held, (long long)k->generation, k->stream_index,
         (long long)k->ordinal, (long long)k->pts, k->tb_num, k->tb_den, res->ordinal_source, (long long)res->rkey.ordinal,
         res->width, res->height, res->peak_cache_bytes, res->pb_count_before, res->pb_count_after,
         res->disk_path[0] ? res->disk_path : "-", res->error[0] ? res->error : "-");
}

HxStatus hx_copy_save(HxSession *s, const char *action, const char *out_dir, HxPasteboard *pb, const char *surface_png,
                      bool keep_held, HxResult *res) {
    double t0 = hx_now_ms();
    bool we_held = false;
    RdKeyRequest req;
    long pb0 = hx_pasteboard_change_count(pb);
    HxStatus st = latch(s, action, res, &we_held, &req);
    res->pb_count_before = pb0;
    if (surface_png) {   // headless evidence: the surface as latched (never published)
        int w, h; const uint8_t *px = mkvp_surface(s->player, &w, &h);
        uint8_t *png; size_t len;
        if (hx_png_encode(px, w, h, &png, &len) == 0) { hx_write_file_atomic(surface_png, png, len); free(png); }
    }
    RdPicture pic = {0};
    if (st == HX_OK) {
        double tr = hx_now_ms();
        RdStatus rs = rd_read_picture(s->rd_copy, &req, &pic);
        res->ms_read = hx_now_ms() - tr;
        if (rs != RD_OK) { snprintf(res->error, sizeof res->error, "reader: %s", rd_status_name(rs)); st = HX_ERR_READ; }
        else fill_read(res, &pic);
    }
    res->present_seq_after = mkvp_present_seq(s->player);
    if (st == HX_OK && res->present_seq_after != res->present_seq) {
        snprintf(res->error, sizeof res->error, "surface changed during the action (#%llu -> #%llu)",
                 (unsigned long long)res->present_seq, (unsigned long long)res->present_seq_after);
        st = HX_ERR_SURFACE_MOVED;
    }
    if (st == HX_OK) st = publish(s, res, &pic, out_dir, pb);
    rd_picture_free(&pic);
    res->pb_count_after = hx_pasteboard_change_count(pb);
    if (we_held && !keep_held) mkvp_set_hold(s->player, false);
    res->status = st;
    res->ms_total = hx_now_ms() - t0;
    finish_log(s, res);
    return st;
}

// ---- asynchronous request ---------------------------------------------------------------------------------
static void *req_worker(void *arg) {
    HxSession *s = arg;
    pthread_mutex_lock(&s->mu);
    while (s->gate_closed) pthread_cond_wait(&s->cv, &s->mu);
    pthread_mutex_unlock(&s->mu);
    double t = hx_now_ms();
    s->req_status = rd_read_picture(s->rd_copy, &s->req, &s->req_pic);
    s->req_res.ms_read = hx_now_ms() - t;
    return NULL;
}

HxStatus hx_request_begin(HxSession *s, const char *action, bool gate_closed, HxResult *res) {
    if (s->req_active) { memset(res, 0, sizeof *res); snprintf(res->action, sizeof res->action, "%s", action); res->status = HX_ERR_BUSY; return HX_ERR_BUSY; }
    HxStatus st = latch(s, action, res, &s->req_we_held, &s->req);
    res->status = st;
    if (st != HX_OK) { if (s->req_we_held) mkvp_set_hold(s->player, false); finish_log(s, res); return st; }
    s->req_res = *res;
    memset(&s->req_pic, 0, sizeof s->req_pic);
    atomic_store(&s->req_cancel, false);
    s->gate_closed = gate_closed;
    s->req_active = true;
    pthread_create(&s->req_thread, NULL, req_worker, s);
    hlog(s, "HX request %s started (gate %s), key ordinal=%lld pts=%lld gen=%lld", action, gate_closed ? "closed" : "open",
         (long long)s->req.ordinal, (long long)s->req.pts, (long long)s->req.generation);
    return HX_OK;
}
void hx_request_open_gate(HxSession *s) {
    pthread_mutex_lock(&s->mu);
    s->gate_closed = false;
    pthread_cond_broadcast(&s->cv);
    pthread_mutex_unlock(&s->mu);
}
void hx_request_cancel(HxSession *s) { atomic_store(&s->req_cancel, true); }
bool hx_request_pending(const HxSession *s) { return s->req_active; }

HxStatus hx_request_finish(HxSession *origin, HxSession *current, const char *out_dir, HxPasteboard *pb, HxResult *res) {
    if (!origin->req_active) { memset(res, 0, sizeof *res); res->status = HX_ERR_BUSY; snprintf(res->error, sizeof res->error, "no request pending"); return HX_ERR_BUSY; }
    pthread_join(origin->req_thread, NULL);
    origin->req_active = false;
    *res = origin->req_res;
    res->pb_count_before = hx_pasteboard_change_count(pb);
    HxStatus st = HX_OK;
    if (origin->req_status != RD_OK) {
        snprintf(res->error, sizeof res->error, "reader: %s", rd_status_name(origin->req_status));
        st = HX_ERR_READ;
    } else {
        fill_read(res, &origin->req_pic);
    }
    // Publication is decided against the session now on screen, not the one that issued the request.
    if (st == HX_OK) st = publish(current, res, &origin->req_pic, out_dir, pb);
    else if (res->ident.key.generation != current->generation) {
        char e[400]; snprintf(e, sizeof e, "%s; clip replaced (generation %lld -> %lld), nothing published", res->error,
                              (long long)res->ident.key.generation, (long long)current->generation);
        snprintf(res->error, sizeof res->error, "%s", e);
    }
    rd_picture_free(&origin->req_pic);
    res->pb_count_after = hx_pasteboard_change_count(pb);
    if (origin->player && origin->req_we_held) mkvp_set_hold(origin->player, false);
    atomic_store(&origin->req_cancel, false);   // later Copy/Save on this reader must not inherit the cancel
    res->status = st;
    finish_log(current, res);
    return st;
}

RdStatus hx_submit_key_to(HxSession *holder, HxSession *other, const HxResult *latched) {
    (void)holder;
    RdKeyRequest req = {0};
    const MKVKey *k = &latched->ident.key;
    req.generation = (uint64_t)k->generation;
    req.track = other->track;   // even with the new clip's own track identity, the stale generation must be refused
    req.ordinal = latched->rkey.ordinal >= 0 && latched->rkey.pts == k->pts ? latched->rkey.ordinal : k->ordinal;
    req.pts = k->pts;
    req.time_base = (AVRational){k->tb_num, k->tb_den};
    RdPicture pic = {0};
    RdStatus st = rd_read_picture(other->rd_copy, &req, &pic);
    rd_picture_free(&pic);
    return st;
}

void hx_retire_player(HxSession *s) { if (s->player) { mkvp_close(s->player); s->player = NULL; } }

// ---- background reads ---------------------------------------------------------------------------------------
static void *bg_worker(void *arg) {
    HxSession *s = arg;
    size_t off = 0;
    s->bg_fail = 0;
    RdStatus st = rd_ensure_index(s->rd_bg);
    if (st != RD_OK) { snprintf(s->bg_summary, sizeof s->bg_summary, "index %s\n", rd_status_name(st)); s->bg_fail = s->bg_n; atomic_store(&s->bg_done, true); return NULL; }
    int64_t n = 0;
    const RdEntry *e = rd_entries(s->rd_bg, &n);
    RdInfo info; rd_info(s->rd_bg, &info);
    for (int i = 0; i < s->bg_n; i++) {
        int64_t o = s->bg_ords[i];
        RdKeyRequest req = {.generation = (uint64_t)s->generation, .track = rd_identity(s->rd_bg), .ordinal = o,
                            .pts = (o >= 0 && o < n) ? e[o].pts : -1, .time_base = info.time_base};
        RdPicture pic = {0};
        double t = hx_now_ms();
        RdStatus rs = rd_read_picture(s->rd_bg, &req, &pic);
        double ms = hx_now_ms() - t;
        char path[1300] = "-";
        if (rs == RD_OK) {
            snprintf(path, sizeof path, "%s/%s-%03lld.png", s->bg_dir, s->bg_prefix, (long long)o);
            uint8_t *png; size_t len;
            if (hx_png_encode(pic.rgba, pic.width, pic.height, &png, &len) == 0) { hx_write_file_atomic(path, png, len); free(png); }
        } else s->bg_fail++;
        off += (size_t)snprintf(s->bg_summary + off, sizeof s->bg_summary - off,
                                "bg\tordinal=%lld\tpts=%lld\tstatus=%s\t%dx%d\tpeak=%zu\tms=%.2f\t%s\n", (long long)o,
                                (long long)req.pts, rd_status_name(rs), pic.width, pic.height, pic.peak_cache_bytes, ms, path);
        if (off >= sizeof s->bg_summary) off = sizeof s->bg_summary - 1;
        rd_picture_free(&pic);
    }
    atomic_store(&s->bg_done, true);
    return NULL;
}

int hx_background_start(HxSession *s, const int64_t *ords, int n, const char *out_dir, const char *prefix) {
    if (s->bg_active) return -1;
    free(s->bg_ords);
    s->bg_ords = malloc(sizeof *ords * (size_t)n);
    memcpy(s->bg_ords, ords, sizeof *ords * (size_t)n);
    s->bg_n = n;
    snprintf(s->bg_dir, sizeof s->bg_dir, "%s", out_dir);
    snprintf(s->bg_prefix, sizeof s->bg_prefix, "%s", prefix);
    s->bg_summary[0] = 0;
    atomic_store(&s->bg_done, false);
    s->bg_active = true;
    return pthread_create(&s->bg_thread, NULL, bg_worker, s);
}
bool hx_background_done(HxSession *s) { return atomic_load(&s->bg_done); }
int hx_background_join(HxSession *s, char *summary, size_t n) {
    if (!s->bg_active) return -1;
    pthread_join(s->bg_thread, NULL);
    s->bg_active = false;
    snprintf(summary, n, "%s", s->bg_summary);
    return s->bg_fail;
}

// ---- direct-file evidence: fd sampler ----------------------------------------------------------------------
typedef struct { char kind[12]; char path[1100]; int flags; double first, last; long samples; } TraceRow;
static TraceRow *g_rows; static int g_nrows, g_caprows;
static pthread_t g_trace_thread;
static atomic_bool g_trace_run;
static int g_trace_period;
static long g_trace_passes;
static double g_trace_t0;
static pthread_mutex_t g_trace_mu = PTHREAD_MUTEX_INITIALIZER;

static void trace_note(const char *kind, const char *path, int flags, double t) {
    for (int i = 0; i < g_nrows; i++)
        if (!strcmp(g_rows[i].kind, kind) && !strcmp(g_rows[i].path, path) && g_rows[i].flags == flags) {
            g_rows[i].last = t; g_rows[i].samples++; return;
        }
    if (g_nrows == g_caprows) { g_caprows = g_caprows ? g_caprows * 2 : 64; g_rows = realloc(g_rows, sizeof *g_rows * (size_t)g_caprows); }
    TraceRow *r = &g_rows[g_nrows++];
    snprintf(r->kind, sizeof r->kind, "%s", kind);
    snprintf(r->path, sizeof r->path, "%s", path);
    r->flags = flags; r->first = r->last = t; r->samples = 1;
}

static void trace_pass(void) {
    pid_t pid = getpid();
    int sz = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, NULL, 0);
    if (sz <= 0) return;
    struct proc_fdinfo *fds = malloc((size_t)sz + 64 * sizeof *fds);
    sz = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, fds, sz + 64 * (int)sizeof *fds);
    int nfd = sz / (int)sizeof *fds;
    double t = hx_now_ms() - g_trace_t0;
    pthread_mutex_lock(&g_trace_mu);
    for (int i = 0; i < nfd; i++) {
        if (fds[i].proc_fdtype == PROX_FDTYPE_VNODE) {
            struct vnode_fdinfowithpath v;
            if (proc_pidfdinfo(pid, fds[i].proc_fd, PROC_PIDFDVNODEPATHINFO, &v, sizeof v) == (int)sizeof v)
                trace_note("vnode", v.pvip.vip_path, (int)(v.pfi.fi_openflags & (FREAD | FWRITE)), t);
        } else if (fds[i].proc_fdtype == PROX_FDTYPE_SOCKET) {
            struct socket_fdinfo si;
            char d[64] = "socket";
            if (proc_pidfdinfo(pid, fds[i].proc_fd, PROC_PIDFDSOCKETINFO, &si, sizeof si) == (int)sizeof si)
                snprintf(d, sizeof d, "family=%d type=%d", si.psi.soi_family, si.psi.soi_type);
            trace_note("socket", d, 0, t);
        } else {
            char d[32]; snprintf(d, sizeof d, "fdtype=%u", fds[i].proc_fdtype);
            trace_note("other", d, 0, t);
        }
    }
    g_trace_passes++;
    pthread_mutex_unlock(&g_trace_mu);
    free(fds);
}

static void *trace_main(void *a) {
    (void)a;
    while (atomic_load(&g_trace_run)) { trace_pass(); usleep((useconds_t)g_trace_period); }
    return NULL;
}

void hx_trace_start(int period_us) {
    g_trace_period = period_us; g_trace_t0 = hx_now_ms(); g_trace_passes = 0;
    atomic_store(&g_trace_run, true);
    pthread_create(&g_trace_thread, NULL, trace_main, NULL);
}

void hx_trace_stop(const char *tsv) {
    atomic_store(&g_trace_run, false);
    pthread_join(g_trace_thread, NULL);
    trace_pass();
    FILE *f = fopen(tsv, "w");
    if (!f) return;
    fprintf(f, "# in-process fd sampler (proc_pidinfo PROC_PIDLISTFDS + PROC_PIDFDVNODEPATHINFO/SOCKETINFO), period %d us, %ld passes, %.0f ms\n",
            g_trace_period, g_trace_passes, hx_now_ms() - g_trace_t0);
    fprintf(f, "kind\tpath\tmode\tfirst_ms\tlast_ms\tsamples\n");
    for (int i = 0; i < g_nrows; i++)
        fprintf(f, "%s\t%s\t%s%s\t%.1f\t%.1f\t%ld\n", g_rows[i].kind, g_rows[i].path, g_rows[i].flags & FREAD ? "r" : "",
                g_rows[i].flags & FWRITE ? "w" : "", g_rows[i].first, g_rows[i].last, g_rows[i].samples);
    fclose(f);
}

// ---- direct-file evidence: FIFO open detector ----------------------------------------------------------------
static char **g_fifos; static int g_nfifo; static bool *g_fifo_hit;
static pthread_t g_fifo_thread;
static atomic_bool g_fifo_run;
static char g_fifo_log[16384]; static size_t g_fifo_off; static int g_fifo_hits;

static void *fifo_main(void *a) {
    (void)a;
    double t0 = hx_now_ms();
    while (atomic_load(&g_fifo_run)) {
        for (int i = 0; i < g_nfifo; i++) {
            if (g_fifo_hit[i]) continue;   // one hit per sidecar; reopening would keep feeding the reader
            int fd = open(g_fifos[i], O_WRONLY | O_NONBLOCK);
            if (fd >= 0) {   // someone holds the read end: an open-for-read of this sidecar is in progress
                g_fifo_hits++;
                g_fifo_hit[i] = true;
                if (g_fifo_off < sizeof g_fifo_log - 1300)
                    g_fifo_off += (size_t)snprintf(g_fifo_log + g_fifo_off, sizeof g_fifo_log - g_fifo_off,
                                                   "OPENED\t%s\t%.1f\n", g_fifos[i], hx_now_ms() - t0);
                close(fd);   // reader sees EOF
            }
        }
        usleep(200);
    }
    return NULL;
}

bool hx_fifo_watch_active(void) { return atomic_load(&g_fifo_run); }
bool hx_trace_active(void) { return atomic_load(&g_trace_run); }
void hx_fifo_watch_start(const char *const *paths, int n) {
    g_fifos = calloc((size_t)n, sizeof *g_fifos);
    g_fifo_hit = calloc((size_t)n, sizeof *g_fifo_hit);
    for (int i = 0; i < n; i++) g_fifos[i] = strdup(paths[i]);
    g_nfifo = n; g_fifo_hits = 0; g_fifo_off = 0; g_fifo_log[0] = 0;
    atomic_store(&g_fifo_run, true);
    pthread_create(&g_fifo_thread, NULL, fifo_main, NULL);
}

int hx_fifo_watch_stop(const char *tsv) {
    atomic_store(&g_fifo_run, false);
    pthread_join(g_fifo_thread, NULL);
    FILE *f = fopen(tsv, "w");
    if (f) {
        fprintf(f, "# FIFO sidecar open detector: write-end open(O_NONBLOCK) every 200 us; a hit means a reader had the FIFO open\n");
        for (int i = 0; i < g_nfifo; i++) fprintf(f, "WATCHED\t%s\n", g_fifos[i]);
        fputs(g_fifo_log, f);
        fprintf(f, "HITS\t%d\n", g_fifo_hits);
        fclose(f);
    }
    for (int i = 0; i < g_nfifo; i++) free(g_fifos[i]);
    free(g_fifos); g_fifos = NULL;
    free(g_fifo_hit); g_fifo_hit = NULL;
    return g_fifo_hits;
}

void hx_dump_loaded_images(const char *path) {
    FILE *f = fopen(path, "w");
    if (!f) return;
    uint32_t n = _dyld_image_count();
    for (uint32_t i = 0; i < n; i++) fprintf(f, "%s\n", _dyld_get_image_name(i));
    fclose(f);
}
