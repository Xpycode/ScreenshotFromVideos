import AVFoundation
import Foundation

@main struct SceneScanTests {
    static func expect(_ result: SceneScan, ranges expected: [ClosedRange<Int>], source: String) throws {
        guard case .completed(let actual) = result, actual == expected else {
            throw ProbeError("\(source): expected \(expected), got \(result)")
        }
    }

    static func checkTerminals(_ index: SourceFrameIndex, directory: URL) async throws {
        let cancelled = await Task {
            var activeReader: AVAssetReader?
            let result = await SceneScan.read(index: index) { output, reader, ordinal in
                if ordinal == 12 {
                    activeReader = reader
                    withUnsafeCurrentTask { $0?.cancel() }
                }
                return output.copyNextSampleBuffer()
            }
            return (result.outcome, activeReader?.status == .cancelled)
        }.value
        guard case .cancelled = cancelled.0, cancelled.1 else {
            throw ProbeError("Task cancellation should stop the active decoder and discard all partial ranges.")
        }
        let interrupted = await SceneScan.read(index: index) { output, _, ordinal in
            ordinal == 12 ? nil : output.copyNextSampleBuffer()
        }
        guard case .failed = interrupted.outcome else { throw ProbeError("Premature EOF must fail.") }

        let mismatched = await SceneScan.read(index: index) { output, _, ordinal in
            if ordinal == 8 { _ = output.copyNextSampleBuffer() }
            return output.copyNextSampleBuffer()
        }
        guard case .failed = mismatched.outcome, mismatched.framesRead == 8 else {
            throw ProbeError("A missing displayed sample must fail at the first incorrect timestamp.")
        }

        let damaged = directory.appendingPathComponent("damaged.mov")
        try FileManager.default.copyItem(at: index.sourceURL, to: damaged)
        let staleIndex = try await SourceFrameIndex.build(for: damaged)
        try Data("invalid video".utf8).write(to: damaged)
        guard case .failed = await SceneScan.scan(index: staleIndex) else {
            throw ProbeError("Damaged source must fail.")
        }
    }

    static func run() async throws {
        let directory = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        for fixture in SceneDetectionFixture.allCases {
            let url = try await fixture.write(in: directory)
            let index = try await SourceFrameIndex.build(for: url)
            guard index.frames.map(\.presentationTime) == fixture.timeline.times else { throw ProbeError("Incorrect \(fixture) index.") }
            let starts = [0] + fixture.cuts
            let ends = (fixture.cuts + [fixture.timeline.ticks.count]).map { $0 - 1 }
            try expect(await SceneScan.scan(index: index), ranges: zip(starts, ends).map { $0...$1 },
                       source: fixture.rawValue)
            if fixture == .cut { try await checkTerminals(index, directory: directory) }
        }
        let recording = URL(fileURLWithPath: CommandLine.arguments[2])
        let recordingIndex = try await SourceFrameIndex.build(for: recording)
        try expect(await SceneScan.scan(index: recordingIndex), ranges: [0...44, 45...101, 102...116], source: "recording")

        let single = NumberedMovieFixture(name: "single", ticks: [0], lastDuration: 2_000)
        let lastCut = NumberedMovieFixture(name: "last-cut", ticks: [0, 2_000, 4_000], lastDuration: 2_000, cutAt: 2)
        let edited = NumberedMovieFixture.all.filter { ["late", "reordered"].contains($0.name) }
        let edgeCases = [(single, [0...0]), (lastCut, [0...1, 2...2])] + edited.map {
            ($0, [0...($0.ticks.count - 1)])
        }
        for (fixture, expected) in edgeCases {
            let url = try await fixture.write(in: directory)
            let index = try await SourceFrameIndex.build(for: url)
            guard index.frames.map(\.presentationTime) == fixture.times else { throw ProbeError("Incorrect \(fixture.name) index.") }
            try expect(await SceneScan.scan(index: index), ranges: expected, source: fixture.name)
        }
        print("PASS 13 qualified fixtures, reference recording, single-frame, final-cut, delayed and reordered movies, cancellation, timestamp mismatch and decode failures.")
    }

    static func main() async {
        do { try await run() }
        catch {
            print("FAIL \(error.localizedDescription) \((error as NSError).userInfo)")
            exit(1)
        }
    }
}
