//
//  AVFrameSource.swift
//  ScreenshotFromVideos
//
//  The native (AVFoundation) clip reader behind `FrameSource`, for MOV and MP4. It wraps the
//  paths the app already uses, so native output does not change:
//  - `index` is `SourceFrameIndex.build` (compressed timestamps in display order);
//  - `image(for:maxSize:)` is the exact-time AVAssetImageGenerator read used by previews and Copy;
//  - `images(for:maxSize:)` is `FrameExtractor.SequentialReader`, the range export's forward pass.
//  Keys are the index's CMTimes bridged by `MediaFrame(presentationTime:)`. The track is always the
//  first video track (`videoTrackPosition`), as everywhere else in the native app.
//

import AVFoundation
import CoreGraphics
import Foundation
import Synchronization

final class AVFrameSource: FrameSource {
    /// Native keys name the first video track, the one every native reader and the player use.
    static let videoTrackPosition = 0

    let sourceURL: URL
    let generation: UUID
    let metadata: MediaMetadata
    private let state = Mutex(State())

    private struct State {
        var closed = false
        var index: (native: SourceFrameIndex, media: MediaFrameIndex)?
    }

    private init(sourceURL: URL, generation: UUID, metadata: MediaMetadata) {
        self.sourceURL = sourceURL
        self.generation = generation
        self.metadata = metadata
    }

    /// Loads the track facts. Throws `SourceFrameIndex.ReadError.noVideoTrack` without a video track.
    static func open(_ url: URL, generation: UUID) async throws -> AVFrameSource {
        try Task.checkCancellation()
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        let tracks = try await asset.loadTracks(withMediaType: .video)
        guard tracks.indices.contains(videoTrackPosition) else { throw SourceFrameIndex.ReadError.noVideoTrack }
        let track = tracks[videoTrackPosition]
        let (naturalSize, transform, rate, timescale, formats) = try await track.load(
            .naturalSize, .preferredTransform, .nominalFrameRate, .naturalTimeScale, .formatDescriptions)
        let duration = try await asset.load(.duration)
        let hasAudio = try await !asset.loadTracks(withMediaType: .audio).isEmpty
        guard let timeBase = MediaTimeBase(numerator: 1, denominator: timescale) else {
            throw SourceFrameIndex.ReadError.incomplete
        }
        let size = naturalSize.applying(transform)
        let metadata = MediaMetadata(
            codecName: formats.first.map { codecName(CMFormatDescriptionGetMediaSubType($0)) } ?? "unknown",
            streamIndex: videoTrackPosition, timeBase: timeBase,
            displayWidth: Int(abs(size.width)), displayHeight: Int(abs(size.height)),
            duration: duration.isNumeric ? duration : nil,
            // The sequential reader's rule (zero means unknown); export names fall back to 30.
            nominalFrameRate: rate > 0 ? Double(rate) : nil,
            hasAudio: hasAudio)
        return AVFrameSource(sourceURL: url, generation: generation, metadata: metadata)
    }

    // MARK: Index

    func index(progress: @escaping @Sendable (Double) -> Void) async throws -> MediaFrameIndex {
        try await indexes(progress: progress).media
    }

