//
//  MKVFrameSource.swift
//  ScreenshotFromVideos
//
//  An independent exact-frame reader of one opened MKV clip (direct-MKV task 2.1). Each
//  instance has its own FFmpeg demuxer and decoder, so thumbnails, scene scan, export and
//  Copy never move each other's read position or the player's. Keys are exact: generation,
//  verified stream, presentation ordinal and integer PTS in the track's time base. Nothing
//  here passes through the 600-tick clock, a nominal frame rate or millisecond rounding.
//

import CoreGraphics
import Foundation
import Synchronization

/// Validates frame keys against an MKV index, with a specific error for every refusal.
enum MKVKeyResolver {
    /// Cheap checks that need no index: generation, track and time base.
    static func checkIdentity(_ frame: MediaFrame, generation: UUID, streamIndex: Int,
                              timeBase: MediaTimeBase) throws(MediaReadError) {
        guard frame.generation == generation else { throw .staleGeneration }
        guard frame.streamIndex == streamIndex else { throw .wrongTrack }
        guard frame.timeBase == timeBase else { throw .keyMismatch(frame) }
    }

    /// The indexed picture a key names. A key with an ordinal must carry that picture's PTS; a
    /// pending key (no ordinal) must name exactly one picture by PTS.
    static func resolve(_ frame: MediaFrame, in index: MediaFrameIndex) throws(MediaReadError) -> MediaFrame {
        try checkIdentity(frame, generation: index.generation, streamIndex: index.streamIndex, timeBase: index.timeBase)
        if let ordinal = frame.ordinal {
            guard index.frames.indices.contains(ordinal) else { throw .ordinalOutOfRange(ordinal) }
            guard index.frames[ordinal].pts == frame.pts else { throw .keyMismatch(frame) }
            return index.frames[ordinal]
        }
        guard let first = index.frames.first, frame.pts >= first.pts else { throw .leadingGap }
        guard frame.pts < index.displayEnd else { throw .atOrAfterEnd }
        var low = 0
        var high = index.frames.count
        while low < high {
            let middle = low + (high - low) / 2
            if index.frames[middle].pts < frame.pts { low = middle + 1 } else { high = middle }
        }
        guard low < index.frames.count, index.frames[low].pts == frame.pts else { throw .keyMismatch(frame) }
        guard low + 1 == index.frames.count || index.frames[low + 1].pts != frame.pts else { throw .ambiguousKey(frame) }
        return index.frames[low]
    }

    /// The picture held at a clip-clock instant (source PTS seconds; the leading gap stays on the
    /// clock). Half-open: the duration endpoint is outside the clip.
    static func frame(at clipTime: MediaRational, in index: MediaFrameIndex) throws(MediaReadError) -> MediaFrame {
        guard clipTime < index.clipEnd else { throw .atOrAfterEnd }
        guard let frame = index.frame(at: clipTime) else { throw .leadingGap }
        return frame
    }
}

/// The finished index of one clip, shared by all of its readers (and the player via the clip).
final class MKVIndexStore: Sendable {
    struct Built: Sendable {
        let packets: MKVPacketIndex
        let frames: MediaFrameIndex
    }

    let generation: UUID
    let streamIndex: Int
    let timeBase: MediaTimeBase
    private let state = Mutex<Built?>(nil)

    init(generation: UUID, streamIndex: Int, timeBase: MediaTimeBase) {
        self.generation = generation
        self.streamIndex = streamIndex
        self.timeBase = timeBase
    }

    var completed: Built? { state.withLock { $0 } }

    /// Keeps the first index published (every reader of the clip scans the same packets).
    func publish(_ packets: MKVPacketIndex) throws -> Built {
        if let current = completed { return current }
        guard let frames = MediaFrameIndex(generation: generation, streamIndex: streamIndex, timeBase: timeBase,
                                           presentationTimestamps: packets.entries.map(\.pts),
                                           displayEnd: packets.report.displayEnd) else {
            throw MediaOpenError.unreadable("the video's timeline is inconsistent")
        }
        let built = Built(packets: packets, frames: frames)
        return state.withLock { current in
            if let current { return current }
            current = built
            return built
        }
    }
}

/// Position of one `images(for:maxSize:)` pass.
private final class MKVSequenceCursor: Sendable {
    private let state = Mutex<(plan: [MediaFrame]?, next: Int)>((nil, 0))

    var plan: [MediaFrame]? { state.withLock { $0.plan } }

    func start(_ plan: [MediaFrame]) { state.withLock { $0 = (plan, 0) } }

    func takeNext() -> MediaFrame? {
        state.withLock { cursor in
            guard let plan = cursor.plan, cursor.next < plan.count else { return nil }
            defer { cursor.next += 1 }
            return plan[cursor.next]
        }
    }
}

/// One independent reader of an opened MKV clip. Create through `MKVClip.makeFrameSource()`.
final class MKVFrameSource: FrameSource {
    let metadata: MediaMetadata
    let generation: UUID
    let identity: MKVTrackIdentity
    private let session: MKVReaderSession
    private let store: MKVIndexStore
    private let closeToken = MKVCancelToken()

