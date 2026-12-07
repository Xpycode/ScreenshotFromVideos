import CoreGraphics
import Foundation
import ImageIO

/// Independent reader of the direct-MKV fixture marker and colour patches
/// (plan task 1.3; started from the spike's verifier, which stays frozen).
/// It shares no code with generate.py: it decodes files with ImageIO, renders
/// them into sRGB and samples at positions relative to the image size, so a
/// uniformly scaled full-frame image (for example a Retina screenshot of the
/// video surface, cropped to the picture) still reads. Crop window chrome first.
///
/// Inputs are files only: PNG, JPEG, HEIC, WebP, TIFF and pasteboard dumps
/// (raw `public.tiff` / `public.png` bytes saved to a file, any or no
/// extension). ImageIO detects the format from the bytes, not the name.
///
/// Marker layout of the upright 320×240 display picture: two rows of 16 cells,
/// 18 px square, starting at (16, 16). Row 0 = sync 1011, track (4 bits, MSB
/// first), ordinal (8 bits, MSB first). Row 1 = the complement of row 0.
/// White = 1, black = 0. A sideways or upside-down picture fails the aspect or
/// sync check, so orientation is verified along with identity.
///
/// Usage:
///   marker-verifier read <image>...            print format, size, track and ordinal per image
///   marker-verifier expect <list.tsv>          every row must read as expected
///   marker-verifier reject <list.tsv>          every row must NOT read as expected
///   marker-verifier patches-expect <list.tsv>  every image's patches must be within tolerance
///   marker-verifier patches-reject <list.tsv>  every image must miss at least one patch
/// Marker TSV columns: path, track, ordinal, width (0 = any), height (0 = any), label.
/// Patch TSV columns: path, label, name, x, y, w, h, r, g, b, tolerance — the
/// rectangle in pixels of the 320×240 reference picture, scaled to the image;
/// rows sharing path and label form one image check.
/// Exit status: 0 when every image meets the mode's requirement, 1 otherwise, 2 on usage errors.
struct VerifierError: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

struct Marker: Equatable {
    let track: Int
    let ordinal: Int
}

/// An image rendered into 8-bit sRGB RGBA at its native size.
struct RGBImage {
    let width: Int, height: Int, format: String
    let rgba: [UInt8]

    init(path: String) throws {
        guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
              CGImageSourceGetCount(source) >= 1,
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
        else { throw VerifierError("cannot decode an image at \(path)") }
        format = (CGImageSourceGetType(source) as String?) ?? "unknown"
        let w = image.width, h = image.height
        width = w
        height = h
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8,
                                          bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                          bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
            else { return false }
            context.interpolationQuality = .none
            context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard drawn else { throw VerifierError("cannot render image pixels") }
        rgba = pixels
    }

    /// Mean sRGB of a rectangle given in reference-picture pixels.
    func mean(x: Double, y: Double, w: Double, h: Double) -> (Double, Double, Double) {
        let sx = Double(width) / MarkerReader.frameWidth, sy = Double(height) / MarkerReader.frameHeight
        let x0 = Int((x * sx).rounded()), x1 = Int(((x + w) * sx).rounded())
        let y0 = Int((y * sy).rounded()), y1 = Int(((y + h) * sy).rounded())
        var r = 0.0, g = 0.0, b = 0.0, n = 0.0
        for py in y0..<y1 {
            for px in x0..<x1 {
                let i = 4 * (py * width + px)
                r += Double(rgba[i]); g += Double(rgba[i + 1]); b += Double(rgba[i + 2]); n += 1
            }
        }
        return (r / n, g / n, b / n)
    }

    /// The reference picture is 4:3; anything else (for example a picture shown
    /// without its rotation) is not a full display frame.
    func requireFullFrame() throws {
        let w = Double(width), h = Double(height)
        guard width >= 160, height >= 120,
              abs(w * MarkerReader.frameHeight - h * MarkerReader.frameWidth) <= w * MarkerReader.frameHeight * 0.01
        else { throw VerifierError("\(width)×\(height) is not a full upright 4:3 fixture frame") }
    }
}

enum MarkerReader {
    static let frameWidth = 320.0, frameHeight = 240.0
    static let cell = 18.0, originX = 16.0, originY = 16.0
    static let sync = [1, 0, 1, 1]