    /// The same index in the native shape (range planning, the strip and scene scan use it today).
    func sourceIndex(progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws -> SourceFrameIndex {
        try await indexes(progress: progress).native
    }

    private func indexes(progress: @escaping @Sendable (Double) -> Void)
        async throws -> (native: SourceFrameIndex, media: MediaFrameIndex) {
        if let cached = try state.withLock({ state throws -> (native: SourceFrameIndex, media: MediaFrameIndex)? in
            guard !state.closed else { throw MediaReadError.closed }
            return state.index
        }) {
            progress(1)
            return cached
        }
        let native = try await SourceFrameIndex.build(for: sourceURL, progress: progress)
        guard let media = Self.mediaIndex(of: native, generation: generation, streamIndex: metadata.streamIndex) else {
            throw SourceFrameIndex.ReadError.incomplete
        }
        let built = try state.withLock { state throws -> (native: SourceFrameIndex, media: MediaFrameIndex) in
            guard !state.closed else { throw MediaReadError.closed }
            if state.index == nil { state.index = (native, media) }
            return state.index!
        }
        progress(1)
        return built
    }

    /// Native index → neutral index. The time base is the sample times' own timescale (normally the
    /// track's), so every key equals `MediaFrame(presentationTime:)` of the native frame. Mixed
    /// timescales use their least common multiple. The end is the movie duration rounded up onto
    /// that grid, at least one tick after the last picture. nil if a time cannot be represented.
    static func mediaIndex(of index: SourceFrameIndex, generation: UUID, streamIndex: Int) -> MediaFrameIndex? {
        var scale: Int64 = 1
        for timescale in Set(index.frames.map(\.presentationTime.timescale)) {
            guard timescale > 0 else { return nil }
            scale = scale / gcd(scale, Int64(timescale)) * Int64(timescale)
            guard scale <= Int64(Int32.max) else { return nil }
        }
        guard let timeBase = MediaTimeBase(numerator: 1, denominator: Int32(scale)) else { return nil }
        var timestamps: [Int64] = []
        timestamps.reserveCapacity(index.frames.count)
        for frame in index.frames {
            guard let ticks = timeBase.ticks(exactly: frame.presentationTime) else { return nil }
            timestamps.append(ticks)
        }
        var end = (timestamps.last ?? -1) + 1
        let duration = index.duration
        if duration.isNumeric, duration.timescale > 0, duration.epoch == 0 {
            let dividend = Int128(duration.value) * Int128(scale)
            let divisor = Int128(duration.timescale)
            let ceiling = dividend >= 0 ? (dividend + divisor - 1) / divisor : dividend / divisor
            if let ticks = Int64(exactly: ceiling) { end = max(end, ticks) }
        }
        return MediaFrameIndex(generation: generation, streamIndex: streamIndex, timeBase: timeBase,
                               presentationTimestamps: timestamps, displayEnd: end)
    }

    // MARK: Reads

    func image(for frame: MediaFrame, maxSize: CGSize?) async throws -> CGImage {
        try check(frame)
        let box = GeneratorBox(FrameExtractor.makeGenerator(for: AVURLAsset(url: sourceURL)))
        if let maxSize { box.generator.maximumSize = maxSize }
        let time = frame.presentationTime
        let result = try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await box.generator.image(at: time)
        } onCancel: {
            box.generator.cancelAllCGImageGeneration()
        }
        try Task.checkCancellation()
        // The generator snaps to a nearby sample; a neighbour must never stand in for the key.
        guard result.actualTime == time else { throw MediaReadError.keyMismatch(frame) }
        try checkOpen()
        return result.image
    }

    func images(for frames: [MediaFrame], maxSize: CGSize?) -> AsyncThrowingStream<DecodedMediaFrame, any Error> {
        let pass = ForwardPass(source: self, frames: frames, maxSize: maxSize)
        return AsyncThrowingStream(unfolding: { try await pass.next() })
    }

    func close() {
        state.withLock { $0.closed = true }
    }

    /// Refuses closed sources, other generations and tracks, and (once indexed) keys whose ordinal and
    /// time disagree with the index. Times compare numerically, like every native CMTime.
    func validate(_ frame: MediaFrame) throws {
        try check(frame)
    }

    private func check(_ frame: MediaFrame) throws {
        let index = try state.withLock { state throws -> MediaFrameIndex? in
            guard !state.closed else { throw MediaReadError.closed }
            return state.index?.media
        }
        guard frame.generation == generation else { throw MediaReadError.staleGeneration }
        guard frame.streamIndex == metadata.streamIndex else { throw MediaReadError.wrongTrack }
        guard let index, let ordinal = frame.ordinal else { return }
        guard index.frames.indices.contains(ordinal) else { throw MediaReadError.ordinalOutOfRange(ordinal) }
        guard index.frames[ordinal].presentationTime == frame.presentationTime else {
            throw MediaReadError.keyMismatch(frame)
        }
    }

