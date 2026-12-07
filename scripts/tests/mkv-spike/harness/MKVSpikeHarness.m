// Visible harness app for task 3.1: one window with the libmpv-rendered picture drawn 1:1 and a status field,
// scripted actions advanced with `n`. Copy/Save goes through hx_core: key from the presented surface, picture from
// the independent FFmpeg reader, written to the GENERAL pasteboard of the login it runs in (run it only in the
// Atlas helper) and to $HOME/mkv-spike-3.1/<script>/<action>.png. It never copies screen pixels.
//
// Environment: MKV_SPIKE_CLIP_A, MKV_SPIKE_CLIP_B (absolute paths), MKV_SPIKE_SCRIPT = A or B.
// Output: $HOME/mkv-spike-3.1/<script>/{actions.tsv,background.tsv,harness.log,<action>.png}
// Picture/status coherence is the 2.4 app's: picture and status are committed in one CATransaction.
#import <Cocoa/Cocoa.h>
#import <QuartzCore/QuartzCore.h>

#include "hx_core.h"

typedef struct { const char *id; const char *steps; const char *expect; } Action;

static const Action kScriptA[] = {
    {"V01-open-index-suspended", "open-defer A", "first picture, ordinal pending (index suspended)"},
    {"V02-copy-first-index-suspended", "copy want=0", "copy: ordinal 0 resolved by the reader's index"},
    {"V03-play-slow-index-suspended", "speed 0.1;play", "PLAYING at 0.1x with the index still suspended"},
    {"V04-copy-playing-index-suspended", "copy keep-held", "copy while playing: latched picture stays (barrier held) for the screenshot"},
    {"V05-release-pause-build-index", "release;pause;index", "paused; index built"},
    {"V06-seek-12", "seek 400", "ordinal 12"},
    {"V07-copy-12", "copy want=12", "copy 12"},
    {"V08-hold-request-13", "hold;seek 2400", "screen stays 12, 13 requested and held"},
    {"V09-copy-pair1-held", "copy want=12", "copy while 13 is pending: 12"},
    {"V10-release", "release", "13 shown"},
    {"V11-copy-pair1-released", "copy want=13", "copy 13"},
    {"V12-hold-request-12", "hold;seek 400", "screen stays 13, 12 requested and held"},
    {"V13-copy-pair2-reverse-held", "copy want=13", "copy while 12 is pending: 13"},
    {"V14-release", "release", "12 shown"},
    {"V15-copy-pair2-reverse-released", "copy want=12", "copy 12"},
    {"V16-hold-rapid-reversals", "hold;seek 2400;seek 0;seek 2900;seek 33", "screen stays 12; four requests"},
    {"V17-copy-pair3-reversals-held", "copy want=12", "copy 12"},
    {"V18-release", "release", "ordinal 1 (last request wins)"},
    {"V19-copy-pair3-reversals-released", "copy want=1", "copy 1"},
    {"V20-hold-long", "hold;seek 2433", "screen stays 1; wait 3 s"},
    {"V21-copy-pair4-long-hold-held", "copy want=1", "copy 1 after the long hold"},
    {"V22-release", "release", "ordinal 14"},
    {"V23-copy-pair4-long-hold-released", "copy want=14", "copy 14"},
    {"V24-step-back", "step -1", "ordinal 13 (adjacent)"},
    {"V25-copy-adjacent-13", "copy want=13", "copy 13"},
    {"V26-seek-28", "seek 2867", "ordinal 28"},
    {"V27-hold-request-final", "hold;seek 2900", "screen stays 28, final picture requested"},
    {"V28-copy-pair5-final-held", "copy want=28", "copy 28"},
    {"V29-release", "release", "final picture 29"},
    {"V30-copy-pair5-final-released", "copy want=29", "copy 29 (final, delayed by reordering)"},
    {"V31-play-slow", "seek 0;speed 0.1;play", "PLAYING at 0.1x from 0"},
    {"V32-copy-playing-1", "copy keep-held", "copy while playing (latched, held for the screenshot)"},
    {"V33-release-continue", "release", "playing again"},
    {"V34-copy-playing-2", "copy keep-held", "copy while playing"},
    {"V35-release-pause", "release;pause", "paused"},
    {"V36-seek-13", "seek 2400", "ordinal 13"},
    {"V37-background-reads", "bg-read 29,0,13,12,1,28", "six reads on the second reader; screen stays 13"},
    {"V38-copy-after-background", "copy want=13", "copy 13"},
    {"V39-seek-final", "seek 2900", "ordinal 29"},
    {"V40-request-pending", "request-begin closed", "request for 29 latched, read waits at the gate"},
    {"V41-replace-with-B", "replace B", "Fixture B shown (new generation) while the A request is pending"},
    {"V42-request-finish-stale", "request-open-gate;request-finish expect=ERR_STALE_GENERATION", "refused: nothing published"},
    {"V43-old-key-to-new-reader", "stale-key", "new reader refuses the old key"},
    {"V44-copy-new-clip", "copy want=0", "copy Fixture B ordinal 0 (marker track 3)"},
};

