// Visible test app for the direct-MKV spike (tasks 2.1, 2.4): one window, one libmpv-rendered picture drawn 1:1,
// an accessibility-readable status field, and a scripted action list advanced with the `n` key.
//
// Environment:
//   MKV_SPIKE_CLIP    absolute path of the MKV to open (required)
//   MKV_SPIKE_SCRIPT  "A" (Fixture A actions) or "B" (Fixture B actions) (required)
//   MKV_SPIKE_AUDIO   "yes" enables the audio track (ao=null); MKV_SPIKE_HWDEC e.g. "videotoolbox-copy"
// Output: appends every action and every change of the reported key to $HOME/mkv-spike-player.log
//
// Picture/status coherence (task 2.4): the reported key is the drawn-frame tag of the render call whose pixels
// are on the picture layer. Both the layer contents and the status text are replaced in ONE main-thread pass,
// inside one explicit CATransaction with actions disabled, and the text field is drawn into its layer inside that
// transaction (displayIfNeeded). The window server therefore receives the new picture and the new status in the
// same commit; there is no frame in which one is new and the other old, and no cross-fade of the picture.
#import <Cocoa/Cocoa.h>
#import <QuartzCore/QuartzCore.h>

#include "mkv_player.h"

typedef struct {
    const char *id;
    const char *steps;   // ';'-separated primitives: open | seek MS | step +1/-1 | hold | release | play | pause | speed X
    const char *expect;  // what the README script says the surface should show (not used by the adapter)
} Action;

static const Action kScriptA[] = {
    {"A01-open", "open", "ordinal 0 (pts 0): first picture, new clip generation"},
    {"A02-held-entry", "seek 400", "ordinal 12 (pts 400): the 2 s held picture"},
    {"A03-seek-inside-hold", "seek 2399", "ordinal 13 (pts 2400): mpv's exact seek shows the first picture at or after the target, not the held one"},
    {"A04-step-forward", "step +1", "ordinal 14 (pts 2433)"},
    {"A05-step-back", "step -1", "ordinal 13 (pts 2400)"},
    {"A06-held-from-after", "step -1", "ordinal 12 (pts 400): the held picture reached from the other side"},
    {"A07-barrier-A-to-B-held", "hold;seek 2400", "surface keeps ordinal 12; report ordinal 12 (ordinal 13 is decoded and held). Wait 1 s, screenshot, copy/export now"},
    {"A08-barrier-A-to-B-released", "release", "surface and report ordinal 13"},
    {"A09-barrier-B-to-A-held", "hold;seek 400", "surface keeps ordinal 13; report ordinal 13 (ordinal 12 decoded and held)"},
    {"A10-barrier-B-to-A-released", "release", "surface and report ordinal 12"},
    {"A11-final-delayed", "seek 2900", "ordinal 29 (pts 2900): last picture, delayed by reordering"},
    {"A12-step-past-end", "step +1", "still ordinal 29"},
    {"A13-seek-first", "seek 0", "ordinal 0"},
    {"A14-overlap-first-request-held", "hold;seek 400", "surface keeps ordinal 0; report ordinal 0. Wait 1 s before the next n"},
    {"A15-overlap-second-request-held", "seek 2433", "surface keeps ordinal 0; report ordinal 0 (a second seek while the first picture is held)"},
    {"A16-overlap-released", "release", "surface and report ordinal 14 (pts 2433): the last request wins, the held first request is never shown"},
    {"A17-seek-first-again", "seek 0", "ordinal 0"},
    {"A18-play-slow", "speed 0.1;play", "PLAYING at 0.1x: ordinals 0..11 change every 0.33 s for 3.7 s, then ordinal 12 stays 20 s (to 24 s). Key = marker of each picture. Screenshot during playback"},
    {"A19-pause-after-play", "pause", "paused: key must equal the marker on the surface (ordinal 12 if paused 4 to 24 s after A18)"},
    {"A20-play-slow-after-hold", "seek 2400;play", "PLAYING at 0.1x from ordinal 13: 13..29 change every 0.33 s for about 5.3 s, then the last picture (29) stays. Screenshot within 5 s"},
    {"A21-pause-at-end", "pause", "paused at the final picture: ordinal 29, pts 2900 (wait at least 6 s after A20)"},
};

