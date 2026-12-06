//
//  ExtractionPipeline.swift
//  ScreenshotFromVideos
//
//  Glue: one cancellable Task<[URL], Error> that pulls N frames via
//  AVAssetImageGenerator.image(at:), optionally overlays a timestamp,
//  optionally numbers the filename, and writes each as PNG.
//
//  The output folder is checked up front (missing / not a folder / not
//  writable → `ExtractionError.outputFolderUnavailable`, before any decode).
//  Per-request decode/write failures are counted and skipped — they
//  don't abort the job — and reported back in `Outcome` so the UI never
//  claims a clean run that wasn't. Task cancellation triggers
//  cancelAllCGImageGeneration and leaves already-written files on disk.
//

import Foundation
import AVFoundation
import CoreGraphics

enum ExtractionPipeline {

    struct Progress: Sendable {
        let completed: Int
        let total: Int
        let lastWritten: URL?
    }

    /// What a finished (non-cancelled) run produced. `failedCount` covers both
    /// decode and write failures; `firstFailure` is the first one's message.
    struct Outcome: Sendable {
        let written: [URL]
        let total: Int
        let failedCount: Int
        let firstFailure: String?
        var wasCancelled = false
    }

    enum ExtractionError: LocalizedError {
        case outputFolderUnavailable(name: String)

        var errorDescription: String? {
            switch self {
            case .outputFolderUnavailable(let name):
                return "Output folder \u{201C}\(name)\u{201D} is missing or not writable — choose another folder."
            }
        }
    }

    /// Fails fast when the persisted output folder was deleted, unmounted or
    /// made read-only since it was picked — otherwise every write would fail.
    static func validateOutputFolder(_ folder: URL) throws {
        var isDirectory: ObjCBool = false
        let fm = FileManager.default
        guard fm.fileExists(atPath: folder.path, isDirectory: &isDirectory),
              isDirectory.boolValue,
              fm.isWritableFile(atPath: folder.path) else {
            throw ExtractionError.outputFolderUnavailable(name: folder.lastPathComponent)
        }
    }

    /// Only the cancellation call crosses executors; decoding is serial within
    /// this job. Tests substitute a controlled decoder, never the request loop.
    protocol Decoder: Sendable {
        func image(at time: CMTime) async throws -> CGImage
        func cancel()
    }

    private final class AssetDecoder: Decoder, @unchecked Sendable {
        let generator: AVAssetImageGenerator
        init(request: ExtractionRequest) {
            generator = FrameExtractor.makeGenerator(
                for: AVURLAsset(url: request.sourceURL), tolerance: request.tolerance
            )
        }
        func image(at time: CMTime) async throws -> CGImage {
            let (image, _) = try await generator.image(at: time)
            return image
        }
        func cancel() { generator.cancelAllCGImageGeneration() }
    }

    /// Narrow I/O seams. The production preflight, destination validation,
    /// ordering, retry, cancellation and accounting run unchanged in tests.
    struct Dependencies {
        var loadMetadata: (URL) async throws -> VideoMetadata = VideoMetadataLoader.load
        var makeDecoder: (ExtractionRequest) -> any Decoder = { AssetDecoder(request: $0) }
        var expandName: (ExtractionRequest, Int, CMTime, Float) -> String = { request, ordinal, time, fps in
            if request.numbering.enabled {
                return request.numbering.templater.filename(
                    originalName: request.sourceURL.deletingPathExtension().lastPathComponent,
                    index: ordinal, time: time, fps: fps
                )
            }
            return TimestampFormatter.string(from: time).replacingOccurrences(of: ":", with: "-")
        }
        var overlay: (CGImage, String, OverlaySettings) -> CGImage = { image, text, settings in
            ImageExportService.applyTextOverlay(
                image, text: text, position: settings.position,
                fontSize: CGFloat(image.height) * CGFloat(settings.fontPercent)
            )
        }
        var write: (CGImage, URL, ExtractionRequest) throws -> Void = { image, url, request in
            try autoreleasepool {
                try ImageExportService.writeImage(
                    image, to: url, format: request.format,
                    quality: request.quality, lossless: request.lossless
                )
            }
        }
    }