static const Action kScriptB[] = {
    {"W01-open-held", "open B;hold", "barrier held before the first picture: surface has no picture"},
    {"W02-copy-no-picture", "copy expect=ERR_UNRESOLVED_IDENTITY", "refused before writing"},
    {"W03-release", "release", "ordinal 0 (pts 500)"},
    {"W04-copy-first", "copy want=0", "copy 0"},
    {"W05-seek-second", "seek 1000", "ordinal 1"},
    {"W06-hold-request-final", "hold;seek 3000", "screen stays 1"},
    {"W07-copy-pair-held", "copy want=1", "copy 1"},
    {"W08-release", "release", "ordinal 2 (final)"},
    {"W09-copy-pair-released-final", "copy want=2", "copy 2"},
    {"W10-hold-reverse", "hold;seek 0", "screen stays 2"},
    {"W11-copy-reverse-held", "copy want=2", "copy 2"},
    {"W12-release", "release", "ordinal 0"},
    {"W13-copy-reverse-released", "copy want=0", "copy 0"},
    {"W14-play", "speed 0.5;play", "PLAYING at 0.5x"},
    {"W15-copy-playing", "copy keep-held", "copy while playing"},
    {"W16-release", "release", "playing to the end"},
    {"W17-pause-at-end", "pause", "final picture"},
    {"W18-copy-final", "copy want=2", "copy the final picture"},
};

@interface PictureView : NSView
@end
@implementation PictureView
- (BOOL)isFlipped { return YES; }
- (BOOL)isOpaque { return YES; }
@end

@interface AppDelegate : NSObject <NSApplicationDelegate>
@end

@implementation AppDelegate {
    NSWindow *_win;
    PictureView *_picture;
    NSTextField *_status;
    NSTimer *_timer;
    HxSession *_s, *_origin;
    HxPasteboard *_pb;
    HxResult _latched;
    int64_t _generation;
    NSString *_clipA, *_clipB, *_outDir;
    const Action *_script;
    int _count, _next;
    NSString *_actionId, *_request, *_expect, *_lastResult, *_lastClaim;
    uint64_t _shownSeq;
    FILE *_log, *_tsv, *_bg;
    bool _bgRunning;
    char _bgPrefix[96];
}

static void hx_log(void *ctx, const char *line) {
    AppDelegate *d = (__bridge AppDelegate *)ctx;
    [d logLine:[NSString stringWithUTF8String:line]];
}

- (void)logLine:(NSString *)s {
    if (!_log) return;
    NSDateFormatter *f = [NSDateFormatter new];
    f.dateFormat = @"HH:mm:ss.SSS";
    fprintf(_log, "%s %s\n", [f stringFromDate:[NSDate date]].UTF8String, s.UTF8String);
    fflush(_log);
}

