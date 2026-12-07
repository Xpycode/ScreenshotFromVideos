// Task 3.1 native comparison: first-picture and seek latency of the equivalent native movie through AVFoundation,
// measured the same way as the MKV path in hx-cli (open -> first picture available to the host; seek request ->
// first picture of the new position available). Also times AVAssetImageGenerator's exact single-picture read, the
// native counterpart of the FFmpeg reader's Copy read. Records only; no thresholds.
//
// Usage: native-bench MOVIE REPEATS SEEK_MS[,SEEK_MS...]
#import <AVFoundation/AVFoundation.h>
#import <CoreMedia/CoreMedia.h>
#import <CoreVideo/CoreVideo.h>
#import <QuartzCore/QuartzCore.h>
#include <time.h>

static double now_ms(void) { struct timespec t; clock_gettime(CLOCK_MONOTONIC, &t); return t.tv_sec * 1e3 + t.tv_nsec / 1e6; }
static void spin(void) { [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.0005]]; }

// Poll the video output until it hands out a pixel buffer; returns its display time in ms, or -1 on timeout.
static double wait_buffer(AVPlayer *player, AVPlayerItemVideoOutput *out, double t0, double timeout_ms, double *t_got) {
    while (now_ms() - t0 < timeout_ms) {
        CMTime it = player.currentItem.currentTime;
        if ([out hasNewPixelBufferForItemTime:it]) {
            CMTime disp = kCMTimeInvalid;
            CVPixelBufferRef pb = [out copyPixelBufferForItemTime:it itemTimeForDisplay:&disp];
            if (pb) {
                *t_got = now_ms() - t0;
                CVPixelBufferRelease(pb);
                return CMTIME_IS_VALID(disp) ? CMTimeGetSeconds(disp) * 1000.0 : -2;
            }
        }
        spin();
    }
    *t_got = -1;
    return -1;
}

int main(int argc, const char **argv) {
    @autoreleasepool {
        if (argc != 4) { fprintf(stderr, "usage: native-bench MOVIE REPEATS SEEK_MS[,..]\n"); return 2; }
        NSURL *url = [NSURL fileURLWithPath:[NSString stringWithUTF8String:argv[1]]];
        int reps = atoi(argv[2]);
        NSArray<NSString *> *seeks = [[NSString stringWithUTF8String:argv[3]] componentsSeparatedByString:@","];
        NSDictionary *attrs = @{(id)kCVPixelBufferPixelFormatTypeKey: @(kCVPixelFormatType_32BGRA)};
        for (int r = 0; r < reps; r++) {
            double t0 = now_ms();
            AVURLAsset *asset = [AVURLAsset URLAssetWithURL:url options:@{AVURLAssetPreferPreciseDurationAndTimingKey: @YES}];
            AVPlayerItem *item = [AVPlayerItem playerItemWithAsset:asset];
            AVPlayerItemVideoOutput *out = [[AVPlayerItemVideoOutput alloc] initWithPixelBufferAttributes:attrs];
            [item addOutput:out];
            AVPlayer *player = [AVPlayer playerWithPlayerItem:item];
            player.automaticallyWaitsToMinimizeStalling = NO;
            double got = -1;
            double disp = wait_buffer(player, out, t0, 5000, &got);
            const char *how = "paused-preroll";
            if (got < 0) {   // no preroll picture: ask for time zero explicitly
                [player seekToTime:kCMTimeZero toleranceBefore:kCMTimeZero toleranceAfter:kCMTimeZero];
                disp = wait_buffer(player, out, t0, 8000, &got);
                how = "after-explicit-seek-0";
            }
            printf("first-picture\trep=%d\tnative-avplayer\t%s\tfirst_picture_ms=%.2f\tdisplay_pts_ms=%.1f\t%s\n", r, argv[1], got, disp, how);
            if (r == reps - 1) {
                for (NSString *s in seeks) {
                    double target = s.doubleValue;
                    for (int k = 0; k < 3 && [out hasNewPixelBufferForItemTime:player.currentItem.currentTime]; k++) {
                        CVPixelBufferRef pb = [out copyPixelBufferForItemTime:player.currentItem.currentTime itemTimeForDisplay:NULL];
                        if (pb) CVPixelBufferRelease(pb);
                    }
                    __block double done = -1;
                    double ts = now_ms();
                    [player seekToTime:CMTimeMake((int64_t)llround(target), 1000) toleranceBefore:kCMTimeZero toleranceAfter:kCMTimeZero
                     completionHandler:^(BOOL finished) { done = finished ? now_ms() - ts : -2; }];
                    double g2 = -1;
                    double d2 = wait_buffer(player, out, ts, 5000, &g2);
                    while (done < 0 && done != -2 && now_ms() - ts < 5000) spin();
                    printf("seek\tnative-avplayer\ttarget_ms=%.0f\tseek_to_new_picture_ms=%.2f\tseek_completion_ms=%.2f\tdisplay_pts_ms=%.1f\n", target, g2, done, d2);
                }
            }
            [player pause];
            [item removeOutput:out];
        }
        // Exact single-picture reads (the native Copy path).
        AVURLAsset *asset = [AVURLAsset URLAssetWithURL:url options:@{AVURLAssetPreferPreciseDurationAndTimingKey: @YES}];
        AVAssetImageGenerator *gen = [AVAssetImageGenerator assetImageGeneratorWithAsset:asset];
        gen.requestedTimeToleranceBefore = kCMTimeZero;
        gen.requestedTimeToleranceAfter = kCMTimeZero;
        gen.appliesPreferredTrackTransform = YES;
        for (NSString *s in seeks) {
            double target = s.doubleValue;
            dispatch_semaphore_t sem = dispatch_semaphore_create(0);
            __block double ms = -1; __block size_t w = 0, h = 0; __block double actual = -1;
            double ts = now_ms();
            [gen generateCGImageAsynchronouslyForTime:CMTimeMake((int64_t)llround(target), 1000)
                                    completionHandler:^(CGImageRef img, CMTime at, NSError *err) {
                ms = now_ms() - ts;
                if (img) { w = CGImageGetWidth(img); h = CGImageGetHeight(img); actual = CMTimeGetSeconds(at) * 1000.0; }
                dispatch_semaphore_signal(sem);
            }];
            dispatch_semaphore_wait(sem, DISPATCH_TIME_FOREVER);
            printf("read\tnative-imagegenerator\ttarget_ms=%.0f\tms=%.2f\tsize=%zux%zu\tactual_ms=%.1f\n", target, ms, w, h, actual);
        }
    }
    return 0;
}
