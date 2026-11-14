import Foundation
import AVFoundation
import ImageIO
import CryptoKit

// Only PNG is exercised. Avoid linking the third-party WebP package; a mistaken
// WebP call fails, never substitutes a fake successful writer.
enum WebPEncoder {
    static func encode(_ image: CGImage, to url: URL, quality: Double, lossless: Bool) throws {
        throw MediaAcceptanceError("WebP is outside this PNG harness")
    }
}
func mediaDigest(_ image: CGImage) throws -> String {
    SHA256.hash(data: Data(try mediaPixels(image))).map { String(format: "%02x", $0) }.joined()
}
final class MediaTrace: @unchecked Sendable {
    struct Decoded { let requested: CMTime; let actual: CMTime; let digest: String }
    private let lock = NSLock()
    private var records: [Decoded] = []
    func append(_ record: Decoded) { lock.withLock { records.append(record) } }
    var successes: [Decoded] { lock.withLock { records } }
}
/// Real decoder instrumentation at the existing seam, not a simulated decoder.
/// Uses the production generator factory and identical cancellation behavior.
final class RecordingMediaDecoder: ExtractionPipeline.Decoder, @unchecked Sendable {
    let generator: AVAssetImageGenerator
    let trace: MediaTrace
    init(_ request: ExtractionRequest, trace: MediaTrace) {
        generator = FrameExtractor.makeGenerator(for: AVURLAsset(url: request.sourceURL), tolerance: request.tolerance)
        self.trace = trace
    }
    func image(at time: CMTime) async throws -> CGImage {
        do {
            let (image, actual) = try await generator.image(at: time)
            let digest = try mediaDigest(image)
            trace.append(.init(requested: time, actual: actual, digest: digest))
            print("DECODE requested=\(time.value)/\(time.timescale) actual=\(actual.value)/\(actual.timescale) sha256=\(digest)")
            return image
        } catch {
            print("DECODE_FAILURE requested=\(time.value)/\(time.timescale) error=\(error)")
            throw error
        }
    }
    func cancel() { generator.cancelAllCGImageGeneration() }
}

