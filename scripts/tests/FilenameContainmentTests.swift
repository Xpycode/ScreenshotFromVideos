import Foundation
import CoreMedia
import CoreGraphics

// This harness enters at the production destination boundary. The integrated
// decoder/preflight behavior is covered by the Wave 2 pipeline harness.
// No app startup or WebP dependency; PNG writes use the production ImageIO path.
enum WebPEncoder {
    static func encode(_ image: CGImage, to url: URL, quality: Double, lossless: Bool) throws {
        fatalError("WebP must not run in this harness")
    }
}

@main
struct FilenameContainmentTests {
    static func main() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("filename-containment-\(UUID().uuidString)")
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let folder = root.appendingPathComponent("output")
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        var failures = 0
        func check(_ condition: Bool, _ message: String) {
            if !condition { print("FAIL: \(message)"); failures += 1 }
        }
        let context = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8,
                                bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let image = context.makeImage()!
        let patterns = ["../{counter}", root.appendingPathComponent("absolute").path,
                        "foo/{counter}", "", ".", "..", "bad:name", "bad\0name", "bad\nname", "bad\tname", "bad\u{7f}name", "{name}"]
        for pattern in patterns {
            var templater = FilenameTemplater()
            templater.pattern = pattern
            let basename = templater.filename(originalName: "unsafe/name", index: 0, time: .zero, fps: 30)
            var rejected = false
            do {
                let url = try ImageExportService.nextAvailableURL(folder: folder, basename: basename, ext: "png")
                try ImageExportService.writeImage(image, to: url, format: .png, quality: 1, lossless: true)
            } catch is FilenameValidationError { rejected = true }
            catch { check(false, "unexpected error for invalid name: \(error)") }
            check(rejected, "unsafe expansion accepted: \(pattern.debugDescription)")
        }
        check(try fm.contentsOfDirectory(atPath: folder.path).isEmpty, "invalid names wrote images")
        check(!fm.fileExists(atPath: root.appendingPathComponent("0001.png").path), "traversal wrote outside selected folder")
        // Quantization can produce repeated requested times. Both failures and
        // successes consume an ordinal; out-of-order callbacks retain identity.
        let one = CMTime(value: 1, timescale: 600)
        var ordinals = ExtractionPipeline.RequestOrdinals(times: [.zero, .zero, one])
        check(ordinals.take(for: one) == 2, "out-of-order request ordinal")
        check(ordinals.take(for: .zero) == 0, "first equal request ordinal (failed decode)")
        check(ordinals.take(for: .zero) == 1, "second equal request ordinal (successful decode)")
        check(ordinals.take(for: .zero) == nil, "extra callback consumed an ordinal")
        // Normal tokens, Unicode and spaces remain exact; all writes are in root.
        var templater = FilenameTemplater()
        templater.pattern = "{name}_{counter}_{index}_{timecode}_{frame}_{seconds}"
        let name = templater.filename(originalName: "日本 café clip", index: 2,
                                      time: CMTime(seconds: 1.5, preferredTimescale: 600), fps: 30)
        check(name == "日本 café clip_0003_3_00-00-01-15_0045_00-01-500", "normal tokens changed: \(name)")
        let first = try ImageExportService.nextAvailableURL(folder: folder, basename: name, ext: "png")
        try ImageExportService.writeImage(image, to: first, format: .png, quality: 1, lossless: true)
        let second = try ImageExportService.nextAvailableURL(folder: folder, basename: name, ext: "png")
        check(second.lastPathComponent == name + "_1.png", "regular file collision")
        try fm.createSymbolicLink(at: second, withDestinationURL: first)
        let third = try ImageExportService.nextAvailableURL(folder: folder, basename: name, ext: "png")
        check(third.lastPathComponent == name + "_2.png", "existing symlink collision")
        try fm.createSymbolicLink(at: third, withDestinationURL: root.appendingPathComponent("missing"))
        let fourth = try ImageExportService.nextAvailableURL(folder: folder, basename: name, ext: "png")
        check(fourth.lastPathComponent == name + "_3.png", "dangling symlink collision")
        let selectedLink = root.appendingPathComponent("selected-link")
        try fm.createSymbolicLink(at: selectedLink, withDestinationURL: folder)
        let linked = try ImageExportService.nextAvailableURL(folder: selectedLink, basename: name, ext: "png")
        check(linked.lastPathComponent == fourth.lastPathComponent, "symlink folder collision")
        check(linked.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL == folder.resolvingSymlinksInPath().standardizedFileURL,
              "candidate parent escapes selected folder")
        try ImageExportService.writeImage(image, to: linked, format: .png, quality: 1, lossless: true)
        check(fm.fileExists(atPath: fourth.path), "valid symlink selection cannot write")
        for badExtension in ["", ".", "..", "../png", "png/jpg", "png:jpg", "png\0"] {
            do {
                _ = try ImageExportService.nextAvailableURL(folder: folder, basename: "valid", ext: badExtension)
                check(false, "invalid extension accepted")
            } catch is FilenameValidationError { }
        }
        do {
            _ = try ImageExportService.validatedURL(folder: URL(string: "https://example.com/output")!, basename: "valid", ext: "png")
            check(false, "non-file output accepted")
        } catch FilenameValidationError.outsideOutputFolder { }
        if failures > 0 { exit(1) }
        print("PASS: filename containment; invalid expansions, PNG writes, tokens, file/symlink collisions, selected symlink folder")
    }
}