- (void)applicationDidFinishLaunching:(NSNotification *)note {
    NSDictionary *env = NSProcessInfo.processInfo.environment;
    _clipA = env[@"MKV_SPIKE_CLIP_A"]; _clipB = env[@"MKV_SPIKE_CLIP_B"];
    NSString *which = env[@"MKV_SPIKE_SCRIPT"];
    if ([which isEqualToString:@"A"]) { _script = kScriptA; _count = sizeof kScriptA / sizeof kScriptA[0]; }
    else if ([which isEqualToString:@"B"]) { _script = kScriptB; _count = sizeof kScriptB / sizeof kScriptB[0]; }
    _outDir = [[NSHomeDirectory() stringByAppendingPathComponent:@"mkv-spike-3.1"] stringByAppendingPathComponent:which ?: @"x"];
    [[NSFileManager defaultManager] createDirectoryAtPath:_outDir withIntermediateDirectories:YES attributes:nil error:nil];
    _log = fopen([_outDir stringByAppendingPathComponent:@"harness.log"].fileSystemRepresentation, "a");
    _tsv = fopen([_outDir stringByAppendingPathComponent:@"actions.tsv"].fileSystemRepresentation, "a");
    _bg = fopen([_outDir stringByAppendingPathComponent:@"background.tsv"].fileSystemRepresentation, "a");
    fprintf(_tsv, "action\tkind\twant\texpect\tstatus\terror\tbarrier_was_held\tpresent_seq\tpresent_seq_after\tresolved\tkey_gen\tkey_stream\tkey_ordinal\tkey_pts\ttb\tordinal_source\tread_ordinal\tread_pts\twidth\theight\tpeak_cache\tpb_before\tpb_after\tdisk\tscreen\tpasteboard\tms_total\tms_read\ttag\tframe_id\tcore\trequest\treason\n");
    if (!_clipA.length || !_clipB.length || !_script) { [self fatal:@"set MKV_SPIKE_CLIP_A, MKV_SPIKE_CLIP_B (absolute) and MKV_SPIKE_SCRIPT (A or B)"]; return; }
    hx_trace_start(1000);
    _pb = hx_pasteboard_named(NULL);   // the general pasteboard of THIS login (the Atlas helper)
    [self logLine:[NSString stringWithFormat:@"=== launch script=%@ pid=%d general pasteboard change count %ld", which, getpid(), hx_pasteboard_change_count(_pb)]];

    NSRect content = NSMakeRect(0, 0, 760, 240 + 40 + 310);
    _win = [[NSWindow alloc] initWithContentRect:content styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable
                                         backing:NSBackingStoreBuffered defer:NO];
    _win.title = @"MKV spike harness";
    __weak AppDelegate *weak = self;
    [NSEvent addLocalMonitorForEventsMatchingMask:NSEventMaskKeyDown handler:^NSEvent *(NSEvent *e) {
        if ([e.charactersIgnoringModifiers isEqualToString:@"n"] && !(e.modifierFlags & (NSEventModifierFlagCommand | NSEventModifierFlagControl))) {
            [weak advance];
            return nil;
        }
        return e;
    }];
    NSView *root = _win.contentView;
    _picture = [[PictureView alloc] initWithFrame:NSMakeRect(20, 310 + 20, 320, 240)];
    _picture.wantsLayer = YES;
    _picture.layer.magnificationFilter = kCAFilterNearest;
    _picture.layer.minificationFilter = kCAFilterNearest;
    _picture.layer.contentsGravity = kCAGravityResize;
    _picture.layer.backgroundColor = NSColor.blackColor.CGColor;
    [root addSubview:_picture];
    _status = [NSTextField wrappingLabelWithString:@""];
    _status.frame = NSMakeRect(20, 10, content.size.width - 40, 300);
    _status.font = [NSFont monospacedSystemFontOfSize:11 weight:NSFontWeightRegular];
    _status.accessibilityLabel = @"spike-status";
    _status.accessibilityIdentifier = @"spike-status";
    [root addSubview:_status];
    [_win center];
    [_win makeKeyAndOrderFront:nil];
    [NSApp activateIgnoringOtherApps:YES];
    _timer = [NSTimer scheduledTimerWithTimeInterval:0.004 target:self selector:@selector(tick) userInfo:nil repeats:YES];
    _actionId = @"(none yet)"; _request = @"-"; _expect = @"press n"; _lastResult = @"-";
    [self refreshStatus:YES];
}

