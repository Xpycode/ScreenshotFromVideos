import AVFoundation
import Foundation

/// Small movies with independent timing, scene boundaries, and a visible binary frame ID.
enum SceneDetectionFixture: String, CaseIterable {
    case cut, control, sameBackground, scroll, cursor, shortShot, variable, flashOne, flashThree

    case ntscFlashThree, filmFlashThree, variableFlash, heldBrightShot

    var cuts: [Int] {
        switch self {
        case .cut, .sameBackground: [10]
        case .shortShot: [8, 11]
        case .variable: [13]
        case .heldBrightShot: [10, 13]
        default: []
        }
    }

    var timeline: NumberedMovieFixture {
        let count = self == .cut ? 20 : 26
        var ticks = [Int64(0)]
        for ordinal in 1..<count {
            let duration: Int64
            if self == .variable {
                duration = [7, 13].contains(ordinal) ? 18_000 : (ordinal.isMultiple(of: 2) ? 1_000 : 3_000)
            } else if self == .ntscFlashThree {
                duration = 2_002 // 30,000 / 1,001 fps
            } else if self == .filmFlashThree {
                duration = 2_500 // 24 fps
            } else if self == .variableFlash || self == .heldBrightShot {
                // Three displayed white frames. Return on the first observation
                // beyond 100 ms, at 115 ms or after a genuinely sustained 300 ms.
                switch ordinal {
                case 11: duration = 2_100
                case 12: duration = 2_400
                case 13: duration = self == .variableFlash ? 2_400 : 13_500
                default: duration = 2_000
                }
            } else {
                duration = 2_000
            }
            ticks.append(ticks.last! + duration)
        }
        return NumberedMovieFixture(name: rawValue, ticks: ticks, lastDuration: 2_000)
    }

    private func content(x: Int, y: Int, frame: Int) -> UInt8 {
        // Equal-area mirrored content panels use exactly the same two grey levels.
        let left = x >= 18 && x < 82
        let right = x >= 110 && x < 174
        let inPanel = y >= 20 && y < 116
        let ink = y % 16 < 13
        let first = inPanel && left && ink ? UInt8(65) : 222
        let second = inPanel && right && ink ? UInt8(65) : 222
        switch self {
        case .cut: return frame < 10 ? first : 45
        case .control: return first
        case .sameBackground: return frame < 10 ? first : second
        case .scroll:
            // Three pixels per frame across repeated rows with varying line lengths.
            let documentY = y + frame * 3
            let row = documentY / 16
            let length = 70 + (row * 37) % 106
            return documentY % 16 < 5 && x > 12 && x < length ? 80 : 222
        case .cursor:
            let dx = x - (10 + frame * 5), dy = y - (48 + frame % 7)
            return (0..<14).contains(dy) && (0...dy / 2).contains(dx) ? 15 : first
        case .shortShot:
            if frame < 8 { return first }
            if frame < 11 { return second }
            return 45
        case .variable: return frame < 13 ? first : second
        case .flashOne: return frame == 10 ? 255 : first
        case .flashThree, .ntscFlashThree, .filmFlashThree, .variableFlash, .heldBrightShot: return (10..<13).contains(frame) ? 255 : first
        }
    }

    private func pixels(frame: Int) throws -> CVPixelBuffer {
        let width = NumberedMovieFixture.width, height = NumberedMovieFixture.height
        var buffer: CVPixelBuffer?
        guard CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, nil, &buffer) == kCVReturnSuccess,
              let buffer else { throw ProbeError("Could not allocate fixture pixels") }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        let base = CVPixelBufferGetBaseAddress(buffer)!.assumingMemoryBound(to: UInt8.self)
        let bitWidth = NumberedMovieFixture.markerWidth
        for y in 0..<height {
            let row = base.advanced(by: y * CVPixelBufferGetBytesPerRow(buffer))
            for x in 0..<width {
                let value = x < bitWidth * 8 && y < bitWidth
                    ? UInt8(frame & (1 << (x / bitWidth)) != 0 ? 240 : 12)
                    : content(x: x, y: y, frame: frame)
                row[x * 4] = value
                row[x * 4 + 1] = value
                row[x * 4 + 2] = value
                row[x * 4 + 3] = 255
            }
        }
        return buffer
    }

    func write(in directory: URL) async throws -> URL {
        let url = directory.appendingPathComponent(rawValue + ".mov")
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        writer.movieTimeScale = NumberedMovieFixture.timescale
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.jpeg,
            AVVideoWidthKey: NumberedMovieFixture.width, AVVideoHeightKey: NumberedMovieFixture.height
        ])
        input.mediaTimeScale = NumberedMovieFixture.timescale
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input,
            sourcePixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
        guard writer.canAdd(input) else { throw ProbeError("Unsupported fixture codec") }
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? ProbeError("Could not start fixture writer") }
        defer { if writer.status == .writing { writer.cancelWriting() } }
        writer.startSession(atSourceTime: .zero)
        let manifest = timeline
        for (frame, time) in manifest.times.enumerated() {
            let deadline = ContinuousClock.now.advanced(by: .seconds(10))
            while !input.isReadyForMoreMediaData {
                guard writer.status == .writing, ContinuousClock.now < deadline else {
                    throw writer.error ?? ProbeError("Writer stalled at frame \(frame)")
                }
                try await Task.sleep(for: .milliseconds(5))
            }
            guard adaptor.append(try pixels(frame: frame), withPresentationTime: time) else {
                throw writer.error ?? ProbeError("Failed to append frame \(frame)")
            }
        }
        writer.endSession(atSourceTime: manifest.endTime)
        input.markAsFinished()
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? ProbeError("Incomplete fixture") }
        return url
    }
}
