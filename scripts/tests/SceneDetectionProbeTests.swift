import AVFoundation
import Foundation
import ImageIO
import UniformTypeIdentifiers

@main struct SceneDetectionProbeTests {
    static func check(_ condition: Bool, _ why: String) throws {
        if !condition { throw ProbeError(why) }
    }

    static func generator(for url: URL) -> AVAssetImageGenerator {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 720, height: 480)
        return generator
    }

    static func writeImage(_ image: CGImage, to url: URL) throws {
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            throw ProbeError("Could not open evidence at \(url.path)")
        }
        CGImageDestinationAddImage(destination, image, nil)
        try check(CGImageDestinationFinalize(destination), "Image write failed at \(url.path)")
    }

    /// Keep adjacent source images at every expected or suggested cut, including misses or extras.
    static func savePairs(_ cuts: [Int], index: SourceFrameIndex, name: String, directory: URL) async throws {
        let generator = generator(for: index.sourceURL)
        for cut in Set(cuts).sorted() {
            for ordinal in (cut - 1)...cut {
                let frame = index.frames[ordinal]
                let result = try await generator.image(at: frame.presentationTime)
                try check(result.actualTime == frame.presentationTime, "Boundary evidence timestamp mismatch at \(ordinal)")
                let file = String(format: "%@-cut-%04d-frame-%04d.png", name, cut, ordinal)
                try writeImage(result.image, to: directory.appendingPathComponent(file))
            }
        }
    }

    static func describe(_ name: String, _ scan: ProbeScan, total: Int) throws -> [Int] {
        switch scan.terminal {
        case .completed(let cuts):
            let seconds = String(format: "%.4f", scan.seconds)
            let fps = String(format: "%.1f", Double(scan.framesRead) / scan.seconds)
            print("\(name): completed \(scan.framesRead)/\(total), cuts=\(cuts), \(seconds)s, \(fps) fps")
            return cuts
        case .cancelled: throw ProbeError("\(name): cancelled after \(scan.framesRead)/\(total)")
        case .failed(let reason): throw ProbeError("\(name): failed after \(scan.framesRead)/\(total): \(reason)")
        }
    }

    static func testTerminals(_ index: SourceFrameIndex) async throws {
        let cancel = await ProbeScan.scan(index: index) { output, reader, count in
            if count == 12 { reader.cancelReading(); return nil }
            return output.copyNextSampleBuffer()
        }
        guard case .cancelled = cancel.terminal, cancel.framesRead == 12 else { throw ProbeError("Lost reader cancellation") }
        let interrupted = await ProbeScan.scan(index: index) { output, _, count in
            count == 12 ? nil : output.copyNextSampleBuffer()
        }
        guard case .failed = interrupted.terminal, interrupted.framesRead == 12 else { throw ProbeError("Lost interruption") }
        let task = Task {
            await ProbeScan.scan(index: index) { output, _, count in
                if count == 12 { withUnsafeCurrentTask { $0?.cancel() } }
                return output.copyNextSampleBuffer()
            }
        }
        let cancelled = await task.value
        guard case .cancelled = cancelled.terminal, cancelled.framesRead == 13 else { throw ProbeError("Lost task cancellation") }

        // Copy our own fixture, build its valid index, then replace only that copy
        // with an unreadable movie to exercise a real AVFoundation error.
        let damaged = index.sourceURL.deletingLastPathComponent().appendingPathComponent("damaged.mov")
        try FileManager.default.copyItem(at: index.sourceURL, to: damaged)
        let damagedIndex = try await SourceFrameIndex.build(for: damaged)
        try Data("damaged movie".utf8).write(to: damaged)
        let failure = await ProbeScan.scan(index: damagedIndex)
        guard case .failed = failure.terminal, failure.framesRead == 0 else { throw ProbeError("Lost damaged source error") }
        print("Damaged movie: failed before decoding.")
        print("Reader cancellation: cancelled at \(cancel.framesRead); early nil: failed at \(interrupted.framesRead); task cancellation: cancelled at \(cancelled.framesRead).")
    }

    static func run() async throws {
        let args = CommandLine.arguments
        let movies = URL(fileURLWithPath: args[1], isDirectory: true)
        let evidence = URL(fileURLWithPath: args[2], isDirectory: true)
        var mismatches: [String] = []
        for fixture in SceneDetectionFixture.allCases {
            let url = try await fixture.write(in: movies)
            let manifest = fixture.timeline
            let reference = try await manifest.readDecoded(at: url)
            try check(reference.map(\.time) == manifest.times, "\(fixture): decoded PTS vs authored manifest")
            try check(reference.map(\.id) == Array(manifest.times.indices), "\(fixture): decoded IDs vs authored ordinals")
            let index = try await SourceFrameIndex.build(for: url)
            try check(index.frames.map(\.presentationTime) == manifest.times, "\(fixture): index vs authored manifest")
            if fixture == .variable {
                for ordinal in [6, 12] {
                    let held = manifest.times[ordinal] + CMTime(value: 2, timescale: 10)
                    try check(index.frame(at: held)?.ordinal == ordinal, "Held frame resolved to incorrect ordinal")
                }
            }
            let scan = await ProbeScan.scan(index: index)
            let cuts = try describe(fixture.rawValue, scan, total: index.frames.count)
            try await savePairs(cuts + fixture.cuts, index: index, name: fixture.rawValue, directory: evidence)
            if cuts != fixture.cuts { mismatches.append("\(fixture): expected \(fixture.cuts), got \(cuts)") }
            if fixture == .cut { try await testTerminals(index) }
        }
        try await testRecording(URL(fileURLWithPath: args[3]), evidence: evidence, isReference: args.last == "--reference")
        try check(mismatches.isEmpty, "Detector did not qualify: " + mismatches.joined(separator: " | "))
        print("PASS all authored cut ordinals, controls, flashes, timing, frame IDs and terminal outcomes.")
    }

    static func testRecording(_ url: URL, evidence: URL, isReference: Bool) async throws {
        let index = try await SourceFrameIndex.build(for: url)
        let scan = await ProbeScan.scan(index: index)
        let cuts = try describe("recording", scan, total: index.frames.count)
        try await savePairs(cuts, index: index, name: "recording", directory: evidence)
        if isReference {
            // Reviewed against the original screen capture, independently of this probe.
            try check(index.frames.count == 117 && cuts == [45, 102], "Unexpected reference recording coverage or cuts")
            try await savePairs([23, 25], index: index, name: "recording-flash-boundary", directory: evidence)
        }
        let generator = generator(for: url)
        var matched = 0
        for frame in index.frames {
            let image = try await generator.image(at: frame.presentationTime)
            try check(image.actualTime == frame.presentationTime, "Recording image generator mismatch at \(frame.ordinal)")
            matched += 1
        }
        print("recording: \(matched)/\(index.frames.count) exact returned image times, duration \(index.duration.seconds)s")
        for cut in cuts { print("recording: first frame \(cut) at \(index.frames[cut].presentationTime.seconds)s") }
    }

    static func main() async {
        do { try await run() }
        catch {
            FileHandle.standardError.write(Data("FAIL \(error.localizedDescription)\n".utf8))
            exit(1)
        }
    }
}
