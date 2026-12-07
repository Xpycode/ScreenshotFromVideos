import AVFoundation
import Foundation

/// A source that is not the native type, so the pipelines take their generic `FrameSource` paths.
final class ForwardingSource: FrameSource {
    let base: AVFrameSource
    init(_ base: AVFrameSource) { self.base = base }
    var metadata: MediaMetadata { base.metadata }
    func index(progress: @escaping @Sendable (Double) -> Void) async throws -> MediaFrameIndex {
        try await base.index(progress: progress)
    }
    func image(for frame: MediaFrame, maxSize: CGSize?) async throws -> CGImage {
        try await base.image(for: frame, maxSize: maxSize)
    }
    func images(for frames: [MediaFrame], maxSize: CGSize?) -> AsyncThrowingStream<DecodedMediaFrame, any Error> {
        base.images(for: frames, maxSize: maxSize)
    }
    func close() { base.close() }
}

final class ProgressLog: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [Double] = []
    func append(_ value: Double) { lock.withLock { values.append(value) } }
    var all: [Double] { lock.withLock { values } }
}

@main struct FrameSourceTests {
    static func main() async {
        do { try await run() }
        catch {
            FileHandle.standardError.write(Data("FAIL \(error.localizedDescription)\n".utf8))
            exit(1)
        }
    }

    static func expectError<T>(_ expected: MediaReadError, _ label: String, _ body: () async throws -> T) async throws {
        do {
            _ = try await body()
            throw ExportCheckError("\(label): expected \(expected), got success")
        } catch let error as MediaReadError {
            try checkExport(error == expected, "\(label): expected \(expected), got \(error)")
        }
    }

