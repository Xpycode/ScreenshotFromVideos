import CoreGraphics
import Foundation

// Standalone swiftc tests exercise ImageIO writes. The app links the real SPM WebP encoder.
enum WebPEncoder {
    static func encode(_ image: CGImage, to url: URL, quality: Double, lossless: Bool) throws {
        throw ExportCheckError("WebP requires the app target")
    }
}
