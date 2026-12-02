import AVFoundation
import Foundation

struct ProbeError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

private struct BrightnessGrid {
    let cells: [Int]

    init(_ pixels: CVPixelBuffer) throws {
        let width = CVPixelBufferGetWidth(pixels), height = CVPixelBufferGetHeight(pixels)
        guard width == 96, height == 64, CVPixelBufferGetPixelFormatType(pixels) == kCVPixelFormatType_32BGRA else {
            throw ProbeError("Unexpected decoder format or dimensions (\(width)×\(height))")
        }
        CVPixelBufferLockBaseAddress(pixels, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixels, .readOnly) }
        let base = CVPixelBufferGetBaseAddress(pixels)!.assumingMemoryBound(to: UInt8.self)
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

private struct CutCandidates {
    var previous: BrightnessGrid?
    var pending: (anchor: BrightnessGrid, ordinal: Int, deadline: CMTime)?
    var accepted: [Int] = []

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
                accepted.append(pending.ordinal)
                self.pending = nil
            }
        }
        if adjacentCut {
            pending = (previous, frame.ordinal, frame.presentationTime + CMTime(value: 1, timescale: 10))
        }
    }

    mutating func finish() -> [Int] {
        if let pending { accepted.append(pending.ordinal) }
        return accepted
    }
}

enum ProbeTerminal {
    case completed([Int])
    case cancelled
    case failed(String)
}

struct ProbeScan {
    let terminal: ProbeTerminal
    let framesRead: Int
    let seconds: Double

    // A hook can cancel the active decoder or simulate an interrupted output during tests.
    static func scan(index: SourceFrameIndex,
                     next: (AVAssetReaderTrackOutput, AVAssetReader, Int) -> CMSampleBuffer? = { output, _, _ in
                         output.copyNextSampleBuffer()
                     }) async -> Self {
        let start = ContinuousClock.now
        var count = 0
        let terminal: ProbeTerminal
        do {
            try Task.checkCancellation()
            let asset = AVURLAsset(url: index.sourceURL)
            guard let track = try await asset.loadTracks(withMediaType: .video).first else {
                throw ProbeError("Missing video track")
            }
            let empty = try await track.load(.segments).filter(\.isEmpty).map(\.timeMapping.target)
            let reader = try AVAssetReader(asset: asset)
            let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: 96, kCVPixelBufferHeightKey as String: 64
            ])
            output.alwaysCopiesSampleData = false
            guard reader.canAdd(output) else { throw ProbeError("Cannot add scaled decoder") }
            reader.add(output)
            guard reader.startReading() else { throw reader.error ?? ProbeError("Cannot start decoder") }
            defer { if reader.status == .reading { reader.cancelReading() } }
            var candidates = CutCandidates()
            while true {
                try Task.checkCancellation()
                guard let sample = next(output, reader, count) else { break }
                let time = sample.outputPresentationTimeStamp
                if empty.contains(where: { $0.containsTime(time) }) { continue }
                guard count < index.frames.count, index.frames[count].presentationTime == time,
                      let pixels = CMSampleBufferGetImageBuffer(sample) else {
                    throw ProbeError("Decode/index disagreement at ordinal \(count)")
                }
                candidates.visit(try BrightnessGrid(pixels), frame: index.frames[count])
                count += 1
            }
            try Task.checkCancellation()
            if reader.status == .cancelled { throw CancellationError() }
            guard reader.status == .completed, count == index.frames.count else {
                throw reader.error ?? ProbeError("Incomplete decoder (status \(reader.status.rawValue), \(count)/\(index.frames.count))")
            }
            terminal = .completed(candidates.finish())
        } catch is CancellationError {
            terminal = .cancelled
        } catch {
            terminal = .failed(error.localizedDescription)
        }
        let elapsed = start.duration(to: .now).components
        return Self(terminal: terminal, framesRead: count,
                    seconds: Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18)
    }
}
