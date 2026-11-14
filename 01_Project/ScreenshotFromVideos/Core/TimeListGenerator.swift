//
//  TimeListGenerator.swift
//  ScreenshotFromVideos
//
//  Resolves requests inside the half-open clip range, at pipeline precision.
//

import Foundation
import CoreMedia

enum TimeListGenerator {
    static let timescale: CMTimeScale = 600

    // Keep half-tick rounding thresholds and adjacent ordinals distinguishable.
    private static let exactTickLimit = 4_503_599_627_370_496.0

    private static func validDuration(_ duration: Double) -> Bool {
        duration.isFinite && duration > 0 && duration * Double(timescale) < exactTickLimit
    }

    /// Validate both the original request and its scale-600 representation. Manual
    /// callers keep the original time for labels and exact-CMTime queue deduplication.
    static func convertedManualTime(_ time: CMTime, duration: Double) -> CMTime? {
        guard validDuration(duration), time.isValid, time.isNumeric else { return nil }
        let seconds = CMTimeGetSeconds(time)
        guard seconds.isFinite, seconds >= 0, seconds < duration else { return nil }
        let converted = CMTimeConvertScale(time, timescale: timescale, method: .roundHalfAwayFromZero)
        guard converted.isNumeric, CMTimeGetSeconds(converted) < duration else { return nil }
        return converted
    }

    /// An interval is numerator / denominator seconds. Multiply the ordinal by
    /// numerator*600 before division, then round to the nearest tick (ties away
    /// from zero). This avoids repeated floating strides and truncating a value
    /// just below an exact frame boundary: 30fps produces precisely i*20 ticks.
    private struct Interval {
        let numerator: Double
        let denominator: Double
        func seconds(_ ordinal: Int) -> Double { Double(ordinal) * numerator / denominator }
        func ticks(_ ordinal: Int) -> Double {
            (Double(ordinal) * (numerator * Double(timescale)) / denominator).rounded(.toNearestOrAwayFromZero)
        }
        func accepts(_ ordinal: Int, duration: Double) -> Bool {
            seconds(ordinal) < duration && ticks(ordinal) / Double(timescale) < duration
        }
        func count(duration: Double) -> Int {
            // Both constraints are strict: original time < duration and rounded
            // ticks < duration*600. The last allowed integer tick determines the
            // rounding threshold. ceil(bound) counts nonnegative ordinals < bound.
            var lastTick = ceil(duration * Double(timescale)) - 1
            // Multiplying duration by 600 can round onto an integer even when
            // duration is just above/below it. Use the actual seconds comparison.
            if lastTick / Double(timescale) >= duration { lastTick -= 1 }
            if (lastTick + 1) / Double(timescale) < duration { lastTick += 1 }
            let bound = min(duration * denominator / numerator,
                            (lastTick + 0.5) * denominator / (numerator * Double(timescale)))
            guard bound.isFinite, bound > 0, bound < TimeListGenerator.exactTickLimit else { return 0 }
            var result = Int(ceil(bound))
            // Correct boundary roundoff against the same predicate generation uses.
            // Only adjacent ordinals can differ at Double precision in this range;
            // fixed checks keep preview O(1), even for very long clips.
            if result > 0 && !accepts(result - 1, duration: duration) { result -= 1 }
            if accepts(result, duration: duration) { result += 1 }
            return result
        }
    }

    private static func interval(for mode: ExtractionMode, fps: Float) -> Interval? {
        switch mode {
        case .interval(let seconds):
            guard seconds.isFinite, seconds > 0, (seconds * Double(timescale)).isFinite else { return nil }
            return Interval(numerator: seconds, denominator: 1)
        case .intervalFrames(let count):
            guard count > 0, fps.isFinite, fps > 0 else { return nil }
            return Interval(numerator: Double(count), denominator: Double(fps))
        case .timestamps: return nil
        }
    }

    static func times(for mode: ExtractionMode, duration: Double, fps: Float = 30) -> [CMTime] {
        guard validDuration(duration) else { return [] }
        if let interval = interval(for: mode, fps: fps) {
            return (0..<interval.count(duration: duration)).map {
                CMTime(value: Int64(interval.ticks($0)), timescale: timescale)
            }
        }
        guard case .timestamps(let list) = mode else { return [] }
        let sorted = list.filter { convertedManualTime($0, duration: duration) != nil }
            .sorted { CMTimeCompare($0, $1) < 0 }
        var result: [CMTime] = []
        var lastSeconds: Double?
        for time in sorted {
            let seconds = CMTimeGetSeconds(time)
            // Preserve the existing requested-time 1ms export deduplication.
            if let lastSeconds, abs(seconds - lastSeconds) < 0.001 { continue }
            if let converted = convertedManualTime(time, duration: duration) {
                result.append(converted)
                lastSeconds = seconds
            }
        }
        return result
    }

    /// O(1) for intervals; manual lists use the identical conversion/dedup path.
    static func count(for mode: ExtractionMode, duration: Double, fps: Float = 30) -> Int {
        guard validDuration(duration) else { return 0 }
        if let interval = interval(for: mode, fps: fps) { return interval.count(duration: duration) }
        guard case .timestamps = mode else { return 0 }
        return times(for: mode, duration: duration, fps: fps).count
    }
}
