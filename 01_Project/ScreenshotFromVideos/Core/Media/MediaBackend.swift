//
//  MediaBackend.swift
//  ScreenshotFromVideos
//
//  Chooses and opens a clip. The native backend keeps the AVFoundation paths for MOV and
//  MP4; the MKV backend reads through FFmpeg and plays through libmpv. Both hand out the
//  same frame keys, readers and player protocol.
//

import Foundation

/// Why a file could not be opened. The UI names the file; these name the reason.
enum MediaOpenError: LocalizedError, Equatable, Sendable {
    /// The selected video track uses a codec or profile this release cannot decode (e.g. "hevc").
    case unsupportedCodec(String)
    /// The container has no moving-picture track (cover art alone does not count).
    case noVideoTrack
    /// The file holds audio but no video.
    case audioOnly
    /// The file cannot be read, or its container or timeline is corrupt.
    case unreadable(String)

    var errorDescription: String? {
        switch self {
        case .unsupportedCodec(let codec): "Video encoded as \(codec) isn't supported yet."
        case .noVideoTrack: "The file has no video track."
        case .audioOnly: "The file contains only audio."
        case .unreadable(let reason): "The file can't be read: \(reason)"
        }
    }
}

/// One opened clip generation. Vends independent readers and the player for that generation.
protocol MediaClip: AnyObject, Sendable {
    /// The original file; it is only ever read.
    var url: URL { get }
    /// Generation stamped on every key, reader and player made for this clip.
    var generation: UUID { get }
    /// Facts about the verified track, available before indexing.
    var metadata: MediaMetadata { get }

    /// A new reader with its own read position, on the same verified track. The caller closes it.
    func makeFrameSource() async throws -> any FrameSource

    /// The clip's player. The caller hosts its view and closes it on unload.
    @MainActor func makePlaybackController() throws -> any PlaybackController

    /// Closes every reader and player made by this clip; idempotent. Stale keys are refused afterwards.
    func close()
}

/// A way of opening a family of files.
protocol MediaBackend: Sendable {
    /// Cheap check (extension, type or signature) that this backend should handle the file.
    /// true does not promise that `open` succeeds.
    func canOpen(_ url: URL) -> Bool

    /// Opens the file for one clip generation and verifies its video track.
    /// Throws `MediaOpenError` (or `CancellationError`).
    func open(_ url: URL, generation: UUID) async throws -> any MediaClip
}

/// A clip whose pictures have an exact presentation-order index (MKV). The view model scans the
/// index once, then hands it to the player and the strip, so nothing scans twice.
protocol IndexedMediaClip: MediaClip {
    /// The presentation-order index: scanned on the first call (0...1 progress, cancellable),
    /// returned at once afterwards.
    func frameIndex(progress: @escaping @Sendable (Double) -> Void) async throws -> MediaFrameIndex

    /// Why the finished index stops before the file's declared end (a cut-short or damaged
    /// recording, decision §24); nil when it is complete or not built yet.
    var truncationReason: String? { get }

    /// The clip's player, waiting for `setFrameIndex` instead of scanning on its own.
    @MainActor func makeIndexedPlaybackController() throws -> any IndexedPlaybackController
}