    fileprivate func checkOpen() throws {
        if state.withLock({ $0.closed }) { throw MediaReadError.closed }
    }

    // MARK: Helpers

    /// Scales down (never up) to fit `size`, keeping the aspect ratio.
    static func scaled(_ image: CGImage, toFit size: CGSize) -> CGImage {
        guard size.width > 0, size.height > 0 else { return image }
        let scale = min(size.width / CGFloat(image.width), size.height / CGFloat(image.height))
        guard scale < 1 else { return image }
        let width = max(1, Int((CGFloat(image.width) * scale).rounded()))
        let height = max(1, Int((CGFloat(image.height) * scale).rounded()))
        let space = image.colorSpace.flatMap { $0.model == .rgb ? $0 : nil }
            ?? CGColorSpace(name: CGColorSpace.sRGB)!
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: space, bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return image }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage() ?? image
    }

    private static func codecName(_ subtype: FourCharCode) -> String {
        switch subtype {
        case kCMVideoCodecType_H264: "h264"
        case kCMVideoCodecType_HEVC, kCMVideoCodecType_HEVCWithAlpha: "hevc"
        default:
            String(bytes: [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: subtype >> $0) }, encoding: .macOSRoman)?
                .trimmingCharacters(in: .whitespaces) ?? "unknown"
        }
    }

    private static func gcd(_ a: Int64, _ b: Int64) -> Int64 {
        var (a, b) = (a, b)
        while b != 0 { (a, b) = (b, a % b) }
        return a
    }
}

/// Scene scan keeps AVFoundation's own 96 × 64 decoder scaling for native clips (identical scenes).
extension AVFrameSource: ReaderScaledSceneSource {}

/// The generator is used by one read and cancelled from its cancellation handler only.
private final class GeneratorBox: @unchecked Sendable {
    let generator: AVAssetImageGenerator
    init(_ generator: AVAssetImageGenerator) { self.generator = generator }
}

/// One `images(for:)` pass: a single sequential reader opened at the first key, as range export did.
/// The stream pulls one picture per `next()`, so decoding never runs ahead of the consumer. Its
/// state is touched only by that serial consumer; the reader closes at the end, on any error, or
/// when the abandoned stream is released.
private final class ForwardPass: @unchecked Sendable {
    private let source: AVFrameSource
    private let frames: [MediaFrame]
    private let maxSize: CGSize?
    private var position = 0
    private var validated = false
    private var finished = false
    private var reader: FrameExtractor.SequentialReader?

    init(source: AVFrameSource, frames: [MediaFrame], maxSize: CGSize?) {
        self.source = source
        self.frames = frames
        self.maxSize = maxSize
    }

    deinit { reader?.close() }

    func next() async throws -> DecodedMediaFrame? {
        guard !finished, position < frames.count else {
            finish()
            return nil
        }
        do {
            if !validated {
                var previous: Int?
                for frame in frames {
                    try source.validate(frame)
                    guard let ordinal = frame.ordinal, previous.map({ ordinal > $0 }) ?? true else {
                        throw MediaReadError.outOfOrder
                    }
                    previous = ordinal
                }
                validated = true
            }
            try source.checkOpen()
            let frame = frames[position]
            if reader == nil {
                reader = try await FrameExtractor.SequentialReader(source: source.sourceURL,
                                                                   firstTime: frame.presentationTime)
            }
            let image = try autoreleasepool {
                let decoded = try reader!.image(for: SourceFrameIndex.Frame(ordinal: frame.ordinal!,
                                                                            presentationTime: frame.presentationTime))
                return maxSize.map { AVFrameSource.scaled(decoded, toFit: $0) } ?? decoded
            }
            position += 1
            if position == frames.count { finish() }
            return DecodedMediaFrame(frame: frame, image: image)
        } catch {
            finish()
            throw error
        }
    }

    private func finish() {
        finished = true
        reader?.close()
        reader = nil
    }
}