- (void)fatal:(NSString *)msg {
    [self logLine:[@"FATAL " stringByAppendingString:msg]];
    NSAlert *a = [NSAlert new];
    a.messageText = @"MKV spike harness cannot continue";
    a.informativeText = msg;
    [a runModal];
    [NSApp terminate:nil];
}

- (NSString *)clip:(NSString *)which { return [which isEqualToString:@"A"] ? _clipA : _clipB; }

- (void)openClip:(NSString *)path defer:(BOOL)defer replace:(BOOL)replace {
    if (_s) {
        if (hx_request_pending(_s)) { hx_retire_player(_s); if (_origin) hx_close(_origin); _origin = _s; }
        else hx_close(_s);
        _s = NULL;
    }
    char err[400] = "";
    _s = hx_open(path.fileSystemRepresentation, ++_generation, defer ? MKVP_OPEN_DEFER_INDEX : 0, hx_log, (__bridge void *)self, err, sizeof err);
    if (!_s) { [self fatal:[NSString stringWithFormat:@"open failed: %s", err]]; return; }
    fprintf(_tsv, "#open\tgen=%lld\t%s\t%s\tstream=%d\tindex=%s\n", (long long)_generation, replace ? "replace" : "open",
            path.fileSystemRepresentation, mkvp_stream_index(hx_player(_s)), defer ? "suspended" : "built");
    fflush(_tsv);
    _shownSeq = 0;
}

- (void)row:(const char *)kind want:(const char *)want expect:(const char *)expect result:(const HxResult *)r {
    const MKVKey *k = &r->ident.key;
    char fl[80]; mkvp_tag_flags_str(r->ident.tag_flags, fl, sizeof fl);
    fprintf(_tsv, "%s\t%s\t%s\t%s\t%s\t%s\t%d\t%llu\t%llu\t%d\t%lld\t%d\t%lld\t%lld\t%d/%d\t%s\t%lld\t%lld\t%d\t%d\t%zu\t%ld\t%ld\t%s\t-\t-\t%.2f\t%.2f\t%s\t%llu\t%s\t%s\t%s\n",
            r->action, kind, want, expect, hx_status_name(r->status), r->error[0] ? r->error : "-", r->barrier_was_held,
            (unsigned long long)r->present_seq, (unsigned long long)r->present_seq_after, r->ident.resolved,
            (long long)k->generation, k->stream_index, (long long)k->ordinal, (long long)k->pts, k->tb_num, k->tb_den,
            r->ordinal_source[0] ? r->ordinal_source : "-", (long long)r->rkey.ordinal, (long long)r->rkey.pts, r->width,
            r->height, r->peak_cache_bytes, r->pb_count_before, r->pb_count_after, r->disk_path[0] ? r->disk_path : "-",
            r->ms_total, r->ms_read, fl, (unsigned long long)r->ident.frame_id,
            r->ident.core_pause == 0 ? "playing" : r->ident.core_pause == 1 ? "paused" : "unknown", _request.UTF8String,
            r->ident.resolved ? "-" : r->ident.reason);
    fflush(_tsv);
    _lastResult = [NSString stringWithFormat:@"%s %s: %s key ordinal %lld pts %lld (%s) -> read ordinal %lld %dx%d | pasteboard %ld->%ld | %s",
                   kind, r->action, hx_status_name(r->status), (long long)k->ordinal, (long long)k->pts,
                   r->ordinal_source[0] ? r->ordinal_source : "-", (long long)r->rkey.ordinal, r->width, r->height,
                   r->pb_count_before, r->pb_count_after, r->error[0] ? r->error : (r->disk_path[0] ? "saved" : "-")];
}

