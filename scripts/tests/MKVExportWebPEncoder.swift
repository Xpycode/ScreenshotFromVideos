import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Test stand-in for the app's SDWebImageWebPCoder encoder (not linkable from a standalone swiftc run):
/// converts to sRGB as the app's encoder does, then writes the WebP with Homebrew `cwebp`.
enum WebPEncoder {
    struct Failure: Error, CustomStringConvertible { let description: String }

    static func encode(_ cgImage: CGImage, to url: URL, quality: Double, lossless: Bool) throws {
        let width = cgImage.width, height = cgImage.height
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw Failure(description: "no sRGB context")
        }
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let srgb = context.makeImage() else { throw Failure(description: "no sRGB image") }
        let png = FileManager.default.temporaryDirectory.appendingPathComponent("webp-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: png) }
        guard let destination = CGImageDestinationCreateWithURL(png as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            throw Failure(description: "no PNG destination")
        }
        CGImageDestinationAddImage(destination, srgb, nil)
        guard CGImageDestinationFinalize(destination) else { throw Failure(description: "PNG write failed") }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/opt/homebrew/bin/cwebp")
        process.arguments = (lossless ? ["-lossless"] : ["-q", String(Int(max(0, min(1, quality)) * 100))])
            + ["-quiet", png.path, "-o", url.path]
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw Failure(description: "cwebp exit \(process.terminationStatus)") }
    }
}
