import Foundation
import CoreGraphics
import CoreMedia

extension ExtractionPipeline {
    /// Opens a new reader for one export (each consumer owns its own); the pipeline closes it when done.
    typealias FrameSourceFactory = @Sendable () async throws -> any FrameSource

    private struct Destination {
        let frame: SourceFrameIndex.Frame
        let url: URL
    }

    /// Native range export: the plan's frames become keys of a new `AVFrameSource` on the plan's file.
    static func run(
        _ request: GroupedExtractionRequest,
        writeImage: ImageExportService.Writer = ImageExportService.writeImage,
        onProgress: @escaping @MainActor (Progress) -> Void
    ) async throws -> Outcome {
        let generation = UUID()
        let url = request.plan.sourceURL
        let frames = request.plan.groups.flatMap(\.entries).compactMap {
            MediaFrame($0.frame, generation: generation, streamIndex: AVFrameSource.videoTrackPosition)
        }
        return try await run(request, frames: frames, makeSource: { try await AVFrameSource.open(url, generation: generation) },
                             writeImage: writeImage, onProgress: onProgress)
    }

    /// The plan fixes the positions, names and expected source times before any files are written.
    /// `frames` are the source's keys for the planned ordinals (the whole index is fine). A planned
    /// frame without a key of the same ordinal and time fails like an unreadable picture.
    static func run(
        _ request: GroupedExtractionRequest,
        frames: [MediaFrame],
        makeSource: FrameSourceFactory,
        writeImage: ImageExportService.Writer = ImageExportService.writeImage,
        onProgress: @escaping @MainActor (Progress) -> Void
    ) async throws -> Outcome {
        let plan = request.plan
        let total = plan.fileCount
        var written: [URL] = []
        var failed = 0
        var firstFailure: String?

        func record(_ error: Error, count: Int) {
            failed += count
            if firstFailure == nil { firstFailure = error.localizedDescription }
        }
        func progress() -> Progress {
            Progress(completed: written.count + failed, total: total, lastWritten: written.last)
        }

        try validateOutputFolder(request.outputFolder)
        do {
            try Task.checkCancellation()
            guard plan.groups.first?.entries.first != nil else {
                return Outcome(written: [], total: 0, failedCount: 0, firstFailure: nil)
            }
            let source = try await makeSource()
            defer { source.close() }
            let fps = Float(source.metadata.nominalFrameRate ?? 30)
            var byOrdinal: [Int: [Destination]] = [:]
            for group in plan.groups {
                try Task.checkCancellation()
                do {
                    let label = SceneOutputFolder.defaultLabel(forSceneNumber: group.number)
                    let folder = try SceneOutputFolder.create(in: request.outputFolder, label: label)
                    let names = try request.numbering.basenames(for: group, source: plan.sourceURL, fps: fps)
                    for (entry, name) in zip(group.entries, names) {
                        let url = folder.appendingPathComponent("\(name).\(request.format.fileExtension)")
                        byOrdinal[entry.frame.ordinal, default: []].append(Destination(frame: entry.frame, url: url))
                    }
                } catch is CancellationError { throw CancellationError() }
                catch {
                    record(error, count: group.entries.count)
                    await onProgress(progress())
                }
            }

            var keys: [Int: MediaFrame] = [:]
            for frame in frames {
                if let ordinal = frame.ordinal, keys[ordinal] == nil { keys[ordinal] = frame }
            }
            var ordered: [MediaFrame] = []
            for ordinal in byOrdinal.keys.sorted() {
                guard let targets = byOrdinal[ordinal], let planned = targets.first?.frame else { continue }
                guard let key = keys[ordinal], key.presentationTime == planned.presentationTime else {
                    record(keys[ordinal].map(MediaReadError.keyMismatch) ?? MediaReadError.ordinalOutOfRange(ordinal),
                           count: targets.count)
                    await onProgress(progress())
                    continue
                }
                ordered.append(key)
            }

            try await decodeInOrder(ordered, from: source) { key, result in
                guard let targets = key.ordinal.flatMap({ byOrdinal[$0] }), let frame = targets.first?.frame else { return }
                let image: CGImage
                switch result {
                case .failure(let error):
                    record(error, count: targets.count)
                    await onProgress(progress())
                    return
                case .success(let decoded):
                    image = autoreleasepool {
                        guard request.overlay.enabled else { return decoded }
                        return ImageExportService.applyTextOverlay(decoded,
                            text: TimestampFormatter.sourceString(from: frame.presentationTime),
                            position: request.overlay.position,
                            fontSize: CGFloat(decoded.height) * CGFloat(request.overlay.fontPercent))
                    }
                }

                // Overlapping groups share the decode, with an independent write per planned entry.
                for target in targets {
                    try Task.checkCancellation()
                    do {
                        try autoreleasepool {
                            try ImageExportService.writeAtomically(image, to: target.url, request: request, writer: writeImage)
                        }
                        written.append(target.url)
                    } catch {
                        record(error, count: 1)
                    }
                    await onProgress(progress())
                }
            }
        } catch {
            if !Task.isCancelled {
                record(error, count: total - written.count - failed)
                await onProgress(progress())
            }
        }
        return Outcome(written: written, total: total, failedCount: failed, firstFailure: firstFailure,
                       wasCancelled: Task.isCancelled)
    }