- (void)advance {
    if (_next >= _count) {
        if (hx_trace_active()) {   // direct-file evidence of the visible run: fd trace and loaded images
            hx_trace_stop([_outDir stringByAppendingPathComponent:@"trace.tsv"].fileSystemRepresentation);
            hx_dump_loaded_images([_outDir stringByAppendingPathComponent:@"images.txt"].fileSystemRepresentation);
            _lastResult = @"trace.tsv and images.txt written";
        }
        _actionId = @"(script finished)"; [self refreshStatus:YES]; return;
    }
    const Action *a = &_script[_next++];
    _actionId = [NSString stringWithFormat:@"%s [%d/%d]", a->id, _next, _count];
    _request = [NSString stringWithUTF8String:a->steps];
    _expect = [NSString stringWithUTF8String:a->expect];
    [self logLine:[NSString stringWithFormat:@"ACTION %@ steps=\"%s\"", _actionId, a->steps]];
    for (NSString *step in [_request componentsSeparatedByString:@";"]) {
        NSMutableArray *t = [[step componentsSeparatedByString:@" "] mutableCopy];
        NSString *cmd = t[0];
        NSString *arg = t.count > 1 ? t[1] : @"";
        MKVPlayer *p = _s ? hx_player(_s) : NULL;
        const char *want = "-", *expect = "OK"; bool keep = false;
        for (NSString *o in t) {
            if ([o hasPrefix:@"want="]) want = [o substringFromIndex:5].UTF8String;
            else if ([o hasPrefix:@"expect="]) expect = [o substringFromIndex:7].UTF8String;
            else if ([o isEqualToString:@"keep-held"]) keep = true;
        }
        if ([cmd isEqualToString:@"open"] || [cmd isEqualToString:@"open-defer"]) [self openClip:[self clip:arg] defer:[cmd isEqualToString:@"open-defer"] replace:NO];
        else if ([cmd isEqualToString:@"replace"]) [self openClip:[self clip:arg] defer:NO replace:YES];
        else if (!p) continue;
        else if ([cmd isEqualToString:@"seek"]) mkvp_seek_clip_ms(p, arg.doubleValue);
        else if ([cmd isEqualToString:@"step"]) mkvp_step(p, arg.intValue >= 0 ? 1 : -1);
        else if ([cmd isEqualToString:@"hold"]) mkvp_set_hold(p, true);
        else if ([cmd isEqualToString:@"release"]) mkvp_set_hold(p, false);
        else if ([cmd isEqualToString:@"play"]) mkvp_set_pause(p, false);
        else if ([cmd isEqualToString:@"pause"]) mkvp_set_pause(p, true);
        else if ([cmd isEqualToString:@"speed"]) mkvp_set_speed(p, arg.doubleValue);
        else if ([cmd isEqualToString:@"index"]) mkvp_build_index(p);
        else if ([cmd isEqualToString:@"copy"]) {
            HxResult r;
            hx_copy_save(_s, a->id, _outDir.fileSystemRepresentation, _pb, NULL, keep, &r);
            [self row:"copy" want:want expect:expect result:&r];
        } else if ([cmd isEqualToString:@"request-begin"]) {
            hx_request_begin(_s, a->id, [arg isEqualToString:@"closed"], &_latched);
            [self row:"request-begin" want:"-" expect:"OK" result:&_latched];
        } else if ([cmd isEqualToString:@"request-open-gate"]) {
            hx_request_open_gate(_origin ? _origin : _s);
        } else if ([cmd isEqualToString:@"request-finish"]) {
            HxResult r;
            hx_request_finish(_origin ? _origin : _s, _s, _outDir.fileSystemRepresentation, _pb, &r);
            snprintf(r.action, sizeof r.action, "%s", a->id);
            [self row:"request-finish" want:"-" expect:expect result:&r];
        } else if ([cmd isEqualToString:@"stale-key"]) {
            RdStatus st = _origin ? hx_submit_key_to(_origin, _s, &_latched) : RD_ERR_BAD_ARG;
            HxResult r = _latched;
            snprintf(r.action, sizeof r.action, "%s", a->id);
            r.status = st == RD_OK ? HX_OK : HX_ERR_READ;
            snprintf(r.error, sizeof r.error, "new-generation reader answered %s to the old generation's key", rd_status_name(st));
            r.disk_path[0] = 0;
            [self row:"stale-key" want:"-" expect:"ERR_READ" result:&r];
            if (_origin) { hx_close(_origin); _origin = NULL; }
        } else if ([cmd isEqualToString:@"bg-read"]) {
            int64_t ords[32]; int n = 0;
            for (NSString *o in [arg componentsSeparatedByString:@","]) if (n < 32) ords[n++] = o.longLongValue;
            MKVIdentity before; mkvp_identify(p, &before);
            fprintf(_bg, "bg-start\tpresent_seq=%llu\tkey_ordinal=%lld\n", (unsigned long long)mkvp_present_seq(p), (long long)before.key.ordinal);
            snprintf(_bgPrefix, sizeof _bgPrefix, "%s", a->id);
            hx_background_start(_s, ords, n, _outDir.fileSystemRepresentation, _bgPrefix);
            _bgRunning = true;
            _lastResult = @"background reads running";
        }
    }
    [self refreshStatus:YES];
    [[NSString stringWithFormat:@"%d\n", _next] writeToFile:[_outDir stringByAppendingPathComponent:@"step"] atomically:YES
                                                    encoding:NSUTF8StringEncoding error:nil];
}

