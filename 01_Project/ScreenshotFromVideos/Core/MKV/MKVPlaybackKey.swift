//
//  MKVPlaybackKey.swift
//  ScreenshotFromVideos
//
//  Turns the drawn-frame tag of one render call into the frame key of the picture on screen
//  (direct-MKV task 2.2). The tag's PTS is put on the verified stream's tick grid; before the
//  reader's index arrives the key carries that PTS with a pending ordinal, afterwards the index
//  resolves the ordinal. Nothing else (seek targets, time-pos, render deadlines) is consulted.
//

import Foundation

enum MKVPlaybackKey {
    /// Why a presentation has no key.
    enum Unresolved: Error, Equatable, Sendable, CustomStringConvertible {
        /// The render call drew only the background (before the first picture).
        case noPicture
        /// The drawn picture carried no timestamp.
        case noTimestamp
        /// The tag's PTS is not within a quarter tick of the stream's time base.
        case offGrid(Double)
        /// The index has no picture with this PTS.
        case notInIndex(Int64)
        /// Several pictures share this PTS (equal-PTS tie); the tag cannot tell them apart.
        case equalPTSTie(Int64)

        var description: String {
            switch self {
            case .noPicture: "no picture: the render call drew only the background"
            case .noTimestamp: "the drawn picture has no timestamp"
            case .offGrid(let seconds): "drawn pts \(seconds) s is not on the stream's tick grid"
            case .notInIndex(let pts): "drawn pts \(pts) is not a picture of the verified stream"
            case .equalPTSTie(let pts): "equal-PTS tie: pictures with pts \(pts) cannot be told apart"
            }
        }
    }

    /// The integer PTS of a tag time in seconds (player timeline = container timeline with
    /// `rebase-start-time=no`), or nil when it is further than a quarter tick (or 20 µs) from the grid.
    static func ticks(seconds: Double, timeBase: MediaTimeBase) -> Int64? {
        guard seconds.isFinite else { return nil }
        let ticksPerSecond = Double(timeBase.denominator) / Double(timeBase.numerator)
        let exact = seconds * ticksPerSecond
        let rounded = exact.rounded()
        let tolerance = max(0.25, 20e-6 * ticksPerSecond)
        guard abs(exact - rounded) <= tolerance, let value = Int64(exactly: rounded) else { return nil }
        return value
    }

    /// The key of a drawn picture with integer PTS `pts`: pending (ordinal nil) without an index,
    /// otherwise the indexed picture with that PTS. Ties and absent PTS are refused.
    static func key(pts: Int64, generation: UUID, metadata: MediaMetadata,
                    index: MediaFrameIndex?) -> Result<MediaFrame, Unresolved> {
        guard let pending = MediaFrame(generation: generation, streamIndex: metadata.streamIndex, ordinal: nil,
                                       pts: pts, timeBase: metadata.timeBase) else { return .failure(.notInIndex(pts)) }
        guard let index else { return .success(pending) }
        if let resolved = index.resolve(pending) { return .success(resolved) }
        let shared = index.frames.lazy.filter { $0.pts == pts }.prefix(2).count
        return .failure(shared > 1 ? .equalPTSTie(pts) : .notInIndex(pts))
    }

    /// Seconds to pass to libmpv's exact seek so it shows exactly `frame`. libmpv's hr-seek shows
    /// the first picture whose PTS is at least 5 ms before the target; aiming 4.9 ms after the
    /// picture's own PTS skips an earlier picture up to 5 ms away and still includes this one.
    static func seekSeconds(for frame: MediaFrame) -> Double {
        frame.clipTime.seconds + 0.0049
    }
}