    static func ids(_ urls: [URL]) throws -> [Int] {
        try urls.map { url in
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
                throw ExportCheckError("Unreadable image: \(url.path)")
            }
            return try exportedFrameID(image)
        }
    }

    static func run() async throws {
        let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let fm = FileManager.default
        var sources: [String: (url: URL, index: SourceFrameIndex)] = [:]

        // The neutral index is built from the same data as SourceFrameIndex, with native keys.
        for fixture in NumberedMovieFixture.all {
            let url = try await fixture.write(in: root)
            let native = try await SourceFrameIndex.build(for: url)
            sources[fixture.name] = (url, native)
            let generation = UUID()
            let source = try await AVFrameSource.open(url, generation: generation)
            try checkExport(source.metadata.streamIndex == 0 && source.metadata.displayWidth == NumberedMovieFixture.width &&
                source.metadata.displayHeight == NumberedMovieFixture.height && !source.metadata.hasAudio &&
                source.metadata.codecName == (fixture.reorders ? "h264" : "jpeg"), "\(fixture.name) metadata \(source.metadata)")
            let log = ProgressLog()
            let index = try await source.index { log.append($0) }
            try checkExport(log.all.last == 1 && zip(log.all, log.all.dropFirst()).allSatisfy { $0 <= $1 },
                            "\(fixture.name) progress \(log.all)")
            try checkExport(index.generation == generation && index.streamIndex == 0 &&
                index.frames.map(\.presentationTime) == native.frames.map(\.presentationTime) &&
                index.frames == native.frames.map { MediaFrame($0, generation: generation, streamIndex: 0)! } &&
                index.sourceFrames == native.frames && index.displayEndTime >= native.duration,
                "\(fixture.name) neutral index disagrees with SourceFrameIndex")
            let again = try await source.index { _ in }
            try checkExport(again.frames == index.frames, "\(fixture.name) cached index")
            source.close()
        }
        print("PASS neutral index equals SourceFrameIndex (keys via MediaFrame(presentationTime:), stream 0) on \(sources.count) fixtures")

        // Exact reads, the in-order sequence and every refusal.
        let cut = sources["cut"]!
        let generation = UUID()
        let source = try await AVFrameSource.open(cut.url, generation: generation)
        let index = try await source.index { _ in }
        for ordinal in [0, 9, 10, 19] {
            let image = try await source.image(for: index.frames[ordinal], maxSize: nil)
            try checkExport(image.width == 192 && image.height == 128 && (try exportedFrameID(image)) == ordinal,
                            "image(for:) frame \(ordinal)")
        }
        let small = try await source.image(for: index.frames[3], maxSize: CGSize(width: 96, height: 96))
        try checkExport(small.width == 96 && small.height == 64, "maxSize fits the aspect ratio")
        var streamed: [Int] = []
        let picked = stride(from: 1, to: index.count, by: 3).map { index.frames[$0] }
        for try await decoded in source.images(for: picked, maxSize: nil) {
            try checkExport(decoded.frame == picked[streamed.count], "sequence order")
            streamed.append(try exportedFrameID(decoded.image))
        }
        try checkExport(streamed == picked.map { $0.ordinal! }, "images(for:) IDs \(streamed)")
        let other = MediaFrame(generation: UUID(), streamIndex: 0, ordinal: 2, presentationTime: index.frames[2].presentationTime)!
        try await expectError(.staleGeneration, "stale") { try await source.image(for: other, maxSize: nil) }
        let track = MediaFrame(generation: generation, streamIndex: 1, ordinal: 2, presentationTime: index.frames[2].presentationTime)!
        try await expectError(.wrongTrack, "track") { try await source.image(for: track, maxSize: nil) }
        let beyond = MediaFrame(generation: generation, streamIndex: 0, ordinal: 20, presentationTime: cut.index.duration)!
        try await expectError(.ordinalOutOfRange(20), "range") { try await source.image(for: beyond, maxSize: nil) }
        let shifted = index.frames[3].withOrdinal(4)!
        try await expectError(.keyMismatch(shifted), "ordinal+1") { try await source.image(for: shifted, maxSize: nil) }
        try await expectError(.outOfOrder, "order") {
            for try await _ in source.images(for: [index.frames[5], index.frames[4]], maxSize: nil) {}
        }
        source.close()
        try await expectError(.closed, "closed") { try await source.image(for: index.frames[0], maxSize: nil) }
        try await expectError(.closed, "closed sequence") {
            for try await _ in source.images(for: [index.frames[0]], maxSize: nil) {}
        }
        print("PASS exact reads, maxSize, in-order sequence, stale/track/range/mismatch/order/closed refusals")

        // Generic grouped export (any FrameSource, whole index as keys) writes the native IDs.
        let variable = sources["variable"]!
        let groupedGeneration = UUID()
        let groupedFrames = variable.index.frames.map { MediaFrame($0, generation: groupedGeneration, streamIndex: 0)! }
        let folder = root.appendingPathComponent("grouped")
        try fm.createDirectory(at: folder, withIntermediateDirectories: false)
        let request = GroupedExtractionRequest(plan: try RangeExportPlan(index: variable.index,
            selectedRanges: [12...22, 0...8], interval: "4"), outputFolder: folder)
        let url = variable.url
        let grouped = try await ExtractionPipeline.run(request, frames: groupedFrames, makeSource: {
            ForwardingSource(try await AVFrameSource.open(url, generation: groupedGeneration))
        }) { _ in }
        try checkExport(grouped.failedCount == 0 && grouped.written.count == 6, "generic grouped outcome \(String(describing: grouped.firstFailure))")
        try checkExport(try ids(grouped.written) == [0, 4, 8, 12, 16, 20], "generic grouped IDs")
        // A key whose time disagrees with the plan is a counted failure, not a neighbouring picture.
        let wrong = groupedFrames.map { $0.ordinal == 4 ? groupedFrames[5].withOrdinal(4)! : $0 }
        let wrongFolder = root.appendingPathComponent("grouped-wrong")
        try fm.createDirectory(at: wrongFolder, withIntermediateDirectories: false)
        let mismatched = try await ExtractionPipeline.run(GroupedExtractionRequest(plan: request.plan, outputFolder: wrongFolder),
            frames: wrong, makeSource: { ForwardingSource(try await AVFrameSource.open(url, generation: groupedGeneration)) }) { _ in }
        try checkExport(mismatched.failedCount == 1 && mismatched.written.count == 5, "mismatched key accounting")
        print("PASS generic grouped export through a non-native FrameSource, mismatched key counted")

        // Exact Interval/Manual export: a repeated picture keeps its own position and file.
        let exactGeneration = UUID()
        let exactFrames = [0, 3, 3, 3, 7].map { MediaFrame(variable.index.frames[$0], generation: exactGeneration, streamIndex: 0)! }
        let exactFolder = root.appendingPathComponent("exact", isDirectory: true)
        try fm.createDirectory(at: exactFolder, withIntermediateDirectories: false)
        let exact = try await ExtractionPipeline.run(
            ExtractionRequest(sourceURL: url, outputFolder: exactFolder, mode: .timestamps([]), overlay: OverlaySettings(),
                              numbering: NumberingSettings(enabled: true, templater: FilenameTemplater(pattern: "{counter}"))),
            frames: exactFrames,
            makeSource: { ForwardingSource(try await AVFrameSource.open(url, generation: exactGeneration)) }) { _ in }
        try checkExport(exact.failedCount == 0 && exact.total == 5 &&
            exact.written.map(\.lastPathComponent) == ["0001.png", "0002.png", "0003.png", "0004.png", "0005.png"],
            "exact names \(exact.written.map(\.lastPathComponent)) \(String(describing: exact.firstFailure))")
        try checkExport(try ids(exact.written) == [0, 3, 3, 3, 7], "exact IDs")
        print("PASS exact frame export with repeated pictures, distinct positions and names")

        // Scene scan: the generic 96 × 64 path and the native reader-scaled path agree with the authored cuts.
        let scenesFolder = root.appendingPathComponent("scenes", isDirectory: true)
        try fm.createDirectory(at: scenesFolder, withIntermediateDirectories: false)
        for fixture in SceneDetectionFixture.allCases {
            let movie = try await fixture.write(in: scenesFolder)
            let sceneGeneration = UUID()
            let sceneSource = try await AVFrameSource.open(movie, generation: sceneGeneration)
            let frames = try await sceneSource.index { _ in }.frames
            sceneSource.close()
            let starts = [0] + fixture.cuts
            let expected = zip(starts, (fixture.cuts + [frames.count]).map { $0 - 1 }).map { $0...$1 }
            let native = await SceneScan.scan(frames: frames, makeSource: { try await AVFrameSource.open(movie, generation: sceneGeneration) })
            let generic = await SceneScan.scan(frames: frames, makeSource: {
                ForwardingSource(try await AVFrameSource.open(movie, generation: sceneGeneration))
            })
            guard case .completed(let nativeRanges) = native, nativeRanges == expected,
                  case .completed(let genericRanges) = generic, genericRanges == expected else {
                throw ExportCheckError("\(fixture.rawValue): expected \(expected), native \(native), generic \(generic)")
            }
        }
        let staleScan = await SceneScan.scan(frames: [MediaFrame(generation: UUID(), streamIndex: 0, ordinal: 0, presentationTime: .zero)!],
                                             makeSource: { try await AVFrameSource.open(cut.url, generation: UUID()) })
        guard case .failed = staleScan else { throw ExportCheckError("A stale key must fail the scan") }
        print("PASS scene scan via FrameSource (native and generic paths) on \(SceneDetectionFixture.allCases.count) fixtures, stale key refused")
    }
}