static const Action kScriptB[] = {
    {"B01-open", "open", "ordinal 0 of the default track (marker track 3), pts 500, clip 500 ms; new clip generation"},
    {"B02-clip-zero-in-gap", "seek 0", "clip zero lies in the 500 ms leading gap: ordinal 0, pts 500"},
    {"B03-gap-end", "seek 499", "ordinal 0, pts 500"},
    {"B04-second-picture", "seek 1000", "ordinal 1, pts 1000"},
    {"B05-seek-inside-hold", "seek 2999", "ordinal 2, pts 3000 (mpv's exact seek shows the first picture at or after the target)"},
    {"B06-third-picture", "seek 3000", "ordinal 2, pts 3000"},
    {"B07-last-held", "seek 3999", "ordinal 2 (last picture, display end 4000 ms)"},
    {"B08-seek-second", "seek 1000", "ordinal 1, pts 1000"},
    {"B09-barrier-held", "hold;seek 3000", "surface keeps ordinal 1; report ordinal 1 (ordinal 2 decoded and held). Wait 1 s, screenshot, copy/export now"},
    {"B10-barrier-released", "release", "surface and report ordinal 2"},
    {"B11-barrier-reverse-held", "hold;seek 0", "surface keeps ordinal 2; report ordinal 2"},
    {"B12-barrier-reverse-released", "release", "surface and report ordinal 0 (pts 500)"},
    {"B13-play-slow", "seek 500;speed 0.5;play", "PLAYING at 0.5x: ordinal 0 for 1 s, ordinal 1 for 4 s (1 to 5 s), ordinal 2 from 5 s on (final picture)"},
    {"B14-pause-at-end", "pause", "paused at the final picture: ordinal 2, pts 3000 (wait at least 8 s after B13; with MKV_SPIKE_AUDIO=yes too)"},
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
    MKVPlayer *_player;
    int64_t _generation;
    NSString *_clip;
    const Action *_script;
    int _count;
    int _next;
    NSString *_actionId;
    NSString *_request;
    NSString *_expect;
    uint64_t _shownSeq;
    NSString *_lastClaim;
    FILE *_log;
    int _w, _h;
}

static void adapter_log(void *ctx, const char *line) {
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
    NSString *logPath = [NSHomeDirectory() stringByAppendingPathComponent:@"mkv-spike-player.log"];
    _log = fopen(logPath.fileSystemRepresentation, "a");
    _clip = NSProcessInfo.processInfo.environment[@"MKV_SPIKE_CLIP"];
    NSString *which = NSProcessInfo.processInfo.environment[@"MKV_SPIKE_SCRIPT"];
    if (!_clip.length || !which.length) { [self fatal:@"set MKV_SPIKE_CLIP (absolute path) and MKV_SPIKE_SCRIPT (A or B)"]; return; }
    if ([which isEqualToString:@"A"]) { _script = kScriptA; _count = sizeof kScriptA / sizeof kScriptA[0]; }
    else if ([which isEqualToString:@"B"]) { _script = kScriptB; _count = sizeof kScriptB / sizeof kScriptB[0]; }
    else { [self fatal:@"MKV_SPIKE_SCRIPT must be A or B"]; return; }
    [self logLine:[NSString stringWithFormat:@"=== launch clip=%@ script=%@ pid=%d", _clip, which, getpid()]];

    // Open once to learn the picture size, then lay out the window around it.
    if (![self openClip]) return;

    NSRect content = NSMakeRect(0, 0, MAX(_w + 40, 760), _h + 40 + 310);
    _win = [[NSWindow alloc] initWithContentRect:content
                                           styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable
                                             backing:NSBackingStoreBuffered defer:NO];
    _win.title = @"MKV spike player";
    __weak AppDelegate *weak = self;
    // A local monitor sees the key whichever view is first responder.
    [NSEvent addLocalMonitorForEventsMatchingMask:NSEventMaskKeyDown handler:^NSEvent *(NSEvent *e) {
        if ([e.charactersIgnoringModifiers isEqualToString:@"n"] && !(e.modifierFlags & (NSEventModifierFlagCommand | NSEventModifierFlagControl))) {
            [weak advance];
            return nil;
        }
        return e;
    }];
    NSView *root = _win.contentView;
    _picture = [[PictureView alloc] initWithFrame:NSMakeRect(20, 310 + 20, _w, _h)];  // top-left of the content view
    _picture.wantsLayer = YES;
    _picture.layer.magnificationFilter = kCAFilterNearest;
    _picture.layer.minificationFilter = kCAFilterNearest;
    _picture.layer.contentsGravity = kCAGravityResize;
    _picture.layer.backgroundColor = NSColor.blackColor.CGColor;
    [root addSubview:_picture];
    _status = [NSTextField wrappingLabelWithString:@""];
    _status.frame = NSMakeRect(20, 10, content.size.width - 40, 300);
    _status.font = [NSFont monospacedSystemFontOfSize:12 weight:NSFontWeightRegular];
    _status.selectable = YES;
    _status.accessibilityLabel = @"spike-status";
    _status.accessibilityIdentifier = @"spike-status";
    [root addSubview:_status];
    [_win center];
    [_win makeKeyAndOrderFront:nil];
    [NSApp activateIgnoringOtherApps:YES];

    _timer = [NSTimer scheduledTimerWithTimeInterval:0.004 target:self selector:@selector(tick) userInfo:nil repeats:YES];
    [[NSRunLoop currentRunLoop] addTimer:_timer forMode:NSEventTrackingRunLoopMode];
    _actionId = @"(none yet)"; _request = @"-"; _expect = @"press n to run the first action";
    [self refreshStatus:YES];
}