    /// Interval or Manual export of exact source pictures (MKV), in output order. A picture may repeat
    /// (every N seconds across a held frame); each entry keeps its own position, name and file.
    /// `labelTimes` (one per entry) sets each entry's name and overlay time; by default the picture's
    /// presentation time. `request.mode` and `tolerance` are unused: the keys are already exact.
    /// Destination checks, naming, overlay, failure accounting and cancellation match the native run.
    static func run(
        _ request: ExtractionRequest,
        frames: [MediaFrame],
        labelTimes: [CMTime]? = nil,
        makeSource: FrameSourceFactory,
        dependencies: Dependencies = Dependencies(),
        onProgress: @escaping @MainActor (Progress) -> Void
    ) async throws -> Outcome {
        precondition(labelTimes.map { $0.count == frames.count } ?? true, "One label time per frame")
        let times = labelTimes ?? frames.map(\.presentationTime)
        try Task.checkCancellation()
        try validateOutputFolder(request.outputFolder)
        let source = try await makeSource()
        defer { source.close() }
        try Task.checkCancellation()
        let fps = Float(source.metadata.nominalFrameRate ?? 30)
        let basenames = try times.enumerated().map { position, time in
            try Task.checkCancellation()
            let name = dependencies.expandName(request, position, time, fps)
            _ = try ImageExportService.validatedURL(
                folder: request.outputFolder, basename: name, ext: request.format.fileExtension
            )
            return name
        }
        var written: [URL] = []
        var failedCount = 0
        var firstFailure: String?
        var completed = 0
        func cancelled(_ error: Error) -> Bool { Task.isCancelled || error is CancellationError }
        func recordFailure(_ error: Error) {
            failedCount += 1
            if firstFailure == nil { firstFailure = error.localizedDescription }
        }
        func finish(_ positions: [Int], with result: Result<CGImage, any Error>) async throws {
            for position in positions {
                do {
                    let image = try result.get()
                    try Task.checkCancellation()
                    let final = request.overlay.enabled ? dependencies.overlay(
                        image, TimestampFormatter.timecode(from: times[position], fps: fps), request.overlay
                    ) : image
                    let url = try ImageExportService.nextAvailableURL(
                        folder: request.outputFolder, basename: basenames[position], ext: request.format.fileExtension
                    )
                    try Task.checkCancellation()
                    try dependencies.write(final, url, request)
                    written.append(url)
                } catch {
                    if cancelled(error) { throw CancellationError() }
                    recordFailure(error)
                }
                completed += 1
                try Task.checkCancellation()
                await onProgress(Progress(completed: completed, total: frames.count, lastWritten: written.last))
            }
        }
        // One decode per picture, in ordinal order; every entry naming it gets its own file.
        var positions: [MediaFrame: [Int]] = [:]
        var pending: [Int] = []
        for (position, frame) in frames.enumerated() {
            if frame.ordinal == nil { pending.append(position) } else { positions[frame, default: []].append(position) }
        }
        if !pending.isEmpty {
            try await finish(pending, with: .failure(MediaReadError.keyMismatch(frames[pending[0]])))
        }
        let ordered = positions.keys.sorted { ($0.ordinal!, $0.pts) < ($1.ordinal!, $1.pts) }
        try await decodeInOrder(ordered, from: source) { key, result in
            try await finish(positions[key] ?? [], with: result)
        }
        try Task.checkCancellation()
        return Outcome(written: written, total: frames.count, failedCount: failedCount, firstFailure: firstFailure)
    }

    /// Decodes `keys` (strictly increasing ordinals) through the source's in-order sequence. A picture
    /// that fails reaches `body` as a failure and the sequence reopens after it, so later pictures
    /// still export. Cancellation is rethrown, never reported as a failure.
    static func decodeInOrder(
        _ keys: [MediaFrame], from source: any FrameSource,
        _ body: (MediaFrame, Result<CGImage, any Error>) async throws -> Void
    ) async throws {
        var next = 0
        while next < keys.count {
            var iterator = source.images(for: Array(keys[next...]), maxSize: nil).makeAsyncIterator()
            while next < keys.count {
                try Task.checkCancellation()
                let key = keys[next]
                let result: Result<CGImage, any Error>
                do {
                    guard let decoded = try await iterator.next() else {
                        throw MediaReadError.decodeFailed("The reader ended before \(key).")
                    }
                    guard decoded.frame == key else { throw MediaReadError.keyMismatch(decoded.frame) }
                    result = .success(decoded.image)
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    result = .failure(error)
                }
                next += 1
                try await body(key, result)
                if case .failure = result { break }
            }
        }
    }
}