    static func read(_ image: RGBImage) throws -> Marker {
        try image.requireFullFrame()
        // Luma (BT.601 weights) of the central 8×8 authored pixels of each cell, away from chroma bleed.
        func cellLuma(_ column: Int, _ row: Int) -> Double {
            let cx = originX + (Double(column) + 0.5) * cell, cy = originY + (Double(row) + 0.5) * cell
            let (r, g, b) = image.mean(x: cx - 4, y: cy - 4, w: 8, h: 8)
            return 0.299 * r + 0.587 * g + 0.114 * b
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

func tsvRows(_ tsv: String, columns: Int) throws -> [[String]] {
    let text = try String(contentsOfFile: tsv, encoding: .utf8)
    return try text.split(separator: "\n").filter { !$0.hasPrefix("#") }.map { line in
        let f = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
        guard f.count == columns else { throw VerifierError("bad TSV row (want \(columns) columns): \(line)") }
        return f
    }
}

struct Expectation {
    let path: String, marker: Marker, width: Int, height: Int, label: String

    static func load(_ tsv: String) throws -> [Expectation] {
        try tsvRows(tsv, columns: 6).map { f in
            guard let t = Int(f[1]), let o = Int(f[2]), let w = Int(f[3]), let h = Int(f[4])
            else { throw VerifierError("bad TSV row: \(f)") }
            return Expectation(path: f[0], marker: Marker(track: t, ordinal: o), width: w, height: h, label: f[5])
        }
    }

    /// nil when the image matches; otherwise the reason it does not.
    func mismatch() -> String? {
        do {
            let image = try RGBImage(path: path)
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

struct PatchCheck {
    struct Patch { let name: String; let x, y, w, h: Double; let rgb: [Double]; let tolerance: Double }
    let path: String, label: String
    var patches: [Patch]

    static func load(_ tsv: String) throws -> [PatchCheck] {
        var checks: [PatchCheck] = []
        for f in try tsvRows(tsv, columns: 11) {
            let n = f[3...].compactMap(Double.init)
            guard n.count == 8 else { throw VerifierError("bad patch row: \(f)") }
            let patch = Patch(name: f[2], x: n[0], y: n[1], w: n[2], h: n[3], rgb: [n[4], n[5], n[6]], tolerance: n[7])
            if let last = checks.indices.last, checks[last].path == f[0], checks[last].label == f[1] {
                checks[last].patches.append(patch)
            } else {
                checks.append(PatchCheck(path: f[0], label: f[1], patches: [patch]))
            }
        }
        return checks
    }

    /// Per-patch report lines and whether every patch was within tolerance.
    func evaluate() -> (ok: Bool, detail: String) {
        do {
            let image = try RGBImage(path: path)
            try image.requireFullFrame()
            var ok = true, parts: [String] = []
            for p in patches {
                let (r, g, b) = image.mean(x: p.x, y: p.y, w: p.w, h: p.h)
                let delta = zip([r, g, b], p.rgb).map { abs($0 - $1) }.max()!
                let pass = delta <= p.tolerance
                ok = ok && pass
                parts.append(String(format: "%@ %.0f,%.0f,%.0f Δ%.1f/%g%@", p.name, r, g, b, delta, p.tolerance, pass ? "" : " OUT"))
            }
            return (ok, parts.joined(separator: "; "))
        } catch {
            return (false, "\(error)")
        }
    }
}

@main
struct MarkerVerifier {
    static func main() {
        let args = Array(CommandLine.arguments.dropFirst())
        guard args.count >= 2 else {
            FileHandle.standardError.write(Data(
                "usage: marker-verifier read <image>... | expect|reject|patches-expect|patches-reject <tsv>\n".utf8))
            exit(2)
        }
        var failures = 0, total = 0
        switch args[0] {
        case "read":
            for path in args.dropFirst() {
                total += 1
                do {
                    let image = try RGBImage(path: path)
                    let marker = try MarkerReader.read(image)
                    print("\(path)\t\(image.format)\t\(image.width)x\(image.height)\ttrack=\(marker.track)\tordinal=\(marker.ordinal)")
                } catch {
                    print("\(path)\tUNREADABLE\t\(error)")
                    failures += 1
                }
            }
        case "expect", "reject":
            let rows: [Expectation]
            do { rows = try Expectation.load(args[1]) } catch { print("FAIL \(error)"); exit(2) }
            let mustMatch = args[0] == "expect"
            total = rows.count
            for row in rows {
                let reason = row.mismatch()
                if mustMatch, let reason {
                    print("FAIL \(row.label): \(reason) [\(row.path)]"); failures += 1
                } else if mustMatch {
                    print("PASS \(row.label)")
                } else if reason == nil {
                    print("FAIL \(row.label): accepted an image that must be rejected [\(row.path)]"); failures += 1
                } else {
                    print("PASS rejected \(row.label): \(reason!)")
                }
            }
        case "patches-expect", "patches-reject":
            let checks: [PatchCheck]
            do { checks = try PatchCheck.load(args[1]) } catch { print("FAIL \(error)"); exit(2) }
            let mustPass = args[0] == "patches-expect"
            total = checks.count
            for check in checks {
                let (ok, detail) = check.evaluate()
                if ok == mustPass {
                    print("PASS \(mustPass ? "" : "rejected ")\(check.label): \(detail)")
                } else {
                    print("FAIL \(check.label): \(mustPass ? "outside tolerance" : "accepted an image that must be rejected"): \(detail) [\(check.path)]")
                    failures += 1
                }
            }
        default:
            FileHandle.standardError.write(Data("unknown mode \(args[0])\n".utf8)); exit(2)
        }
        print("\(failures == 0 ? "PASS" : "FAIL") \(args[0]) \(total - failures)/\(total)")
        if total == 0 { failures += 1 }
        exit(failures == 0 ? 0 : 1)
    }
}
