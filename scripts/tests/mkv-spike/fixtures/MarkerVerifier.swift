import CoreGraphics
import Foundation
import ImageIO

/// Independent reader of the direct-MKV fixture marker. It shares no code with
/// generate.py: it decodes images with ImageIO and samples the block code at
/// positions relative to the image size, so a uniformly scaled full-frame image
/// (for example a Retina screenshot of the video surface, cropped to the picture)
/// still reads. Crop window chrome before calling it.
///
/// Layout of the authored 320×240 picture: two rows of 16 cells, 18 px square,
/// starting at (16, 16). Row 0 = sync 1011, track (4 bits, MSB first), ordinal
/// (8 bits, MSB first). Row 1 = the complement of row 0. White = 1, black = 0.
///
/// Usage:
///   marker-verifier read <image>...            print track and ordinal per image
///   marker-verifier expect <list.tsv>          every row must read as expected
///   marker-verifier reject <list.tsv>          every row must NOT read as expected
/// TSV columns: path, track, ordinal, width (0 = any), height (0 = any), label.
/// Exit status: 0 when every image meets the mode's requirement, 1 otherwise, 2 on usage errors.
struct VerifierError: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

struct Marker: Equatable {
    let track: Int
    let ordinal: Int
}

enum MarkerReader {
    static let frameWidth = 320.0, frameHeight = 240.0
    static let cell = 18.0, originX = 16.0, originY = 16.0
    static let sync = [1, 0, 1, 1]

    static func image(at path: String) throws -> CGImage {
        guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
              CGImageSourceGetCount(source) >= 1,
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
        else { throw VerifierError("cannot decode an image at \(path)") }
        return image
    }

    /// Luma (BT.601 weights) of every pixel in sRGB, rendered at the native size.
    static func luma(_ image: CGImage) throws -> [Double] {
        let w = image.width, h = image.height
        var rgba = [UInt8](repeating: 0, count: w * h * 4)
        let drawn = rgba.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8,
                                          bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                          bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
            else { return false }
            context.interpolationQuality = .none
            context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard drawn else { throw VerifierError("cannot render image pixels") }
        return (0..<(w * h)).map { i in
            0.299 * Double(rgba[4 * i]) + 0.587 * Double(rgba[4 * i + 1]) + 0.114 * Double(rgba[4 * i + 2])
        }
    }

    static func read(_ image: CGImage) throws -> Marker {
        let w = image.width, h = image.height
        guard w >= 160, h >= 120, abs(Double(w) * frameHeight - Double(h) * frameWidth) <= Double(w) * frameHeight * 0.01
        else { throw VerifierError("\(w)×\(h) is not a full 4:3 fixture frame") }
        let pixels = try luma(image)
        let sx = Double(w) / frameWidth, sy = Double(h) / frameHeight
        // Average the central 8×8 authored pixels of each cell, away from chroma bleed.
        func cellLuma(_ column: Int, _ row: Int) -> Double {
            let cx = originX + (Double(column) + 0.5) * cell, cy = originY + (Double(row) + 0.5) * cell
            let x0 = Int(((cx - 4) * sx).rounded()), x1 = Int(((cx + 4) * sx).rounded())
            let y0 = Int(((cy - 4) * sy).rounded()), y1 = Int(((cy + 4) * sy).rounded())
            var sum = 0.0, count = 0.0
            for y in y0..<y1 { for x in x0..<x1 { sum += pixels[y * w + x]; count += 1 } }
            return sum / count
        }
        var rows: [[Int]] = [[], []]
        var brightMin = 255.0, darkMax = 0.0
        for row in 0..<2 {
            for column in 0..<16 {
                let value = cellLuma(column, row)
                guard value < 70 || value > 185 else {
                    throw VerifierError("cell (\(column), \(row)) is neither black nor white (luma \(Int(value)))")
                }
                let bit = value > 128 ? 1 : 0
                if bit == 1 { brightMin = min(brightMin, value) } else { darkMax = max(darkMax, value) }
                rows[row].append(bit)
            }
        }
        guard brightMin - darkMax >= 120 else { throw VerifierError("marker contrast too low") }
        guard Array(rows[0].prefix(4)) == sync else { throw VerifierError("sync pattern missing: \(rows[0].prefix(4))") }
        guard zip(rows[0], rows[1]).allSatisfy({ $0 + $1 == 1 }) else {
            throw VerifierError("complement row does not match: \(rows[0]) vs \(rows[1])")
        }
        let value = { (bits: ArraySlice<Int>) in bits.reduce(0) { $0 << 1 | $1 } }
        return Marker(track: value(rows[0][4..<8]), ordinal: value(rows[0][8..<16]))
    }
}

struct Expectation {
    let path: String, marker: Marker, width: Int, height: Int, label: String

    static func load(_ tsv: String) throws -> [Expectation] {
        let text = try String(contentsOfFile: tsv, encoding: .utf8)
        return try text.split(separator: "\n").filter { !$0.hasPrefix("#") }.map { line in
            let f = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            guard f.count == 6, let t = Int(f[1]), let o = Int(f[2]), let w = Int(f[3]), let h = Int(f[4])
            else { throw VerifierError("bad TSV row: \(line)") }
            return Expectation(path: f[0], marker: Marker(track: t, ordinal: o), width: w, height: h, label: f[5])
        }
    }

    /// nil when the image matches; otherwise the reason it does not.
    func mismatch() -> String? {
        do {
            let image = try MarkerReader.image(at: path)
            if width > 0, (image.width, image.height) != (width, height) {
                return "dimensions \(image.width)×\(image.height), expected \(width)×\(height)"
            }
            let found = try MarkerReader.read(image)
            if found != marker {
                return "read track \(found.track) ordinal \(found.ordinal), expected track \(marker.track) ordinal \(marker.ordinal)"
            }
            return nil
        } catch {
            return "\(error)"
        }
    }
}

@main
struct MarkerVerifier {
    static func main() {
        let args = Array(CommandLine.arguments.dropFirst())
        guard args.count >= 2 else {
            FileHandle.standardError.write(Data("usage: marker-verifier read <image>... | expect <tsv> | reject <tsv>\n".utf8))
            exit(2)
        }
        var failures = 0
        switch args[0] {
        case "read":
            for path in args.dropFirst() {
                do {
                    let marker = try MarkerReader.read(try MarkerReader.image(at: path))
                    print("\(path)\ttrack=\(marker.track)\tordinal=\(marker.ordinal)")
                } catch {
                    print("\(path)\tUNREADABLE\t\(error)")
                    failures += 1
                }
            }
        case "expect", "reject":
            let rows: [Expectation]
            do { rows = try Expectation.load(args[1]) } catch { print("FAIL \(error)"); exit(2) }
            let mustMatch = args[0] == "expect"
            for row in rows {
                let reason = row.mismatch()
                if mustMatch, let reason {
                    print("FAIL \(row.label): \(reason) [\(row.path)]"); failures += 1
                } else if !mustMatch, reason == nil {
                    print("FAIL \(row.label): accepted an image that must be rejected [\(row.path)]"); failures += 1
                } else if !mustMatch {
                    print("PASS rejected \(row.label): \(reason!)")
                }
            }
            print("\(failures == 0 ? "PASS" : "FAIL") \(args[0]) \(rows.count - failures)/\(rows.count) [\(args[1])]")
            if rows.isEmpty { failures += 1 }
        default:
            FileHandle.standardError.write(Data("unknown mode \(args[0])\n".utf8)); exit(2)
        }
        exit(failures == 0 ? 0 : 1)
    }
}
