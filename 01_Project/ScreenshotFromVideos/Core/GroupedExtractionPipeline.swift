import Foundation
import CoreGraphics

extension ExtractionPipeline {
    private struct Destination {
        let frame: SourceFrameIndex.Frame
        let url: URL
    }

    /// The plan fixes the positions, names and expected source times before any files are written.
    static func run(
        _ request: GroupedExtractionRequest,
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
            guard let first = plan.groups.first?.entries.first?.frame else {
                return Outcome(written: [], total: 0, failedCount: 0, firstFailure: nil)
            }
            let reader = try await FrameExtractor.SequentialReader(source: plan.sourceURL, firstTime: first.presentationTime)
            defer { reader.close() }
            var byOrdinal: [Int: [Destination]] = [:]
            for group in plan.groups {
                try Task.checkCancellation()
                do {
                    let label = SceneOutputFolder.defaultLabel(forSceneNumber: group.number)
                    let folder = try SceneOutputFolder.create(in: request.outputFolder, label: label)
                    let names = try request.numbering.basenames(for: group, source: plan.sourceURL, fps: reader.nominalFPS)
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

            for ordinal in byOrdinal.keys.sorted() {
                try Task.checkCancellation()
                guard let targets = byOrdinal[ordinal], let frame = targets.first?.frame else { continue }
                let image: CGImage
                do {
                    image = try autoreleasepool {
                        let decoded = try reader.image(for: frame)
                        guard request.overlay.enabled else { return decoded }
                        return ImageExportService.applyTextOverlay(decoded,
                            text: TimestampFormatter.sourceString(from: frame.presentationTime),
                            position: request.overlay.position,
                            fontSize: CGFloat(decoded.height) * CGFloat(request.overlay.fontPercent))
                    }
                } catch is CancellationError { throw CancellationError() }
                catch {
                    record(error, count: targets.count)
                    await onProgress(progress())
                    continue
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
}