- (void)tick {
    // File trigger (task 3.1): `n` or the appearance of <out>/advance runs the next action. The trigger lets the Atlas
    // driver advance the script with `atlas run -- touch` when keyboard input to the helper is unavailable. The app
    // writes the number of the last action it ran to <out>/step.
    static int polls;
    if (++polls % 12 == 0) {
        NSString *trig = [_outDir stringByAppendingPathComponent:@"advance"];
        if ([[NSFileManager defaultManager] fileExistsAtPath:trig]) {
            [[NSFileManager defaultManager] removeItemAtPath:trig error:nil];
            [self logLine:@"TRIGGER advance file"];
            [self advance];
        }
    }
    if (!_s) return;
    MKVPlayer *p = hx_player(_s);
    mkvp_pump(p);
    if (mkvp_fatal(p)) { [self fatal:[NSString stringWithUTF8String:mkvp_fatal(p)]]; return; }
    if (_bgRunning && hx_background_done(_s)) {
        char summary[8192];
        int fails = hx_background_join(_s, summary, sizeof summary);
        MKVIdentity after; mkvp_identify(p, &after);
        fprintf(_bg, "%sbg-end\tpresent_seq=%llu\tkey_ordinal=%lld\tfailed=%d\n", summary, (unsigned long long)mkvp_present_seq(p),
                (long long)after.key.ordinal, fails);
        fflush(_bg);
        _bgRunning = false;
        _lastResult = [NSString stringWithFormat:@"background reads done: %d failed; screen key ordinal %lld", fails, (long long)after.key.ordinal];
        [self refreshStatus:YES];
    }
    uint64_t seq = mkvp_present_seq(p);
    if (seq != _shownSeq) {
        _shownSeq = seq;
        int w, h;
        const uint8_t *px = mkvp_surface(p, &w, &h);
        CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
        NSData *data = [NSData dataWithBytes:px length:(NSUInteger)w * h * 4];
        CGDataProviderRef prov = CGDataProviderCreateWithCFData((__bridge CFDataRef)data);
        CGImageRef img = CGImageCreate(w, h, 8, 32, (size_t)w * 4, cs, kCGBitmapByteOrderDefault | kCGImageAlphaNoneSkipLast,
                                       prov, NULL, false, kCGRenderingIntentDefault);
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        _picture.layer.contents = (__bridge id)img;
        [self refreshStatus:YES];
        [_status displayIfNeeded];
        [CATransaction commit];
        CGImageRelease(img); CGDataProviderRelease(prov); CGColorSpaceRelease(cs);
        return;
    }
    [self refreshStatus:NO];
}

