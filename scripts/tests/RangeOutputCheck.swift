import AVFoundation
import CryptoKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

@main
struct RangeOutputCheck {
    static func main() async {
        do {
            try await run()
        } catch {
            FileHandle.standardError.write(Data("FAIL \(error.localizedDescription)\n".utf8))
            exit(1)
        }
    }

    /// Reject excess visible or hidden outputs, including orphaned staging files.
    /// Finder can leave .DS_Store when Show in Finder is used.
    static func names(in directory: URL) throws -> Set<String> {
        let values = try directory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        try checkExport(values.isDirectory == true && values.isSymbolicLink != true,
                        "Expected an export directory at \(directory.path)")
        return Set(try FileManager.default.contentsOfDirectory(atPath: directory.path)).subtracting([".DS_Store"])
    }

    static func expectContents(_ expected: Set<String>, in folder: URL) throws {
        let found = try names(in: folder)
        try checkExport(found == expected, "\(folder.path) missing \(expected.subtracting(found).sorted()), unexpected \(found.subtracting(expected).sorted())")
    }

    static func pixels(in url: URL) throws -> CGImage {
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true,
              let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              CGImageSourceGetType(source) == UTType.png.identifier as CFString,
              CGImageSourceGetCount(source) == 1, let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
        else { throw ExportCheckError("Expected one PNG image at \(url.path)") }
        return image
    }

    static func markerID(_ image: CGImage, rotation: Int) throws -> Int {
        let w = image.width, h = image.height
        try checkExport((w, h) == (rotation == 90 ? (128, 192) : (192, 128)), "Wrong image dimensions \(w)×\(h)")
        let bytes = try grayPixels(image, width: w, height: h)
        // Zero uses eight dark blocks. Require contrast with the surrounding
        // fixture so a solid black image cannot be accepted as frame zero.
        let background = Int(bytes[(h / 2) * w + w / 2])
        var ordinal = 0
        for bit in 0..<8 {
            let center = 12 * bit + 6
            let (x, y) = rotation == 90 ? (w - 1 - 6, center) : (center, 6)
            let value = bytes[y * w + x]
            try checkExport(value < 35 || value > 205, "Missing binary marker at (\(x), \(y)), got \(value)")
            try checkExport(abs(Int(value) - background) >= 15,
                            "Marker at (\(x), \(y)) is indistinguishable from its background")
            if value > 128 { ordinal |= 1 << bit }
        }
        return ordinal
    }

    /// Format directly from the authored rational PTS, independently of the app.
    static func sourceLabel(ticks: Int64, scale: Int32) -> String {
        let ms = CMTime(value: ticks, timescale: scale).convertScale(1_000, method: .roundTowardZero).value
        if ms >= 3_600_000 {
            return String(format: "%02lld:%02lld:%02lld.%03lld", ms / 3_600_000, ms / 60_000 % 60, ms / 1_000 % 60, ms % 1_000)
        }
        return String(format: "%02lld:%02lld.%03lld", ms / 60_000, ms / 1_000 % 60, ms % 1_000)
    }

    /// Compare the actual burned glyphs to the correctly formatted source timestamp
    /// on a separate, zero-tolerance decode, rendered with the same system font.
    static func checkOverlay(_ image: CGImage, reference: CGImage, percent: Double, label: String) throws {
        let w = image.width, h = image.height
        try checkExport(reference.width == w && reference.height == h, "Reference image dimensions differ")
        let annotated = ImageExportService.applyTextOverlay(reference, text: label, position: .bottomLeft,
                                                           fontSize: CGFloat(h) * percent / 100)
        let actual = try grayPixels(image, width: w, height: h)
        let expected = try grayPixels(annotated, width: w, height: h)
        let plain = try grayPixels(reference, width: w, height: h)
        // The entire bottom quarter has a uniform background in the authored fixture.
        // Compare ink intensities relative to the background to cancel decoder colour offsets.
        let actualBackground = Int(actual.last!)
        let expectedBackground = Int(expected.last!)
        var inkPixels = 0
        var maxInkDifference = 0
        for pixel in (h * 3 / 4 * w)..<(h * w) {
            let a = Int(actual[pixel]) - actualBackground
            let e = Int(expected[pixel]) - expectedBackground
            if abs(Int(expected[pixel]) - Int(plain[pixel])) > 25 { inkPixels += 1 }
            maxInkDifference = max(maxInkDifference, abs(a - e))
        }
        try checkExport(inkPixels > 20 && maxInkDifference <= 12,
                        "Burned timestamp differs from \(label) (\(inkPixels) ink pixels, maximum difference \(maxInkDifference))")
    }

