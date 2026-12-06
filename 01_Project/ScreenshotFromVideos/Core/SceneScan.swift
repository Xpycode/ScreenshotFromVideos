import AVFoundation
import Foundation

/// Scenes refer to inclusive, zero-based ordinals in the supplied source index.
enum SceneScan: Sendable {
    case completed([ClosedRange<Int>])
    case cancelled
    case failed(String)

    typealias ProgressHandler = @MainActor @Sendable (Int) -> Void

    static func scan(index: SourceFrameIndex, progress: ProgressHandler = { _ in }) async -> Self {
        await read(index: index, progress: progress) { output, _, _ in output.copyNextSampleBuffer() }.outcome
    }

    /// The qualification probe records the number of matched frames, including on interruption.
    static func read(index: SourceFrameIndex, progress: ProgressHandler = { _ in },
                     next: (AVAssetReaderTrackOutput, AVAssetReader, Int) -> CMSampleBuffer?) async
        -> (outcome: Self, framesRead: Int) {
        var count = 0
        do {
            try Task.checkCancellation()
            let asset = AVURLAsset(url: index.sourceURL, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
            guard let track = try await asset.loadTracks(withMediaType: .video).first else {
                throw SourceFrameIndex.ReadError.noVideoTrack
            }
            let emptyEdits = try await track.load(.segments).filter(\.isEmpty).map(\.timeMapping.target)
            let reader = try AVAssetReader(asset: asset)
            let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: 96, kCVPixelBufferHeightKey as String: 64
            ])
            output.alwaysCopiesSampleData = false
            guard reader.canAdd(output) else { throw ScanError("Cannot configure the scene decoder.") }
            reader.add(output)
            try Task.checkCancellation()
            guard reader.startReading() else { throw reader.error ?? ScanError("Cannot start the scene decoder.") }
            // AVAssetReader requires cancelReading to be serialized with copyNextSampleBuffer.
            defer { if reader.status == .reading { reader.cancelReading() } }

            var scenes = SceneRanges()
            let clock = ContinuousClock()
            var nextUpdate = clock.now
            while true {
                try Task.checkCancellation()
                let hasSample = try autoreleasepool {
                    guard let sample = next(output, reader, count) else { return false }
                    let time = sample.outputPresentationTimeStamp
                    let attachment = (CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false)
                        as? [[CFString: Any]])?.first
                    // Ignore AVFoundation's synthetic frames in empty edits and non-display samples.
                    guard sample.numSamples > 0, time.isNumeric,
                          attachment?[kCMSampleAttachmentKey_DoNotDisplay] as? Bool != true,
                          !emptyEdits.contains(where: { $0.containsTime(time) }) else { return true }
                    guard count < index.frames.count, index.frames[count].presentationTime == time,
                          let pixels = sample.imageBuffer else {
                        throw ScanError("The decoded video does not match the source index at frame \(count).")
                    }
                    scenes.visit(try BrightnessGrid(pixels), frame: index.frames[count])
                    count += 1
                    return true
                }
                if !hasSample { break }
                if clock.now >= nextUpdate {
                    await progress(count)
                    nextUpdate = clock.now.advanced(by: .milliseconds(150))
                }
            }
            try Task.checkCancellation()
            if reader.status == .cancelled { throw CancellationError() }
            guard reader.status == .completed, count > 0, count == index.frames.count else {
                throw reader.error ?? ScanError("The scene scan stopped after \(count) of \(index.frames.count) frames.")
            }
            await progress(count)
            return (.completed(scenes.finish(lastOrdinal: count - 1)), count)
        } catch {
            if error is CancellationError || Task.isCancelled { return (.cancelled, count) }
            return (.failed(error.localizedDescription), count)
        }
    }
}

private struct ScanError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

private struct BrightnessGrid {
    let cells: [Int]

    init(_ pixels: CVPixelBuffer) throws {
        let width = CVPixelBufferGetWidth(pixels), height = CVPixelBufferGetHeight(pixels)
        guard width == 96, height == 64, CVPixelBufferGetPixelFormatType(pixels) == kCVPixelFormatType_32BGRA else {
            throw ScanError("The decoder did not deliver the requested 96 × 64 BGRA image.")
        }
        guard CVPixelBufferLockBaseAddress(pixels, .readOnly) == kCVReturnSuccess else {
            throw ScanError("Could not read the decoded pixels.")
        }
        defer { CVPixelBufferUnlockBaseAddress(pixels, .readOnly) }
        guard let address = CVPixelBufferGetBaseAddress(pixels) else { throw ScanError("Decoded pixels are missing.") }
        let base = address.assumingMemoryBound(to: UInt8.self)
        let stride = CVPixelBufferGetBytesPerRow(pixels)
        var sums = [Int](repeating: 0, count: 24 * 16)
        for y in 0..<height {
            let row = base.advanced(by: y * stride)
            for x in 0..<width {
                let b = Int(row[x * 4]), g = Int(row[x * 4 + 1]), r = Int(row[x * 4 + 2])
                sums[(y / 4) * 24 + x / 4] += (54 * r + 183 * g + 19 * b) >> 8
            }
        }
        cells = sums.map { $0 / 16 }
    }

    func compare(to other: Self) -> (cut: Bool, similar: Bool) {
        var total = 0, changed = 0
        for (lhs, rhs) in zip(cells, other.cells) {
            let difference = abs(lhs - rhs)
            total += difference
            if difference >= 32 { changed += 1 }
        }
        let mean = Double(total) / Double(cells.count)
        let share = Double(changed) / Double(cells.count)
        return (mean >= 40 && share >= 0.22, mean <= 9 && share <= 0.10)
    }
}

private struct SceneRanges {
    var previous: BrightnessGrid?
    var pending: (anchor: BrightnessGrid, ordinal: Int, deadline: CMTime)?
    var ranges: [ClosedRange<Int>] = []
    var startOrdinal = 0

    private mutating func confirmCut(at ordinal: Int) {
        ranges.append(startOrdinal...(ordinal - 1))
        startOrdinal = ordinal
    }

    mutating func visit(_ current: BrightnessGrid, frame: SourceFrameIndex.Frame) {
        defer { previous = current }
        guard let previous else { return }
        let adjacentCut = current.compare(to: previous).cut
        if let pending {
            // The first observation at or beyond 100 ms decides the candidate.
            // Allow up to 25 ms of sample cadence rounding at that observation
            // (three frames at 24 fps); a long VFR hold still confirms the cut.
            let inWindow = frame.presentationTime <= pending.deadline + CMTime(value: 1, timescale: 40)
            if inWindow && current.compare(to: pending.anchor).similar {
                self.pending = nil
                return
            }
            // On A→B→C, retain the first cut and open a second candidate at C.
            if adjacentCut || frame.presentationTime >= pending.deadline {
                confirmCut(at: pending.ordinal)
                self.pending = nil
            }
        }
        if adjacentCut {
            pending = (previous, frame.ordinal, frame.presentationTime + CMTime(value: 1, timescale: 10))
        }
    }

    mutating func finish(lastOrdinal: Int) -> [ClosedRange<Int>] {
        if let pending { confirmCut(at: pending.ordinal) }
        ranges.append(startOrdinal...lastOrdinal)
        return ranges
    }
}
