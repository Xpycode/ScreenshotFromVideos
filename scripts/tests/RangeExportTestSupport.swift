import CoreGraphics
import Foundation

struct ExportCheckError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

func checkExport(_ condition: Bool, _ message: String) throws {
    if !condition { throw ExportCheckError(message) }
}

/// Sample the rendered CGImage, using the same operation on each engine's output.
func grayPixels(_ image: CGImage, width: Int, height: Int) throws -> [UInt8] {
    var bytes = [UInt8](repeating: 0, count: width * height)
    try bytes.withUnsafeMutableBytes { pixels in
        guard let context = CGContext(data: pixels.baseAddress, width: width, height: height,
            bitsPerComponent: 8, bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
            bitmapInfo: CGImageAlphaInfo.none.rawValue) else { throw ExportCheckError("Cannot sample CGImage") }
        context.interpolationQuality = .none
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
    }
    return bytes
}

func exportedFrameID(_ image: CGImage) throws -> Int {
    let bytes = try grayPixels(image, width: 16, height: 11)
    return (0..<8).reduce(0) { $0 | (bytes[$1] > 128 ? 1 << $1 : 0) }
}