    static func run() async throws {
        let args = CommandLine.arguments
        let manifestURL = URL(fileURLWithPath: args[1])
        let sourceDir = manifestURL.deletingLastPathComponent()
        let root = URL(fileURLWithPath: args[2], isDirectory: true)
        let manifest = try JSONDecoder().decode(RangeOutputManifest.self, from: Data(contentsOf: manifestURL))
        try checkExport(manifest.timescale > 0 && !manifest.ticks.isEmpty && manifest.ticks[0] >= 0 &&
                        zip(manifest.ticks, manifest.ticks.dropFirst()).allSatisfy(<) &&
                        (manifest.rotation == 0 || manifest.rotation == 90) &&
                        manifest.interval > 0 && !manifest.selections.isEmpty,
                        "Invalid authored timeline, rotation or range interval")
        if let percent = manifest.bottomLeftFontPercent {
            try checkExport((1.0...8.0).contains(percent), "Overlay font percentage must be 1 through 8")
        }
        let selections = manifest.selections.sorted { ($0.first, $0.last) < ($1.first, $1.last) }
        let movie = sourceDir.appendingPathComponent(manifest.movie)
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: movie))
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        let repetitions = manifest.firstExportReceipt == nil ? 1 : 2
        let baseNames = selections.indices.map { String(format: "Scene %03d", $0 + 1) }
        var groups = baseNames
        if repetitions == 2 { groups += baseNames.map { "\($0) (2)" } }
        try expectContents(Set(groups), in: root)
        var firstHashes: [String: String] = [:]
        var total = 0

        for (index, group) in groups.enumerated() {
            let range = selections[index % selections.count]
            try checkExport(range.first >= 0 && range.first <= range.last && range.last < manifest.ticks.count,
                            "Range \(range.first)–\(range.last) extends outside the fixture")
            let ordinals = Array(stride(from: range.first, through: range.last, by: manifest.interval))
            let files = ordinals.indices.map { String(format: "%04d.png", $0 + 1) }
            let folder = root.appendingPathComponent(group)
            try expectContents(Set(files), in: folder)
            var labels: [String] = []
            for (file, ordinal) in zip(files, ordinals) {
                let key = "\(group)/\(file)"
                let url = folder.appendingPathComponent(file)
                do {
                    let image = try pixels(in: url)
                    let actualID = try markerID(image, rotation: manifest.rotation)
                    try checkExport(actualID == ordinal, "Expected frame \(ordinal), read \(actualID) in the image")
                    if let percent = manifest.bottomLeftFontPercent {
                        let time = CMTime(value: manifest.ticks[ordinal], timescale: manifest.timescale)
                        let (reference, actualTime) = try await generator.image(at: time)
                        try checkExport(actualTime == time, "Reference decoder returned \(actualTime), expected \(time)")
                        let label = sourceLabel(ticks: manifest.ticks[ordinal], scale: manifest.timescale)
                        try checkOverlay(image, reference: reference, percent: percent, label: label)
                        labels.append(label)
                    }
                    if index < selections.count {
                        firstHashes[key] = SHA256.hash(data: try Data(contentsOf: url)).map { String(format: "%02x", $0) }.joined()
                    }
                } catch { throw ExportCheckError("\(key): \(error.localizedDescription)") }
            }
            total += files.count
            let overlay = labels.isEmpty ? "" : " | source overlays: \(labels.joined(separator: ", "))"
            print("PASS \(group): \(files.count) sequential PNGs, pixel IDs \(ordinals)\(overlay)")
        }
        if let filename = manifest.firstExportReceipt {
            let receipt = try JSONDecoder().decode([String: String].self,
                from: Data(contentsOf: sourceDir.appendingPathComponent(filename)))
            try checkExport(receipt == firstHashes, "Original files differ from their pre-repeat SHA-256 receipt")
            print("PASS \(firstHashes.count) original file hashes preserved after repeat")
        }
        if args.count == 5 {
            guard repetitions == 1 else { throw ExportCheckError("Save the receipt before the repeat export") }
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(firstHashes).write(to: URL(fileURLWithPath: args[4]), options: .withoutOverwriting)
        }
        print("PASS \(groups.count) folders, \(total) files")
    }
}
