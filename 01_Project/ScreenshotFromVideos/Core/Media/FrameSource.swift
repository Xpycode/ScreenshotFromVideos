//
//  FrameSource.swift
//  ScreenshotFromVideos
//
//  An independent reader of one clip's pictures. Each consumer (thumbnails, scene scan,
//  export, Copy) owns its own instance, so background work never moves another reader's
//  position or the player's.
//

import CoreGraphics
import CoreMedia
import Foundation

/// Facts known right after opening, before any index exists.
struct MediaMetadata: Equatable, Sendable {
    /// Decoder name of the selected video track, e.g. "h264".
    let codecName: String
    /// Verified physical track used by every reader and the player.
    let streamIndex: Int
    /// The track's rational time base; every key of this clip uses it.
    let timeBase: MediaTimeBase
    /// Picture size after orientation and pixel aspect are applied.
    let displayWidth: Int
    let displayHeight: Int
    /// Container duration on the clip clock; an estimate until the index supplies `displayEnd`.
    let duration: CMTime?
    /// Display only. Never used for selection or keys.
    let nominalFrameRate: Double?
    /// Whether the clip has a playable audio track (a silent clip is still valid).
    let hasAudio: Bool
    /// Position of the track among the moving-picture tracks in file order, and its coded size.
    /// The MKV player matches libmpv's track by these (libmpv's `ff-index` is not FFmpeg's stream index).
    var videoPosition: Int?
    var codedWidth: Int?
    var codedHeight: Int?
}

/// Presentation-order index of the verified track. Ordinals are 0..<count, PTS never decreases,
/// and a picture lasts until the next distinct PTS (packet durations are not trusted).
struct MediaFrameIndex: Sendable {
    let generation: UUID
    let streamIndex: Int
    let timeBase: MediaTimeBase
    /// frames[i].ordinal == i.
    let frames: [MediaFrame]
    /// Exclusive end of the last picture, in `timeBase` ticks (the clip's duration endpoint).
    let displayEnd: Int64

    /// `presentationTimestamps` must already be in presentation order (stable for ties) and below
    /// `displayEnd`. nil when they decrease, the end is not after the last picture, or a time overflows.
    init?(generation: UUID, streamIndex: Int, timeBase: MediaTimeBase,
          presentationTimestamps: [Int64], displayEnd: Int64) {
        guard zip(presentationTimestamps, presentationTimestamps.dropFirst()).allSatisfy({ $0 <= $1 }),
              presentationTimestamps.last.map({ $0 < displayEnd }) ?? true,
              timeBase.seconds(ticks: displayEnd) != nil else { return nil }
        var frames: [MediaFrame] = []
        frames.reserveCapacity(presentationTimestamps.count)
        for (ordinal, pts) in presentationTimestamps.enumerated() {
            guard let frame = MediaFrame(generation: generation, streamIndex: streamIndex, ordinal: ordinal,
                                         pts: pts, timeBase: timeBase) else { return nil }
            frames.append(frame)
        }
        self.generation = generation
        self.streamIndex = streamIndex
        self.timeBase = timeBase
        self.frames = frames
        self.displayEnd = displayEnd
    }

    var count: Int { frames.count }

    /// The duration endpoint on the clip clock (exact; validated at init).
    var clipEnd: MediaRational { timeBase.seconds(ticks: displayEnd)! }

    /// The same endpoint as an exact CMTime.
    var displayEndTime: CMTime { timeBase.time(ticks: displayEnd)! }

    /// Exclusive end of the picture at `ordinal`: the next distinct PTS, or `displayEnd` for the last.
    /// An earlier member of an equal-PTS group ends where it starts (it is never held).
    func displayEnd(ofOrdinal ordinal: Int) -> Int64? {
        guard frames.indices.contains(ordinal) else { return nil }
        let pts = frames[ordinal].pts
        if ordinal + 1 < frames.count, frames[ordinal + 1].pts == pts { return pts }
        return frames[(ordinal + 1)...].first(where: { $0.pts > pts })?.pts ?? displayEnd
    }

    /// The picture held at a clip-clock instant: the last picture with PTS <= t (the last of an
    /// equal-PTS group). nil in the leading gap and at or after the endpoint (half-open clip).
    func frame(at clipTime: MediaRational) -> MediaFrame? {
        guard clipTime < clipEnd else { return nil }
        var low = 0
        var high = frames.count
        while low < high {
            let middle = low + (high - low) / 2
            if frames[middle].clipTime <= clipTime { low = middle + 1 } else { high = middle }
        }
        return low > 0 ? frames[low - 1] : nil
    }

