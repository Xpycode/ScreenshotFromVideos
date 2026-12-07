//
//  OrdinalSelection.swift
//  ScreenshotFromVideos
//
//  Exact frame selection over a MediaFrameIndex, for MKV Interval and Manual export.
//  All arithmetic is integer (Int128) on PTS ticks and rational seconds: no 600-tick clock,
//  no nominal frame rate, no floating-point stride and no millisecond deduplication.
//

import Foundation

/// The pictures one export writes, in output order, with distinct positions for naming.
struct OrdinalSelection: Sendable {
    struct Entry: Hashable, Sendable {
        /// Zero-based output position, distinct within the selection even when a picture repeats.
        let position: Int
        /// The indexed picture to write (ordinal always set).
        let frame: MediaFrame
        /// Seconds mode only: the exact clip-clock instant this entry samples.
        let sampleTime: MediaRational?
    }

    let entries: [Entry]
    /// Manual only: keys that name no unique picture of the index (stale, other track, ambiguous).
    /// Report them instead of guessing.
    let unresolved: [MediaFrame]

    var count: Int { entries.count }
    var frames: [MediaFrame] { entries.map(\.frame) }

    // MARK: Every N frames

    /// Number of entries for every `step` frames; nil when step < 1. O(1).
    static func count(everyFrames step: Int, in index: MediaFrameIndex) -> Int? {
        guard step > 0 else { return nil }
        return index.count == 0 ? 0 : (index.count - 1) / step + 1
    }

    /// Ordinals 0, N, 2N… below the frame count; nil when step < 1.
    static func everyFrames(_ step: Int, in index: MediaFrameIndex) -> OrdinalSelection? {
        guard let count = count(everyFrames: step, in: index) else { return nil }
        let entries = (0..<count).map { Entry(position: $0, frame: index.frames[$0 * step], sampleTime: nil) }
        return OrdinalSelection(entries: entries, unresolved: [])
    }

    // MARK: Every N seconds

    /// Number of entries for every `interval` seconds; nil when the interval is not positive or
    /// the result is not representable. O(1), and always equal to `everySeconds(…)?.count`.
    static func count(everySeconds interval: MediaRational, in index: MediaFrameIndex) -> Int? {
        guard let plan = SecondsPlan(interval: interval, index: index) else { return nil }
        return Int(exactly: plan.total - plan.firstSample)
    }

    /// Samples the clip clock at 0, N, 2N… seconds, excluding the duration endpoint, and resolves
    /// each instant to the picture held then (the last picture with PTS <= t). Instants in the
    /// leading gap are skipped. A picture held across several instants repeats, each with its own
    /// position. The clip clock is the source PTS (`rebase-start-time=no`), so the gap counts.
    static func everySeconds(_ interval: MediaRational, in index: MediaFrameIndex) -> OrdinalSelection? {
        guard let plan = SecondsPlan(interval: interval, index: index),
              let count = Int(exactly: plan.total - plan.firstSample) else { return nil }
        var entries: [Entry] = []
        entries.reserveCapacity(count)
        var held = 0
        var sample = plan.firstSample
        while sample < plan.total {
            let instant = sample * plan.stride
            while held + 1 < index.count, plan.scaled(index.frames[held + 1].pts) <= instant { held += 1 }
            // total·numerator fits Int64 (checked by the plan), so the instant is exact.
            let time = MediaRational(numerator: Int64(sample) * interval.numerator, denominator: interval.denominator)
            entries.append(Entry(position: entries.count, frame: index.frames[held], sampleTime: time))
            sample += 1
        }
        return OrdinalSelection(entries: entries, unresolved: [])
    }

    /// Integer form of the comparison pts·a/b <= k·n/d  ⇔  pts·a·d <= k·(n·b), with time base a/b
    /// and interval n/d. pts·a fits Int64 (validated by MediaFrame), so every term is below 2^127.
    private struct SecondsPlan {
        let multiplier: Int128   // d
        let numerator: Int128    // a
        let stride: Int128       // n·b: one interval on the scaled axis
        let firstSample: Int128  // first k past the leading gap
        let total: Int128        // first k at or after the endpoint

        init?(interval: MediaRational, index: MediaFrameIndex) {
            guard interval.numerator > 0 else { return nil }
            multiplier = Int128(interval.denominator)
            numerator = Int128(index.timeBase.numerator)
            stride = Int128(interval.numerator) * Int128(index.timeBase.denominator)
            guard let first = index.frames.first else {
                firstSample = 0
                total = 0
                return
            }
            let end = Int128(index.displayEnd) * numerator * multiplier
            let start = Int128(first.pts) * numerator * multiplier
            total = end > 0 ? (end + stride - 1) / stride : 0
            firstSample = min(total, start > 0 ? (start + stride - 1) / stride : 0)
            // Each sample instant k·n/d must be an exact Int64 fraction.
            guard total == 0 || Int64(exactly: (total - 1) * Int128(interval.numerator)) != nil else { return nil }
        }

        func scaled(_ pts: Int64) -> Int128 { Int128(pts) * numerator * multiplier }
    }

    // MARK: Manual

    /// Resolves each queued key against the index, drops duplicates (same picture), and orders
    /// the result by ordinal. Equal-PTS pictures stay distinct; ambiguous or stale keys go to `unresolved`.
    static func manual(_ frames: [MediaFrame], in index: MediaFrameIndex) -> OrdinalSelection {
        var ordinals = Set<Int>()
        var unresolved: [MediaFrame] = []
        for frame in frames {
            if let ordinal = index.resolve(frame)?.ordinal {
                ordinals.insert(ordinal)
            } else if !unresolved.contains(frame) {
                unresolved.append(frame)
            }
        }
        let entries = ordinals.sorted().enumerated().map {
            Entry(position: $0.offset, frame: index.frames[$0.element], sampleTime: nil)
        }
        return OrdinalSelection(entries: entries, unresolved: unresolved)
    }
}
