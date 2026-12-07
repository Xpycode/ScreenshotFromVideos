import AppKit
import ImageIO

/// Makes pasteboard-dump test files without touching any pasteboard.
///
/// The app's Copy puts `NSImage(cgImage:size: .zero)` on the pasteboard with
/// `writeObjects`, which offers the image as `public.tiff`. A pasteboard read
/// saved to disk is those TIFF bytes. This tool builds the same NSImage from a
/// decoded picture and writes its `tiffRepresentation` to a file, so the
/// marker verifier can be proven on the bytes a clipboard check would save.
///
/// Usage: pasteboard-dump <in-image> <out-file>   (out-file may have any or no extension)
@main
struct PasteboardDump {
    static func main() {
        let args = Array(CommandLine.arguments.dropFirst())
        guard args.count == 2 else {
            FileHandle.standardError.write(Data("usage: pasteboard-dump <in-image> <out-file>\n".utf8)); exit(2)
        }
        guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: args[0]) as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
        else { FileHandle.standardError.write(Data("cannot decode \(args[0])\n".utf8)); exit(1) }
        guard let tiff = NSImage(cgImage: image, size: .zero).tiffRepresentation else {
            FileHandle.standardError.write(Data("no TIFF representation for \(args[0])\n".utf8)); exit(1)
        }
        do { try tiff.write(to: URL(fileURLWithPath: args[1])) } catch {
            FileHandle.standardError.write(Data("cannot write \(args[1]): \(error)\n".utf8)); exit(1)
        }
        print("pasteboard dump \(image.width)x\(image.height) \(tiff.count) bytes -> \(args[1])")
    }
}