    static func run(
        _ request: ExtractionRequest,
        onProgress: @escaping @MainActor (Progress) -> Void
    ) async throws -> Outcome {
        try await run(request, dependencies: Dependencies(), onProgress: onProgress)
    }

    private static func checkCancellation(_ error: Error) throws {
        if Task.isCancelled || error is CancellationError ||
            (error as NSError).domain == AVFoundationErrorDomain &&
            (error as NSError).code == AVError.operationCancelled.rawValue {
            throw CancellationError()
        }
    }

    private static func decode(_ decoder: any Decoder, at time: CMTime) async throws -> CGImage {
        try await withTaskCancellationHandler {
            // The handler runs immediately for an already-cancelled task. This
            // check covers cancellation between factory creation and registration.
            try Task.checkCancellation()
            let image = try await decoder.image(at: time)
            try Task.checkCancellation()
            return image
        } onCancel: {
            decoder.cancel()
        }
    }

    static func run(
        _ request: ExtractionRequest,
        dependencies: Dependencies,
        onProgress: @escaping @MainActor (Progress) -> Void
    ) async throws -> Outcome {
        try Task.checkCancellation()
        try validateOutputFolder(request.outputFolder)
        let metadata = try await dependencies.loadMetadata(request.sourceURL)
        try Task.checkCancellation()
        let times = TimeListGenerator.times(
            for: request.mode, duration: metadata.duration, fps: metadata.nominalFrameRate
        )
        // Expand once, before even creating a decoder. Date/time names are kept
        // by request ordinal and are never reevaluated after a decode or retry.
        let basenames = try times.enumerated().map { ordinal, time in
            try Task.checkCancellation()
            let name = dependencies.expandName(request, ordinal, time, metadata.nominalFrameRate)
            _ = try ImageExportService.validatedURL(
                folder: request.outputFolder, basename: name, ext: request.format.fileExtension
            )
            return name
        }
        var written: [URL] = []
        var failedCount = 0
        var firstFailure: String?
        func recordFailure(_ error: Error) {
            failedCount += 1
            if firstFailure == nil { firstFailure = error.localizedDescription }
        }
        try Task.checkCancellation()
        guard !times.isEmpty else {
            return Outcome(written: [], total: 0, failedCount: 0, firstFailure: nil)
        }
        let decoder = dependencies.makeDecoder(request)
        for (ordinal, requested) in times.enumerated() {
            do {
                let image: CGImage
                do {
                    image = try await decode(decoder, at: requested)
                } catch {
                    try checkCancellation(error)
                    // Exactly one fresh generator for this failed decode. The
                    // identical request copies transform/tolerance configuration.
                    // This scope releases it before the next request; no image
                    // batch or reorder buffer grows with the request count.
                    let retry = dependencies.makeDecoder(request)
                    image = try await decode(retry, at: requested)
                }
                try Task.checkCancellation()
                let final = request.overlay.enabled ? dependencies.overlay(
                    image,
                    TimestampFormatter.timecode(from: requested, fps: metadata.nominalFrameRate),
                    request.overlay
                ) : image
                let url = try ImageExportService.nextAvailableURL(
                    folder: request.outputFolder, basename: basenames[ordinal], ext: request.format.fileExtension
                )
                try Task.checkCancellation()
                try dependencies.write(final, url, request)
                written.append(url)
            } catch {
                try checkCancellation(error)
                recordFailure(error)
            }
            try Task.checkCancellation()
            await onProgress(Progress(completed: ordinal + 1, total: times.count, lastWritten: written.last))
        }
        try Task.checkCancellation()
        return Outcome(written: written, total: times.count, failedCount: failedCount, firstFailure: firstFailure)
    }
}
