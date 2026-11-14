import Foundation
import AVFoundation
import CoreGraphics

struct MediaAcceptanceError: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}
func requireMedia(_ condition: Bool, _ message: String) throws {
    if !condition { throw MediaAcceptanceError(message) }
}

/// Eight vertical black/white cells encode (zero-based frame ordinal + 1),
/// least-significant bit on the left. Cells span the full height: orientation
/// cannot change the ID. ProRes 4444 avoids temporal compression ambiguity.
/// Media bytes may contain encoder metadata; pixels and PTS are deterministic.
struct ExportMediaFixture {
    let name: String
    let count: Int
    let step: CMTime
    var duration: CMTime { CMTimeMultiply(step, multiplier: Int32(count)) }
    var fps: Float { Float(1 / step.seconds) }
    func time(_ index: Int) -> CMTime { CMTimeMultiply(step, multiplier: Int32(index)) }
    static let cases = [
        ExportMediaFixture(name: "two-seconds-30fps", count: 60, step: CMTime(value: 20, timescale: 600)),
        ExportMediaFixture(name: "twelve-seconds-quarter-fps", count: 3, step: CMTime(value: 2400, timescale: 600))
    ]

    func create(in root: URL) async throws -> URL {
        let url = root.appendingPathComponent(name + ".mov")
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.proRes4444,
            AVVideoWidthKey: 256, AVVideoHeightKey: 128
        ])
        input.mediaTimeScale = 600
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input,
            sourcePixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                                         kCVPixelBufferWidthKey as String: 256,
                                         kCVPixelBufferHeightKey as String: 128])
        try requireMedia(writer.canAdd(input), "Cannot add ProRes input")
        writer.add(input)
        try requireMedia(writer.startWriting(), "Writer start: \(String(describing: writer.error))")
        writer.startSession(atSourceTime: .zero)
        var manifest = "frame_id\tpts_value\tpts_timescale\tseconds\n"
        for index in 0..<count {
            let deadline = Date().addingTimeInterval(30)
            while !input.isReadyForMoreMediaData {
                try requireMedia(writer.status == .writing && Date() < deadline,
                                 "Encoder unavailable/timed out: \(String(describing: writer.error))")
                try await Task.sleep(for: .milliseconds(10))
            }
            var optional: CVPixelBuffer?
            try requireMedia(CVPixelBufferCreate(kCFAllocatorDefault, 256, 128,
                kCVPixelFormatType_32BGRA, nil, &optional) == kCVReturnSuccess, "Pixel buffer allocation")
            guard let buffer = optional else { throw MediaAcceptanceError("Missing buffer") }
            CVPixelBufferLockBaseAddress(buffer, [])
            let bytes = CVPixelBufferGetBaseAddress(buffer)!.assumingMemoryBound(to: UInt8.self)
            let stride = CVPixelBufferGetBytesPerRow(buffer)
            for y in 0..<128 {
                for x in 0..<256 {
                    let value: UInt8 = ((index + 1) >> (x / 32)) & 1 == 1 ? 235 : 16
                    let offset = y * stride + x * 4
                    bytes[offset] = value; bytes[offset + 1] = value; bytes[offset + 2] = value
                    bytes[offset + 3] = 255
                }
            }
            CVPixelBufferUnlockBaseAddress(buffer, [])
            try requireMedia(adaptor.append(buffer, withPresentationTime: time(index)),
                             "Append frame \(index): \(String(describing: writer.error))")
            manifest += "\(index)\t\(time(index).value)\t600\t\(time(index).seconds)\n"
        }
        writer.endSession(atSourceTime: duration)
        input.markAsFinished()
        await writer.finishWriting()
        try requireMedia(writer.status == .completed, "Finish: \(String(describing: writer.error))")
        try manifest.write(to: root.appendingPathComponent(name + "-expected.tsv"), atomically: true, encoding: .utf8)
        // Independently inspect the encoded sample table (no image decoder).
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else {
            throw MediaAcceptanceError("Fixture lacks video track")
        }
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
        reader.add(output)
        try requireMedia(reader.startReading(), "Sample reader start")
        var pts: [CMTime] = []
        while let sample = output.copyNextSampleBuffer() { pts.append(CMSampleBufferGetPresentationTimeStamp(sample)) }
        try requireMedia(reader.status == .completed, "Sample reader failed")
        pts.sort { CMTimeCompare($0, $1) < 0 }
        try requireMedia(pts.count == count, "Encoded sample count \(pts.count) != \(count)")
        for i in pts.indices { try requireMedia(CMTimeCompare(pts[i], time(i)) == 0, "Encoded PTS mismatch at \(i)") }
        return url
    }
}

func mediaPixels(_ image: CGImage) throws -> [UInt8] {
    var pixels = [UInt8](repeating: 0, count: image.width * image.height * 4)
    try pixels.withUnsafeMutableBytes { bytes in
        guard let ctx = CGContext(data: bytes.baseAddress, width: image.width, height: image.height,
            bitsPerComponent: 8, bytesPerRow: image.width * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw MediaAcceptanceError("Cannot normalize image pixels")
        }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    }
    return pixels
}
func mediaFrameID(_ image: CGImage) throws -> Int {
    try requireMedia(image.width == 256 && image.height == 128, "Unexpected fixture dimensions")
    let pixels = try mediaPixels(image)
    var encoded = 0
    for bit in 0..<8 {
        let offset = (64 * 256 + bit * 32 + 16) * 4
        let level = Int(pixels[offset])
        try requireMedia(level < 64 || level > 192, "Ambiguous frame-ID cell \(bit): \(level)")
        if level > 192 { encoded |= 1 << bit }
    }
    return encoded - 1
}
