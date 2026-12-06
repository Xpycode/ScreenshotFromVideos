// Usage: swift LegacyOutputCheck.swift <folder containing interval/ and manual/>
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

struct VerificationError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
    init(_ message: String) { self.message = message }
}

func frameID(in url: URL, format: UTType) throws -> Int {
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
          CGImageSourceGetType(source) == format.identifier as CFString,
          CGImageSourceGetCount(source) == 1,
          let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
          image.width == 192, image.height == 128 else {
        throw VerificationError("Expected one 192×128 \(format.identifier) image in \(url.path)")
    }

    guard let canvas = CGContext(data: nil, width: 192, height: 128, bitsPerComponent: 8,
                                 bytesPerRow: 192, space: CGColorSpaceCreateDeviceGray(),
                                 bitmapInfo: CGImageAlphaInfo.none.rawValue),
          let pixels = canvas.data?.assumingMemoryBound(to: UInt8.self) else {
        throw VerificationError("Could not allocate a grayscale bitmap")
    }
    canvas.draw(image, in: CGRect(x: 0, y: 0, width: 192, height: 128))
    // ID zero has eight dark bits. Verify the fixture's gray background as
    // well, so a blank black image cannot be mistaken for an exported frame.
    let background = pixels[6 * canvas.bytesPerRow + 102]
    guard (36...85).contains(background) else {
        throw VerificationError("Missing fixture background in \(url.path), gray value \(background)")
    }
    var id = 0
    for bit in 0..<8 {
        let value = pixels[6 * canvas.bytesPerRow + 12 * bit + 6]
        guard value < 35 || value > 205 else {
            throw VerificationError("Unreadable bit \(bit) in \(url.path), gray value \(value)")
        }
        if value > 205 { id |= 1 << bit }
    }
    return id
}

func checkOutputs(root: URL) throws {
    for (mode, expectedIDs) in [("interval", [0, 10, 20]), ("manual", [0, 27])] {
        let folder = root.appendingPathComponent(mode)
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent != ".DS_Store" }
        guard files.count == expectedIDs.count * 2 else {
            throw VerificationError("Expected \(expectedIDs.count * 2) files in \(folder.path), found \(files.count)")
        }
        for (ext, format) in [("png", UTType.png), ("webp", UTType.webP)] {
            let sorted = files.filter { $0.pathExtension == ext }.sorted { $0.lastPathComponent < $1.lastPathComponent }
            let ids = try sorted.map { try frameID(in: $0, format: format) }
            guard ids == expectedIDs else {
                throw VerificationError("\(mode) \(ext) expected \(expectedIDs), decoded \(ids)")
            }
            print("PASS \(mode) \(format.identifier), \(ids.count) files at 192×128, pixel IDs \(ids)")
        }
    }
}

do {
    guard CommandLine.arguments.count == 2 else {
        throw VerificationError("Usage: swift LegacyOutputCheck.swift <folder containing interval/ and manual/>")
    }
    try checkOutputs(root: URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true))
} catch {
    FileHandle.standardError.write(Data("FAIL \(error.localizedDescription)\n".utf8))
    exit(1)
}