- (void)fatal:(NSString *)msg {
    [self logLine:[@"FATAL " stringByAppendingString:msg]];
    NSAlert *a = [NSAlert new];
    a.messageText = @"MKV spike player cannot start";
    a.informativeText = msg;
    [a runModal];
    [NSApp terminate:nil];
}

- (BOOL)openClip {
    if (_player) { mkvp_close(_player); _player = NULL; }
    char err[300] = "";
    _player = mkvp_open(_clip.fileSystemRepresentation, ++_generation, adapter_log, (__bridge void *)self, err, sizeof err);
    if (!_player) { [self fatal:[NSString stringWithFormat:@"open failed: %s", err]]; return NO; }
    _w = mkvp_width(_player); _h = mkvp_height(_player);
    _shownSeq = 0; _lastClaim = @"";
    return YES;
}

- (void)advance {
    if (_next >= _count) { _actionId = @"(script finished)"; _request = @"-"; _expect = @"-"; [self refreshStatus:YES]; return; }
    const Action *a = &_script[_next++];
    _actionId = [NSString stringWithFormat:@"%s [%d/%d]", a->id, _next, _count];
    _request = [NSString stringWithUTF8String:a->steps];
    _expect = [NSString stringWithUTF8String:a->expect];
    [self logLine:[NSString stringWithFormat:@"ACTION %@ steps=\"%s\" script-expects=\"%s\"", _actionId, a->steps, a->expect]];
    for (NSString *step in [_request componentsSeparatedByString:@";"]) {
        NSArray *t = [step componentsSeparatedByString:@" "];
        NSString *cmd = t[0];
        double arg = t.count > 1 ? [t[1] doubleValue] : 0;
        if ([cmd isEqualToString:@"open"]) {
            if ([self openClip]) { mkvp_set_pause(_player, true); }
        } else if ([cmd isEqualToString:@"seek"]) mkvp_seek_clip_ms(_player, arg);
        else if ([cmd isEqualToString:@"step"]) mkvp_step(_player, arg >= 0 ? 1 : -1);
        else if ([cmd isEqualToString:@"hold"]) mkvp_set_hold(_player, true);
        else if ([cmd isEqualToString:@"release"]) mkvp_set_hold(_player, false);
        else if ([cmd isEqualToString:@"play"]) mkvp_set_pause(_player, false);
        else if ([cmd isEqualToString:@"pause"]) mkvp_set_pause(_player, true);
        else if ([cmd isEqualToString:@"speed"]) mkvp_set_speed(_player, arg);
    }
    [self refreshStatus:YES];
}

