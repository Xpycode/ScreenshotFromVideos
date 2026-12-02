import AVFoundation
import VideoToolbox

@main struct RangeExportBenchmark {
    struct Result {
        var ids: [CMTime: Int] = [:]
        var signatures: [CMTime: [UInt8]] = [:]
        var failures = 0

        mutating func record(_ image: CGImage, at actual: CMTime, expected: CMTime, numbered: Bool) throws {
            if actual != expected || signatures[expected] != nil { failures += 1 }
            signatures[expected] = try grayPixels(image, width: 16, height: 11)
            if numbered { ids[expected] = try exportedFrameID(image) }
        }
    }

    static func main() async {
        do { try await run() }
        catch {
            FileHandle.standardError.write(Data("FAIL \(error.localizedDescription)\n".utf8))
            exit(1)
        }
    }

    static func run() async throws {
        let directory = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        for fixture in NumberedMovieFixture.all {
            let url = try await fixture.write(in: directory)
            try await measure(url: url, fixture: fixture)
        }
        if CommandLine.arguments.count > 2 {
            try await measure(url: URL(fileURLWithPath: CommandLine.arguments[2]), fixture: nil)
        }
    }

    static func measure(url: URL, fixture: NumberedMovieFixture?) async throws {
        let index = try await SourceFrameIndex.build(for: url)
        if let fixture {
            try checkExport(index.frames.map(\.presentationTime) == fixture.times, "Authored timestamps disagree")
        }
        let frames = fixture == nil ? index.frames.filter { $0.ordinal.isMultiple(of: 4) } : index.frames
        let times = frames.map(\.presentationTime)
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        let start = CFAbsoluteTimeGetCurrent()
        let generator = FrameExtractor.makeGenerator(for: asset)
        var generated = Result()
        for await entry in generator.images(for: times) {
            switch entry {
            case let .success(requested, image, actual):
                try generated.record(image, at: actual, expected: requested, numbered: fixture != nil)
            case .failure: generated.failures += 1
            }
        }
        let middle = CFAbsoluteTimeGetCurrent()
        let track = try await asset.loadTracks(withMediaType: .video)[0]
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
        ])
        output.alwaysCopiesSampleData = false
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? ExportCheckError("Reader failed to start") }
        let wanted = Set(times)
        var decoded = Result()
        while let sample = output.copyNextSampleBuffer() {
            try autoreleasepool {
                let actual = sample.outputPresentationTimeStamp
                guard wanted.contains(actual), let buffer = sample.imageBuffer else { return }
                var image: CGImage?
                guard VTCreateCGImageFromCVPixelBuffer(buffer, options: nil, imageOut: &image) == noErr,
                      let image else { throw ExportCheckError("Cannot render decoded frame") }
                try decoded.record(image, at: actual, expected: actual, numbered: fixture != nil)
            }
        }
        guard reader.status == .completed else { throw reader.error ?? ExportCheckError("Incomplete read") }
        let end = CFAbsoluteTimeGetCurrent()
        let generatedErrors = errors(in: generated, frames: frames, numbered: fixture != nil)
        let decodedErrors = errors(in: decoded, frames: frames, numbered: fixture != nil)
        var maxMean = 0.0
        for time in times {
            guard let a = generated.signatures[time], let b = decoded.signatures[time] else { continue }
            let sum = zip(a, b).reduce(0) { $0 + abs(Int($1.0) - Int($1.1)) }
            maxMean = max(maxMean, Double(sum) / Double(a.count))
        }
        print(String(format: "%@ source=%d planned=%d generator=%.4fs errors=%d sequential=%.4fs errors=%d maxMeanLumaDelta=%.3f",
                     url.lastPathComponent, index.frames.count, times.count, middle-start, generatedErrors,
                     end-middle, decodedErrors, maxMean))
        try checkExport(decodedErrors == 0, "Sequential candidate failed validation")
    }

    static func errors(in result: Result, frames: [SourceFrameIndex.Frame], numbered: Bool) -> Int {
        result.failures + frames.filter {
            result.signatures[$0.presentationTime] == nil || (numbered && result.ids[$0.presentationTime] != $0.ordinal)
        }.count
    }
}