    init(metadata: MediaMetadata, generation: UUID, identity: MKVTrackIdentity, session: MKVReaderSession,
         store: MKVIndexStore) {
        self.metadata = metadata
        self.generation = generation
        self.identity = identity
        self.session = session
        self.store = store
    }

    var isClosed: Bool { closeToken.isCancelled }

    // MARK: FrameSource

    /// The clip's presentation-order index. The first reader to need it scans the file's packets
    /// (no decoding); later readers adopt the finished index without scanning.
    func index(progress: @escaping @Sendable (Double) -> Void) async throws -> MediaFrameIndex {
        try checkOpen()
        try Task.checkCancellation()
        let session = self.session
        if let built = store.completed {
            if await !session.hasIndex {
                try await perform { _ in try await session.adopt(built.packets) }
            }
            progress(1)
            return built.frames
        }
        let packets = try await perform { token in try await session.buildIndex(token: token, progress: progress) }
        let built = try store.publish(packets)
        // Another reader may have published first; this reader's own scan must agree with it.
        if built.packets.report.displayEnd != packets.report.displayEnd
            || !built.frames.frames.map(\.pts).elementsEqual(packets.entries.lazy.map(\.pts)) {
            throw MediaOpenError.unreadable("the file changed while it was being indexed")
        }
        return built.frames
    }

    func image(for frame: MediaFrame, maxSize: CGSize?) async throws -> CGImage {
        try checkOpen()
        try MKVKeyResolver.checkIdentity(frame, generation: generation, streamIndex: identity.streamIndex,
                                         timeBase: metadata.timeBase)
        let index = try await index(progress: { _ in })
        let resolved = try MKVKeyResolver.resolve(frame, in: index)
        return try await decode(resolved, maxSize: maxSize, sequential: false)
    }

    /// Pull-driven: each `next()` decodes one picture, so at most one decoded image is in flight and
    /// a slow consumer never makes pictures pile up. Ending iteration stops decoding; cancelling the
    /// consuming task cancels the read in progress. All keys are validated before the first decode.
    func images(for frames: [MediaFrame], maxSize: CGSize?) -> AsyncThrowingStream<DecodedMediaFrame, any Error> {
        let cursor = MKVSequenceCursor()
        return AsyncThrowingStream(unfolding: { [self] in
            if cursor.plan == nil {
                try checkOpen()
                for frame in frames {
                    try MKVKeyResolver.checkIdentity(frame, generation: generation, streamIndex: identity.streamIndex,
                                                     timeBase: metadata.timeBase)
                }
                let index = try await index(progress: { _ in })
                let resolved = try frames.map { frame throws(MediaReadError) in try MKVKeyResolver.resolve(frame, in: index) }
                guard zip(resolved, resolved.dropFirst()).allSatisfy({ ($0.ordinal ?? 0) < ($1.ordinal ?? 0) }) else {
                    throw MediaReadError.outOfOrder
                }
                cursor.start(resolved)
            }
            guard let next = cursor.takeNext() else { return nil }
            let image = try await decode(next, maxSize: maxSize, sequential: true)
            return DecodedMediaFrame(frame: next, image: image)
        })
    }

    /// Stops reads in progress and releases the decoder and file handle in the background. Idempotent.
    func close() {
        closeToken.cancel()
        let session = self.session
        Task { await session.shutdown() }
    }

    // MARK: MKV additions

    /// Closes and returns once the decoder and file handle are released.
    func closeAndWait() async {
        closeToken.cancel()
        await session.shutdown()
    }

    /// The picture held at a clip-clock instant (source PTS), with `leadingGap` before the first
    /// picture and `atOrAfterEnd` at or after the duration endpoint.
    func frame(at clipTime: MediaRational) async throws -> MediaFrame {
        try MKVKeyResolver.frame(at: clipTime, in: try await index(progress: { _ in }))
    }

    /// How the index scan ended (nil before an index exists).
    var indexReport: MKVIndexReport? { store.completed?.packets.report }

    /// Decoded-picture memory: lifetime peak of this reader and its bound.
    func cacheStatistics() async -> MKVCacheStatistics { await session.cacheStatistics }

    // MARK: Private

    private func checkOpen() throws(MediaReadError) {
        if closeToken.isCancelled { throw .closed }
    }

    private func decode(_ frame: MediaFrame, maxSize: CGSize?, sequential: Bool) async throws -> CGImage {
        try checkOpen()
        guard let ordinal = frame.ordinal else { throw MediaReadError.keyMismatch(frame) }
        let session = self.session
        return try await perform { token in
            try await session.read(ordinal: ordinal, maxSize: maxSize, sequential: sequential, token: token)
        }
    }

    /// Runs one session call with a token that task cancellation and `close()` both trip.
    private func perform<T: Sendable>(_ body: @Sendable (MKVCancelToken) async throws -> T) async throws -> T {
        let token = MKVCancelToken(parent: closeToken)
        do {
            return try await withTaskCancellationHandler {
                try await body(token)
            } onCancel: {
                token.cancel()
            }
        } catch is CancellationError where closeToken.isCancelled {
            throw MediaReadError.closed
        }
    }
}
