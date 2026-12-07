//
//  ExactThumbnailProvider.swift
//  ScreenshotFromVideos
//
//  Strip thumbnails for a clip with an exact frame index (MKV, direct-MKV task 3.1). Each
//  request names its picture by key; the pictures are decoded in one forward pass by the
//  strip's own reader, so the player's position never moves. Several cells that show the same
//  held picture share one decode. Requests without a key (before the index exists) are skipped,
//  so the strip fills once the index arrives.
//

import CoreGraphics
import CoreMedia
import Synchronization

final class ExactThumbnailProvider: ThumbnailProvider, Sendable {
    private let makeSource: @Sendable () async throws -> any FrameSource
    private let reader = Mutex<Task<any FrameSource, any Error>?>(nil)

    /// `makeSource` opens the strip's reader on first use (for MKV, `MKVClip.makeFrameSource`).
    init(makeSource: @escaping @Sendable () async throws -> any FrameSource) {
        self.makeSource = makeSource
    }

    deinit {
        // The clip also closes its readers when it closes; this releases one sooner on rebuild.
        reader.withLock { task in
            guard let task else { return }
            Task { try? await task.value.close() }
        }
    }

    func thumbnails(for requests: [ThumbnailRequest], targetWidth: Int,
                    tolerance: CMTime) -> AsyncStream<(ThumbnailRequest, CGImage)> {
        // One decode per picture; every cell showing that picture gets the image.
        var cells: [Int: [ThumbnailRequest]] = [:]
        var frames: [MediaFrame] = []
        for request in requests {
            guard let frame = request.frame, let ordinal = frame.ordinal else { continue }
            if cells[ordinal] == nil { frames.append(frame) }
            cells[ordinal, default: []].append(request)
        }
        frames.sort { ($0.ordinal ?? 0) < ($1.ordinal ?? 0) }
        let plan = frames
        let byOrdinal = cells
        // Fit the width (about 2x for Retina), keeping the aspect: the height is unbounded.
        let maxSize = CGSize(width: CGFloat(max(1, targetWidth) * 2), height: .infinity)
        let source = sourceTask()
        return AsyncStream { continuation in
            let task = Task { [weak self] in
                defer { continuation.finish() }
                guard !plan.isEmpty else { return }
                let reader: any FrameSource
                do {
                    reader = try await source.value
                } catch {
                    // A failed open is not kept: the next request opens a fresh reader.
                    self?.discardFailedSource(source)
                    return
                }
                do {
                    for try await decoded in reader.images(for: plan, maxSize: maxSize) {
                        for request in byOrdinal[decoded.frame.ordinal ?? -1] ?? [] {
                            continuation.yield((request, decoded.image))
                        }
                    }
                } catch {
                    // A failed or cancelled pass leaves the remaining cells empty (placeholders).
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private func discardFailedSource(_ failed: Task<any FrameSource, any Error>) {
        reader.withLock { task in
            if task == failed { task = nil }
        }
    }

    private func sourceTask() -> Task<any FrameSource, any Error> {
        reader.withLock { task in
            if let task { return task }
            let makeSource = self.makeSource
            let created = Task { try await makeSource() }
            task = created
            return created
        }
    }
}