    /// The indexed picture a key names, or nil when it belongs to another generation, track or
    /// time base, its ordinal and PTS disagree, or a pending key's PTS is absent or shared (ambiguous).
    func resolve(_ frame: MediaFrame) -> MediaFrame? {
        guard frame.generation == generation, frame.streamIndex == streamIndex,
              frame.timeBase == timeBase else { return nil }
        if let ordinal = frame.ordinal {
            guard frames.indices.contains(ordinal), frames[ordinal].pts == frame.pts else { return nil }
            return frames[ordinal]
        }
        var low = 0
        var high = frames.count
        while low < high {
            let middle = low + (high - low) / 2
            if frames[middle].pts < frame.pts { low = middle + 1 } else { high = middle }
        }
        guard low < frames.count, frames[low].pts == frame.pts,
              low + 1 == frames.count || frames[low + 1].pts != frame.pts else { return nil }
        return frames[low]
    }

    /// The same frames in the existing native shape, for range planning and the strip.
    var sourceFrames: [SourceFrameIndex.Frame] {
        frames.map { SourceFrameIndex.Frame(ordinal: $0.ordinal!, presentationTime: $0.presentationTime) }
    }
}

extension MediaFrame {
    /// The native index shape; nil while the ordinal is pending.
    var sourceFrame: SourceFrameIndex.Frame? {
        ordinal.map { SourceFrameIndex.Frame(ordinal: $0, presentationTime: presentationTime) }
    }

    /// Wraps a native index frame (its CMTime grid becomes the key's time base).
    init?(_ frame: SourceFrameIndex.Frame, generation: UUID, streamIndex: Int) {
        self.init(generation: generation, streamIndex: streamIndex, ordinal: frame.ordinal,
                  presentationTime: frame.presentationTime)
    }
}

/// One decoded picture together with the exact key it was read for.
struct DecodedMediaFrame: Sendable {
    let frame: MediaFrame
    /// Oriented, pixel-aspect corrected, and scaled to fit the requested size when one was given.
    let image: CGImage
}

/// Read failures shared by every backend. Cancellation surfaces as `CancellationError`.
enum MediaReadError: LocalizedError, Equatable, Sendable {
    case staleGeneration
    case wrongTrack
    case ordinalOutOfRange(Int)
    /// The key's ordinal and PTS do not name the same indexed picture.
    case keyMismatch(MediaFrame)
    /// The pending key's PTS is shared by several pictures, so it cannot name one.
    case ambiguousKey(MediaFrame)
    case leadingGap
    case atOrAfterEnd
    /// `images(for:)` requires strictly increasing ordinals.
    case outOfOrder
    case decodeFailed(String)
    case closed

    var errorDescription: String? {
        switch self {
        case .staleGeneration: "The frame belongs to a video that is no longer open."
        case .wrongTrack: "The frame belongs to a different video track."
        case .ordinalOutOfRange(let ordinal): "Frame \(ordinal) is outside the video."
        case .keyMismatch(let frame): "The frame key \(frame) does not match the video's index."
        case .ambiguousKey(let frame): "Several pictures share the timestamp of \(frame)."
        case .leadingGap: "No picture is shown before the video's first frame."
        case .atOrAfterEnd: "The time is at or after the end of the video."
        case .outOfOrder: "Frames must be read in presentation order."
        case .decodeFailed(let reason): "The frame could not be decoded: \(reason)"
        case .closed: "The video reader was closed."
        }
    }
}

/// An independent, Sendable reader with its own read position. Create one per consumer and
/// close it when done. Every method checks the key's generation and track before reading.
protocol FrameSource: AnyObject, Sendable {
    /// Clip facts available without an index.
    var metadata: MediaMetadata { get }

    /// Builds (or returns the already built) presentation-order index. Reports 0...1 progress;
    /// task cancellation stops the scan and throws `CancellationError`.
    func index(progress: @escaping @Sendable (Double) -> Void) async throws -> MediaFrameIndex

    /// Decodes exactly the picture the key names (resolving a pending ordinal by PTS), scaled to fit
    /// `maxSize` (nil = full resolution). Throws `MediaReadError` for stale, mismatched or gap keys.
    func image(for frame: MediaFrame, maxSize: CGSize?) async throws -> CGImage

    /// Decodes the given pictures in one forward pass, yielding them in order. Ordinals must
    /// strictly increase (export plans, or every frame for scene scan). Ending iteration cancels the work.
    func images(for frames: [MediaFrame], maxSize: CGSize?) -> AsyncThrowingStream<DecodedMediaFrame, any Error>

    /// Releases decoders and file handles; idempotent. Later calls throw `MediaReadError.closed`.
    func close()
}