- (void)tick {
    if (!_player) return;
    mkvp_pump(_player);
    if (mkvp_fatal(_player)) {
        const char *f = mkvp_fatal(_player);
        mkvp_close(_player); _player = NULL;
        [self fatal:[NSString stringWithUTF8String:f]];
        return;
    }
    uint64_t seq = mkvp_present_seq(_player);
    if (seq != _shownSeq) {
        _shownSeq = seq;
        int w, h;
        const uint8_t *px = mkvp_surface(_player, &w, &h);
        CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
        NSData *data = [NSData dataWithBytes:px length:(NSUInteger)w * h * 4];
        CGDataProviderRef prov = CGDataProviderCreateWithCFData((__bridge CFDataRef)data);
        CGImageRef img = CGImageCreate(w, h, 8, 32, (size_t)w * 4, cs, kCGBitmapByteOrderDefault | kCGImageAlphaNoneSkipLast,
                                       prov, NULL, false, kCGRenderingIntentDefault);
        // One transaction: picture of presentation #seq and the status naming presentation #seq's tag.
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
    if (!_player || !_status) return;
    MKVIdentity id_;
    mkvp_identify(_player, &id_);
    NSString *key;
    if (id_.resolved) {
        key = [NSString stringWithFormat:@"gen=%lld track(stream)=%d ordinal=%lld pts=%lld/%d/%d clip=%lld ms",
               (long long)id_.key.generation, id_.key.stream_index, (long long)id_.key.ordinal, (long long)id_.key.pts,
               id_.key.tb_num, id_.key.tb_den, (long long)llround(id_.key.clip_us / 1000.0)];
    } else {
        key = [NSString stringWithFormat:@"UNRESOLVED (%s)", id_.reason];
    }
    char fl[80];
    mkvp_tag_flags_str(id_.tag_flags, fl, sizeof fl);
    NSString *tag = [NSString stringWithFormat:@"frame_id=%llu %s pts=%.6f s | core %@ when drawn",
                     (unsigned long long)id_.frame_id, fl, id_.tag_pts,
                     id_.core_pause == 0 ? @"PLAYING" : id_.core_pause == 1 ? @"paused" : @"?"];
    NSString *barrier = mkvp_is_held(_player) ? @"HELD (render calls suppressed)" : @"released";
    NSString *claim = [NSString stringWithFormat:@"%@|%@|%llu|%@", key, barrier, (unsigned long long)id_.present_seq, tag];
    if (!force && [claim isEqualToString:_lastClaim]) return;
    BOOL changed = ![claim isEqualToString:_lastClaim];
    _lastClaim = claim;
    NSScreen *screen = _win.screen ?: NSScreen.mainScreen;
    CGFloat scale = _win.backingScaleFactor ?: screen.backingScaleFactor;
    NSRect pr = [_picture convertRect:_picture.bounds toView:_win.contentView];  // content coords, bottom-left origin
    NSRect content = _win.contentView.bounds;
    CGFloat top = content.size.height - NSMaxY(pr);                 // distance from the content top edge
    NSString *text = [NSString stringWithFormat:
        @"action: %@\nrequest: %@\nreported key: %@\ndrawn-frame tag: %@\nbarrier: %@\npresentation: #%llu (%@)\n"
        @"script expects: %@\n"
        @"picture crop (window content, points, origin top-left): x=%.0f y=%.0f w=%d h=%d | backing scale %.0f -> pixels x=%.0f y=%.0f w=%.0f h=%.0f\n"
        @"clip: %@ | verified stream %d, mpv track %d, mpv auto choice matched=%d",
        _actionId, _request, key, tag, barrier, (unsigned long long)id_.present_seq,
        id_.presented_new_frame ? @"new picture" : @"same picture", _expect, pr.origin.x, top, _w, _h, scale,
        pr.origin.x * scale, top * scale, _w * scale, _h * scale, _clip, mkvp_stream_index(_player),
        mkvp_mpv_track_id(_player), mkvp_mpv_auto_choice_matched(_player)];
    _status.stringValue = text;
    if (changed) [self logLine:[NSString stringWithFormat:@"STATUS action=%@ key=%@ tag=[%@] barrier=%@ present#%llu detail=%s", _actionId, key,
                                 tag, barrier, (unsigned long long)id_.present_seq, id_.detail]];
}

- (BOOL)applicationShouldTerminateAfterLastWindowClosed:(NSApplication *)app { return YES; }
- (void)applicationWillTerminate:(NSNotification *)n {
    [self logLine:@"=== quit"];
    if (_player) mkvp_close(_player);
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
