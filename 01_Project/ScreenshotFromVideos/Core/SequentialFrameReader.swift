import AVFoundation
import CoreImage
import VideoToolbox

extension FrameExtractor {
    /// One presentation-order pass, requested in increasing source order. Keep the next
    /// sample when a planned timestamp is absent so later exact matches can still export.
    final class SequentialReader {
        private let reader: AVAssetReader
        private let output: AVAssetReaderTrackOutput
        private let emptyEdits: [CMTimeRange]
        private let transform: CGAffineTransform
        private let context: CIContext?
        private var lookahead: CMSampleBuffer?
        let nominalFPS: Float

        init(source: URL, firstTime: CMTime) async throws {
            let asset = AVURLAsset(url: source, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
            guard let track = try await asset.loadTracks(withMediaType: .video).first else {
                throw VideoMetadataError.noVideoTrack
            }
            let rate = try await track.load(.nominalFrameRate)
            nominalFPS = rate > 0 ? rate : 30
            emptyEdits = try await track.load(.segments).filter(\.isEmpty).map(\.timeMapping.target)
            let preferred = try await track.load(.preferredTransform)
            // Track coordinates grow downwards. Core Image coordinates grow upwards.
            // Cropping to the transformed extent also normalizes the translated origin.
            transform = CGAffineTransform(a: preferred.a, b: -preferred.b, c: -preferred.c, d: preferred.d, tx: 0, ty: 0)
            context = transform.isIdentity ? nil : CIContext()
            reader = try AVAssetReader(asset: asset)
            output = AVAssetReaderTrackOutput(track: track, outputSettings: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
            ])
            output.alwaysCopiesSampleData = false
            guard reader.canAdd(output) else { throw SourceFrameIndex.ReadError.incomplete }
            reader.add(output)
            // A clipped leading sample can be timestamped at the reader's start. Seek just
            // before the requested frame so such a partial sample cannot impersonate it.
            let start = max(.zero, firstTime - CMTime(value: 1, timescale: firstTime.timescale))
            reader.timeRange = CMTimeRange(start: start, duration: .positiveInfinity)
            try Task.checkCancellation()
            guard reader.startReading() else { throw reader.error ?? SourceFrameIndex.ReadError.incomplete }
        }

        func close() {
            if reader.status == .reading { reader.cancelReading() }
        }

        func image(for frame: SourceFrameIndex.Frame) throws -> CGImage {
            while true {
                try Task.checkCancellation()
                guard let sample = lookahead ?? output.copyNextSampleBuffer() else {
                    if reader.status != .completed { throw reader.error ?? SourceFrameIndex.ReadError.incomplete }
                    break
                }
                lookahead = nil
                let time = sample.outputPresentationTimeStamp
                let attachment = (CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false)
                    as? [[CFString: Any]])?.first
                guard time.isNumeric, let buffer = sample.imageBuffer,
                      attachment?[kCMSampleAttachmentKey_DoNotDisplay] as? Bool != true,
                      !emptyEdits.contains(where: { $0.containsTime(time) }) else { continue }
                if time < frame.presentationTime { continue }
                if time > frame.presentationTime {
                    lookahead = sample
                    break
                }

                var decoded: CGImage?
                guard VTCreateCGImageFromCVPixelBuffer(buffer, options: nil, imageOut: &decoded) == noErr,
                      let decoded else { throw ImageExportError.failedToCreateDestination }
                guard let context else { return decoded }
                let oriented = CIImage(cgImage: decoded).transformed(by: transform)
                guard let image = context.createCGImage(oriented, from: oriented.extent,
                    format: .RGBA8, colorSpace: decoded.colorSpace) else { throw ImageExportError.failedToCreateDestination }
                return image
            }
            throw MissingFrame(ordinal: frame.ordinal)
        }

        private struct MissingFrame: LocalizedError {
            let ordinal: Int
            var errorDescription: String? { "No decoded image at the indexed time for frame \(ordinal)." }
        }
    }
}