@main struct ExportMediaAcceptance {
    static func run(source: URL, root: URL, name: String, mode: ExtractionMode,
                    expectedTimes: [CMTime], expectedIDs: [Int]?) async throws {
        let folder = root.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        let metadata = try await VideoMetadataLoader.load(source)
        let times = TimeListGenerator.times(for: mode, duration: metadata.duration, fps: metadata.nominalFrameRate)
        try requireMedia(times.count == expectedTimes.count, "\(name) request count \(times.count)")
        for i in times.indices {
            try requireMedia(CMTimeCompare(times[i], expectedTimes[i]) == 0, "\(name) request mismatch at \(i)")
        }
        try requireMedia(TimeListGenerator.count(for: mode, duration: metadata.duration, fps: metadata.nominalFrameRate) == times.count,
                         "Preview count mismatch")
        var request = ExtractionRequest(sourceURL: source, outputFolder: folder, mode: mode,
                                        overlay: OverlaySettings(enabled: false), numbering: NumberingSettings())
        request.numbering.templater.pattern = "{counter}_{seconds}_{timecode}"
        let trace = MediaTrace()
        var dependencies = ExtractionPipeline.Dependencies()
        dependencies.makeDecoder = { RecordingMediaDecoder($0, trace: trace) }
        print("BEGIN \(name) source=\(source.path) metadata=\(metadata) format=PNG overlay=false tolerance=zero")
        let start = ContinuousClock.now
        let outcome = try await ExtractionPipeline.run(request, dependencies: dependencies) {
            print("PROGRESS \(name) \($0.completed)/\($0.total)")
        }
        print("OUTCOME \(name) total=\(outcome.total) written=\(outcome.written.count) failed=\(outcome.failedCount) elapsed=\(start.duration(to: .now)) firstFailure=\(outcome.firstFailure ?? "none")")
        try requireMedia(outcome.failedCount == 0 && outcome.total == times.count && outcome.written.count == times.count,
                         "\(name) incomplete export")
        let decoded = trace.successes
        try requireMedia(decoded.count == times.count, "\(name) decoder count")
        var report = "ordinal\trequested_value\trequested_scale\tactual_value\tactual_scale\tframe_id\tsha256\tfile\n"
        for i in times.indices {
            let url = outcome.written[i]
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
                throw MediaAcceptanceError("Unreadable PNG: \(url.path)")
            }
            try requireMedia(CMTimeCompare(decoded[i].requested, times[i]) == 0, "Decoded request order")
            let digest = try mediaDigest(image)
            try requireMedia(digest == decoded[i].digest, "PNG pixels differ from decoded frame at \(i)")
            let expectedName = request.numbering.templater.filename(originalName: request.sourceURL.deletingPathExtension().lastPathComponent,
                index: i, time: times[i], fps: metadata.nominalFrameRate) + ".png"
            try requireMedia(url.lastPathComponent == expectedName, "Request filename mismatch")
            var identity = "not-applicable-original"
            if let expectedIDs {
                let id = try mediaFrameID(image)
                identity = String(id)
                try requireMedia(id == expectedIDs[i], "\(name) shifted/duplicate frame at \(i): \(id), expected \(expectedIDs[i])")
                try requireMedia(CMTimeCompare(decoded[i].actual, times[i]) == 0, "\(name) actual PTS mismatch at \(i)")
            }
            report += "\(i)\t\(times[i].value)\t\(times[i].timescale)\t\(decoded[i].actual.value)\t\(decoded[i].actual.timescale)\t\(identity)\t\(digest)\t\(url.path)\n"
        }
        try report.write(to: folder.appendingPathComponent("frames.tsv"), atomically: true, encoding: .utf8)
        print("PASS \(name): \(times.count) ordered, readable, pixel-verified PNGs")
    }
    static func main() async {
        do {
            let args = CommandLine.arguments
            try requireMedia(args.count == 3, "Expected evidence-root and original-path (or --fixtures-only)")
            let root = URL(fileURLWithPath: args[1], isDirectory: true)
            for fixture in ExportMediaFixture.cases {
                let source = try await fixture.create(in: root)
                let metadata = try await VideoMetadataLoader.load(source)
                try requireMedia(abs(metadata.duration - fixture.duration.seconds) < 0.000001 &&
                    abs(metadata.nominalFrameRate - fixture.fps) < 0.00001, "Fixture metadata mismatch: \(metadata)")
                try await run(source: source, root: root, name: fixture.name + "-every-frame", mode: .intervalFrames(count: 1),
                    expectedTimes: (0..<fixture.count).map(fixture.time), expectedIDs: Array(0..<fixture.count))
                if fixture.count == 60 {
                    try await run(source: source, root: root, name: "two-seconds-one-second-spacing", mode: .interval(seconds: 1),
                        expectedTimes: [fixture.time(0), fixture.time(30)], expectedIDs: [0, 30])
                }
            }
            if args[2] != "--fixtures-only" {
                let source = URL(fileURLWithPath: args[2])
                let metadata = try await VideoMetadataLoader.load(source)
                // Exact reconstruction recipe retained in release-review-2026-11-14/Followup.swift.
                // These are not fresh user captures; Manual UI insertion is outside this harness.
                let pairs = [(3,4),(3,5),(3,6),(3,7),(4,30),(4,31),(4,32),(4,33),(5,31),(5,32),(5,33),(5,34)]
                // This reconstruction describes nominal >=1-FPS timecode from
                // the retained original. Reject unsupported override clips before
                // either Float-to-Int conversion or frame-index multiplication.
                let roundedFPS = Double(metadata.nominalFrameRate.rounded())
                try requireMedia(metadata.nominalFrameRate.isFinite && metadata.nominalFrameRate >= 1 &&
                    roundedFPS < Double(Int.max / 6),
                    "Original reconstruction requires finite FPS >= 1 with safely representable frame indices; got \(metadata.nominalFrameRate)")
                let nominal = Int(roundedFPS)
                let reconstructed = pairs.map { CMTime(seconds: Double($0.0 * nominal + $0.1) / Double(metadata.nominalFrameRate), preferredTimescale: 600) }
                try await run(source: source, root: root, name: "original-twelve-reconstructed", mode: .timestamps(reconstructed),
                              expectedTimes: reconstructed, expectedIDs: nil)
            } else { print("NOT RUN original twelve requests (--fixtures-only)") }
            print("HEADLESS CASES PASSED. E1 UI, burn-in, lifecycle and user performance acceptance remain separate.")
        } catch {
            print("FAIL: \(error)")
            exit(1)
        }
    }
}
