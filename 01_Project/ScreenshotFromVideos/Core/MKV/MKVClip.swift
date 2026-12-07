//
//  MKVClip.swift
//  ScreenshotFromVideos
//
//  One opened MKV generation (direct-MKV task 2.1). It remembers the verified track and hands
//  out independent frame sources pinned to it, shares the finished frame index between them,
//  and refuses everything after close().
//

import Foundation
import Synchronization

final class MKVClip: MediaClip {
    let url: URL
    let generation: UUID
    let metadata: MediaMetadata
    /// The verified track and its orientation, pixel aspect and codec facts.
    let stream: MKVStreamInfo
    /// Bound on the decoded pictures one reader holds at once.
    let cacheLimitBytes: Int

    private let store: MKVIndexStore
    private let state = Mutex(State())

    private struct State {
        var closed = false
        var sources: [WeakSource] = []
        var players: [WeakPlayer] = []
    }

    private struct WeakSource {
        weak var source: MKVFrameSource?
    }

    private struct WeakPlayer {
        weak var player: MKVPlaybackController?
    }

    init(url: URL, generation: UUID, stream: MKVStreamInfo, cacheLimitBytes: Int) {
        self.url = url
        self.generation = generation
        self.stream = stream
        self.metadata = stream.metadata
        self.cacheLimitBytes = cacheLimitBytes
        store = MKVIndexStore(generation: generation, streamIndex: stream.track.streamIndex, timeBase: stream.timeBase)
    }

    var identity: MKVTrackIdentity { stream.track }

    var isClosed: Bool { state.withLock { $0.closed } }

    // MARK: MediaClip

    func makeFrameSource() async throws -> any FrameSource {
        try await makeMKVFrameSource()
    }

    /// The player for this generation, keyed by the drawn-frame tag. It shows pending keys until
    /// the clip's index is built (by any reader, or by a scan started here), then resolves ordinals.
    @MainActor func makePlaybackController() throws -> any PlaybackController {
        try makeMKVPlaybackController(attachIndex: true)
    }

    /// The player for this generation. With `attachIndex` it scans (or adopts) the clip's index
    /// itself; without it the caller passes the index through `setFrameIndex` (the app's view
    /// model, which scans once for the player and the strip).
    @MainActor func makeMKVPlaybackController(attachIndex: Bool) throws -> MKVPlaybackController {
        guard !isClosed else { throw MediaReadError.closed }
        let controller = try MKVPlaybackController(url: url, generation: generation, metadata: metadata)
        let registered = state.withLock { state -> Bool in
            guard !state.closed else { return false }
            state.players.removeAll { $0.player == nil }
            state.players.append(WeakPlayer(player: controller))
            return true
        }
        guard registered else {
            controller.close()
            throw MediaReadError.closed
        }
        if let index = completedIndex {
            controller.setFrameIndex(index)
        } else if attachIndex {
            // A failed or cancelled scan leaves the player on pending keys; the reader reports the error.
            Task { @MainActor [weak controller] in
                guard let index = try? await self.frameIndex(progress: { _ in }) else { return }
                controller?.setFrameIndex(index)
            }
        }
        return controller
    }

    /// Closes every reader and player made by this clip; later keys and reads are refused. Idempotent.
    func close() {
        let (sources, players) = closeRegistry()
        for source in sources { source.close() }
        if !players.isEmpty {
            Task { @MainActor in for player in players { player.player?.close() } }
        }
    }

    // MARK: MKV additions

    /// A new reader with its own demuxer and decoder, pinned to the verified track (stream index
    /// and header fingerprint). Throws `MediaReadError.closed` after `close()`, and
    /// `MediaOpenError.unreadable` if the file no longer has that track.
    func makeMKVFrameSource(cacheLimitBytes limit: Int? = nil) async throws -> MKVFrameSource {
        guard !isClosed else { throw MediaReadError.closed }
        let session = MKVReaderSession(label: "MKV reader \(generation.uuidString.prefix(8))")
        let opened = try await session.open(path: url.path(percentEncoded: false), expecting: identity,
                                            cacheLimit: limit ?? cacheLimitBytes)
        guard opened == stream else {
            await session.shutdown()
            throw MediaOpenError.unreadable("the file changed since it was opened")
        }
        let source = MKVFrameSource(metadata: metadata, generation: generation, identity: identity,
                                    session: session, store: store)
        let registered = state.withLock { state -> Bool in
            guard !state.closed else { return false }
            state.sources.removeAll { $0.source == nil }
            state.sources.append(WeakSource(source: source))
            return true
        }
        guard registered else {
            await source.closeAndWait()
            throw MediaReadError.closed
        }
        return source
    }

    /// The clip's frame index for the player and the strip: returned at once when any reader has
    /// built it, otherwise scanned by a temporary reader (with progress and cancellation).
    func frameIndex(progress: @escaping @Sendable (Double) -> Void) async throws -> MediaFrameIndex {
        if let built = store.completed {
            progress(1)
            return built.frames
        }
        let source = try await makeMKVFrameSource()
        do {
            let index = try await source.index(progress: progress)
            await source.closeAndWait()
            return index
        } catch {
            await source.closeAndWait()
            throw error
        }
    }

    /// The finished index, if any reader has built it.
    var completedIndex: MediaFrameIndex? { store.completed?.frames }

    /// How the index scan ended, including whether the file was cut short (nil before indexing).
    var indexReport: MKVIndexReport? { store.completed?.packets.report }

    /// Closes every reader and waits until their decoders and file handles are released.
    func closeAndWait() async {
        let (sources, players) = closeRegistry()
        for source in sources { await source.closeAndWait() }
        await MainActor.run { for player in players { player.player?.close() } }
    }

    private func closeRegistry() -> ([MKVFrameSource], [WeakPlayer]) {
        state.withLock { state in
            state.closed = true
            let sources = state.sources.compactMap(\.source)
            let players = state.players
            state.sources = []
            state.players = []
            return (sources, players)
        }
    }
}

extension MKVClip: IndexedMediaClip {
    var truncationReason: String? {
        guard let report = indexReport, report.truncated else { return nil }
        return report.truncationReason ?? "the file ends before its declared end"
    }

    @MainActor func makeIndexedPlaybackController() throws -> any IndexedPlaybackController {
        try makeMKVPlaybackController(attachIndex: false)
    }
}
