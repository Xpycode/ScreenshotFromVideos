import AVFoundation
import Foundation

/// The timeline and visible binary ID of each frame are authored before writing.
struct NumberedMovieFixture {
    static let timescale: CMTimeScale = 60_000
    static let width = 192
    static let height = 128
    static let markerWidth = 12

    let name: String
    let ticks: [Int64]
    let lastDuration: Int64
    var cutAt: Int?
    var reorders = false

    var times: [CMTime] { ticks.map { CMTime(value: $0, timescale: Self.timescale) } }
    var endTime: CMTime { CMTime(value: ticks.last! + lastDuration, timescale: Self.timescale) }

    static var all: [Self] {
        let regular = (0..<20).map { Int64($0) * 2_000 }
        var variable: [Int64] = [0, 30]
        for ordinal in 2..<26 {
            let duration: Int64 = ordinal == 9 ? 30_000 : (ordinal.isMultiple(of: 3) ? 2_000 : 3_000)
            variable.append(variable.last! + duration)
        }
        return [
            Self(name: "cut", ticks: regular, lastDuration: 2_000, cutAt: 10),
            Self(name: "control", ticks: regular, lastDuration: 2_000),
            Self(name: "variable", ticks: variable, lastDuration: 3_000),
            Self(name: "late", ticks: regular.map { $0 + 15_000 }, lastDuration: 2_000),
            Self(name: "reordered", ticks: (0..<60).map { Int64($0) * 2_000 }, lastDuration: 2_000, reorders: true)
        ]
    }

    struct FixtureError: LocalizedError {
        let message: String
        init(_ message: String) { self.message = message }
        var errorDescription: String? { message }
    }

    func write(in directory: URL, transform: CGAffineTransform = .identity) async throws -> URL {
        let url = directory.appendingPathComponent(name + ".mov")
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        writer.movieTimeScale = Self.timescale
        var settings: [String: Any] = [
            AVVideoCodecKey: reorders ? AVVideoCodecType.h264 : AVVideoCodecType.jpeg,
            AVVideoWidthKey: Self.width,
            AVVideoHeightKey: Self.height
        ]
        if reorders {
            settings[AVVideoCompressionPropertiesKey] = [
                AVVideoAllowFrameReorderingKey: true,
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
                AVVideoExpectedSourceFrameRateKey: 30,
                AVVideoMaxKeyFrameIntervalKey: 60
            ]
        }
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        input.transform = transform
        input.mediaTimeScale = Self.timescale
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input,
            sourcePixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
        guard writer.canAdd(input) else { throw FixtureError("Cannot add \(name) writer input") }
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? FixtureError("Cannot start \(name) writer") }
        defer { if writer.status == .writing { writer.cancelWriting() } }
        writer.startSession(atSourceTime: .zero)
        for (ordinal, time) in times.enumerated() {
            let deadline = ContinuousClock.now.advanced(by: .seconds(10))
            while !input.isReadyForMoreMediaData {
                guard writer.status == .writing, ContinuousClock.now < deadline else {
                    throw writer.error ?? FixtureError("Timed out writing \(name) at frame \(ordinal)")
                }
                try await Task.sleep(for: .milliseconds(5))
            }
            guard adaptor.append(try pixelBuffer(ordinal), withPresentationTime: time) else {
                throw writer.error ?? FixtureError("Cannot append \(name) frame \(ordinal)")
            }
        }
        writer.endSession(atSourceTime: endTime)
        input.markAsFinished()
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? FixtureError("Incomplete \(name) movie") }
        return url
    }

    private func pixelBuffer(_ ordinal: Int) throws -> CVPixelBuffer {
        var buffer: CVPixelBuffer?
        let status = CVPixelBufferCreate(nil, Self.width, Self.height, kCVPixelFormatType_32BGRA, nil, &buffer)
        guard status == kCVReturnSuccess, let buffer else { throw FixtureError("Cannot allocate frame buffer") }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        let bytes = CVPixelBufferGetBaseAddress(buffer)!.assumingMemoryBound(to: UInt8.self)
        let background: UInt8 = cutAt.map { ordinal >= $0 } == true ? 210 : 45
        for y in 0..<Self.height {
            let row = bytes.advanced(by: y * CVPixelBufferGetBytesPerRow(buffer))
            for x in 0..<Self.width {
                let value: UInt8
                if x < 8 * Self.markerWidth && y < Self.markerWidth {
                    value = ordinal & (1 << (x / Self.markerWidth)) != 0 ? 240 : 12
                } else {
                    value = background
                }
                for channel in 0..<3 { row[4 * x + channel] = value }
                row[4 * x + 3] = 255
            }
        }
        return buffer
    }

    static func frameID(in buffer: CVPixelBuffer) throws -> Int {
        guard CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_32BGRA else {
            throw FixtureError("Expected decoded BGRA pixels")
        }
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        let bytes = CVPixelBufferGetBaseAddress(buffer)!.assumingMemoryBound(to: UInt8.self)
        let row = bytes.advanced(by: (markerWidth / 2) * CVPixelBufferGetBytesPerRow(buffer))
        var id = 0
        for bit in 0..<8 {
            let center = bit * markerWidth + markerWidth / 2
            if row[4 * center] > 128 { id |= 1 << bit }
        }
        return id
    }

    func readDecoded(at url: URL) async throws -> [(time: CMTime, id: Int)] {
        // A decoding reader paints synthetic black into an empty track edit. Only
        // samples in actual media segments have authored source-frame identities.
        let asset = AVURLAsset(url: url)
        let track = try await asset.loadTracks(withMediaType: .video)[0]
        let emptyEdits = try await track.load(.segments).filter(\.isEmpty).map(\.timeMapping.target)
        var decoded: [(CMTime, Int)] = []
        try await read(url, settings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]) { sample in
            guard let image = CMSampleBufferGetImageBuffer(sample) else { throw FixtureError("Missing pixels") }
            if emptyEdits.contains(where: { $0.containsTime(sample.outputPresentationTimeStamp) }) { return }
            decoded.append((CMSampleBufferGetOutputPresentationTimeStamp(sample), try Self.frameID(in: image)))
        }
        return decoded
    }

    func readCompressedTimes(at url: URL) async throws -> [CMTime] {
        var times: [CMTime] = []
        try await read(url, settings: nil) { sample in
            if sample.numSamples > 0 { times.append(sample.outputPresentationTimeStamp) }
        }
        return times
    }

    private func read(_ url: URL, settings: [String: Any]?, visit: (CMSampleBuffer) throws -> Void) async throws {
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw FixtureError("No track") }
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: settings)
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? FixtureError("Cannot start reference reader") }
        defer { if reader.status == .reading { reader.cancelReading() } }
        while let sample = output.copyNextSampleBuffer() { try visit(sample) }
        guard reader.status == .completed else { throw reader.error ?? FixtureError("Reference read incomplete") }
    }
}