- (void)refreshStatus:(BOOL)force {
    if (!_status) return;
    MKVPlayer *p = _s ? hx_player(_s) : NULL;
    MKVIdentity id_ = {0};
    if (p) mkvp_identify(p, &id_);
    NSString *key = id_.resolved
        ? [NSString stringWithFormat:@"gen=%lld stream=%d ordinal=%@ pts=%lld/%d/%d", (long long)id_.key.generation, id_.key.stream_index,
           id_.key.ordinal == MKVP_ORDINAL_PENDING ? @"PENDING(index suspended)" : [NSString stringWithFormat:@"%lld", (long long)id_.key.ordinal],
           (long long)id_.key.pts, id_.key.tb_num, id_.key.tb_den]
        : [NSString stringWithFormat:@"UNRESOLVED (%s)", id_.reason];
    char fl[80]; mkvp_tag_flags_str(id_.tag_flags, fl, sizeof fl);
    NSString *barrier = p && mkvp_is_held(p) ? @"HELD" : @"released";
    NSString *claim = [NSString stringWithFormat:@"%@|%@|%llu|%@|%@", key, barrier, (unsigned long long)id_.present_seq, _lastResult, _actionId];
    if (!force && [claim isEqualToString:_lastClaim]) return;
    _lastClaim = claim;
    _status.stringValue = [NSString stringWithFormat:
        @"action: %@\nsteps: %@\nscreen key: %@\ndrawn-frame tag: frame_id=%llu %s core %@\nbarrier: %@ | presentation #%llu | request pending: %@\n"
        @"script expects: %@\nlast result: %@\npicture crop (content points, top-left): x=20 y=20 w=320 h=240 | out: %@",
        _actionId, _request, key, (unsigned long long)id_.frame_id, fl,
        id_.core_pause == 0 ? @"PLAYING" : id_.core_pause == 1 ? @"paused" : @"?", barrier, (unsigned long long)id_.present_seq,
        (_origin && hx_request_pending(_origin)) || (_s && hx_request_pending(_s)) ? @"YES" : @"no", _expect, _lastResult, _outDir];
}

- (BOOL)applicationShouldTerminateAfterLastWindowClosed:(NSApplication *)app { return YES; }
- (void)applicationWillTerminate:(NSNotification *)n {
    [self logLine:@"=== quit"];
    if (_origin) hx_close(_origin);
    if (_s) hx_close(_s);
    if (_pb) hx_pasteboard_release(_pb);
    if (_tsv) fclose(_tsv);
    if (_bg) fclose(_bg);
}
@end

int main(int argc, const char *argv[]) {
    (void)argc; (void)argv;
    @autoreleasepool {
        NSApplication *app = [NSApplication sharedApplication];
        [app setActivationPolicy:NSApplicationActivationPolicyRegular];
        AppDelegate *d = [AppDelegate new];
        app.delegate = d;
        NSMenu *menubar = [NSMenu new];
        NSMenuItem *item = [NSMenuItem new];
        [menubar addItem:item];
        NSMenu *appMenu = [NSMenu new];
        [appMenu addItemWithTitle:@"Quit" action:@selector(terminate:) keyEquivalent:@"q"];
        item.submenu = appMenu;
        app.mainMenu = menubar;
        [app run];
    }
    return 0;
}
