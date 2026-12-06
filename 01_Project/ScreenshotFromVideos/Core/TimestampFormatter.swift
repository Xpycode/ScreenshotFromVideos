//
//  TimestampFormatter.swift
//  ScreenshotFromVideos
//
//  Formats CMTime as a human-readable timestamp for the overlay.
//

import Foundation
import CoreMedia

enum TimestampFormatter {
    /// Formats as "MM:SS.mmm" — or "HH:MM:SS.mmm" when the clip is ≥ 1 hour.
    static func string(from time: CMTime) -> String {
        let total = CMTimeGetSeconds(time)
        guard let whole = nonnegativeInt(total.rounded(.down)) else { return "00:00.000" }
        return timestamp(whole: whole, millis: Int((total - floor(total)) * 1000))
    }

    /// Keep exact millisecond boundaries from the indexed presentation clock. Converting
    /// via Double's fractional part would format some exact values one millisecond early.
    static func sourceString(from time: CMTime) -> String {
        let ticks = time.convertScale(1_000, method: .roundTowardZero)
        guard ticks.isNumeric, ticks.value >= 0 else { return "00:00.000" }
        return timestamp(whole: Int(ticks.value / 1_000), millis: Int(ticks.value % 1_000))
    }

    private static func timestamp(whole: Int, millis: Int) -> String {
        let hours = whole / 3600
        let minutes = (whole % 3600) / 60
        let seconds = whole % 60
        if hours > 0 {
            return String(format: "%02ld:%02ld:%02ld.%03ld", hours, minutes, seconds, millis)
        }
        return String(format: "%02ld:%02ld.%03ld", minutes, seconds, millis)
    }

    /// Nominal non-drop timecode for rates >= 1. Sub-1-FPS clips use elapsed
    /// whole seconds with FF = 00; their absolute frame number remains separate.
    static func timecode(from time: CMTime, fps: Float) -> String {
        let total = CMTimeGetSeconds(time)
        guard let whole = nonnegativeInt(total.rounded(.down)),
              fps.isFinite, fps > 0 else { return "00:00:00:00" }
        let seconds: Int
        let frames: Int
        if fps < 1 {
            seconds = whole
            frames = 0
        } else {
            guard let f = nonnegativeInt(Double(fps.rounded())), f > 0,
                  let totalFrames = nonnegativeInt((total * Double(fps)).rounded()) else {
                return "00:00:00:00"
            }
            frames = totalFrames % f
            // Divide first rather than forming f*60 or f*3600, which can overflow.
            seconds = totalFrames / f
        }
        return String(format: "%02ld:%02ld:%02ld:%02ld",
                      seconds / 3600, (seconds / 60) % 60, seconds % 60, frames)
    }

    /// Absolute frame index from the start of the clip (0-based), rounded to the
    /// nearest frame so it matches the frame a sample-accurate seek lands on.
    static func frameNumber(from time: CMTime, fps: Float) -> Int {
        let total = CMTimeGetSeconds(time)
        guard nonnegativeInt(total.rounded(.down)) != nil,
              fps.isFinite, fps > 0 else { return 0 }
        return nonnegativeInt((total * Double(fps)).rounded()) ?? 0
    }

    /// Double(Int.max) rounds up on 64-bit hosts, so use exact conversion after
    /// rounding rather than an inclusive comparison against that unsafe bound.
    private static func nonnegativeInt(_ value: Double) -> Int? {
        guard value.isFinite, value >= 0 else { return nil }
        return Int(exactly: value)
    }
}
