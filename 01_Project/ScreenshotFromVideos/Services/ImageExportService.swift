//
//  ImageExportService.swift
//  ScreenshotFromVideos
//
//  Distilled from CropBatch/Services/ImageCropService.swift —
//  kept only the PNG writer and text overlay, since this app neither crops
//  nor resizes. Per project decision, the text overlay accepts a
//  pre-formatted string instead of going through CropBatch's
//  TextWatermarkVariable token resolver.
//

import AppKit
import Darwin
import CoreGraphics
import UniformTypeIdentifiers

enum ImageExportError: LocalizedError {
    case failedToCreateDestination
    case failedToWriteImage

    var errorDescription: String? {
        switch self {
        case .failedToCreateDestination: return "Failed to create output file"
        case .failedToWriteImage: return "Failed to write image"
        }
    }
}

enum OverlayPosition: String, CaseIterable {
    case bottomLeft
    case bottomRight
    case topLeft
    case topRight
}

enum ImageExportService {

    /// Constructs a validated destination without touching its contents. Resolve
    /// the parent (not the candidate) so a selected symlink folder remains valid.
    static func validatedURL(folder: URL, basename: String, ext: String) throws -> URL {
        try FilenameTemplater.validateComponent(basename)
        try FilenameTemplater.validateComponent(ext)
        let component = "\(basename).\(ext)"
        try FilenameTemplater.validateComponent(component)
        guard folder.isFileURL else { throw FilenameValidationError.outsideOutputFolder }
        let candidate = folder.appendingPathComponent(component, isDirectory: false)
        let parent = candidate.deletingLastPathComponent().standardizedFileURL.resolvingSymlinksInPath()
        guard parent == folder.standardizedFileURL.resolvingSymlinksInPath() else {
            throw FilenameValidationError.outsideOutputFolder
        }
        return candidate
    }

    /// Existing entries, including dangling symlinks, occupy a filename.
    /// This is not an atomic reservation against concurrent filesystem changes.
    static func nextAvailableURL(folder: URL, basename: String, ext: String) throws -> URL {
        var suffix = 0
        while true {
            let name = suffix == 0 ? basename : "\(basename)_\(suffix)"
            let candidate = try validatedURL(folder: folder, basename: name, ext: ext)
            var info = stat()
            if lstat(candidate.path, &info) != 0 {
                let code = errno
                if code == ENOENT { return candidate }
                throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
            }
            suffix += 1
        }
    }

    /// Writes a CGImage to disk in the requested format. `quality` is honored
    /// only for `format.supportsCompression` (JPEG, HEIC, WebP); ignored for
    /// PNG. `lossless` applies to WebP only. WebP routes through WebPEncoder
    /// (SDWebImageWebPCoder) since ImageIO can't write it on macOS through 26.5.
    static func writeImage(_ cgImage: CGImage, to url: URL, format: ExportFormat, quality: Double, lossless: Bool) throws {
        if format == .webp {
            try WebPEncoder.encode(cgImage, to: url, quality: quality, lossless: lossless)
            return
        }

        guard let destination = CGImageDestinationCreateWithURL(
            url as CFURL,
            format.utType.identifier as CFString,
            1,
            nil
        ) else { throw ImageExportError.failedToCreateDestination }

        var options: [CFString: Any] = [:]
        if format.supportsCompression {
            options[kCGImageDestinationLossyCompressionQuality] = max(0, min(1, quality))
        }
        CGImageDestinationAddImage(destination, cgImage, options.isEmpty ? nil : options as CFDictionary)

        guard CGImageDestinationFinalize(destination) else {
            throw ImageExportError.failedToWriteImage
        }
    }

    /// Burns `text` into a copy of `cgImage` at `position`. Uses a white fill
    /// with a black stroke so the text reads on any background.
    static func applyTextOverlay(
        _ cgImage: CGImage,
        text: String,
        position: OverlayPosition = .bottomLeft,
        fontSize: CGFloat = 36
    ) -> CGImage {
        let width = cgImage.width
        let height = cgImage.height
        let imageSize = CGSize(width: width, height: height)

        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: width,
            pixelsHigh: height,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else { return cgImage }

        guard let ctx = NSGraphicsContext(bitmapImageRep: rep) else { return cgImage }
        let cgContext = ctx.cgContext

        // CGContext is bottom-up; draw(cgImage:in:) already orients the image
        // correctly. No manual flip needed.
        cgContext.draw(cgImage, in: CGRect(origin: .zero, size: imageSize))

        let savedContext = NSGraphicsContext.current
        NSGraphicsContext.current = ctx

        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: fontSize, weight: .semibold),
            .foregroundColor: NSColor.white,
            .strokeColor: NSColor.black,
            .strokeWidth: -3.0
        ]
        let attrString = NSAttributedString(string: text, attributes: attributes)
        let textSize = attrString.size()
        let padding: CGFloat = fontSize * 0.4

        // Bottom-up coordinates: low Y = bottom of image.
        let origin: CGPoint
        switch position {
        case .bottomLeft:
            origin = CGPoint(x: padding, y: padding)
        case .bottomRight:
            origin = CGPoint(x: imageSize.width - textSize.width - padding, y: padding)
        case .topLeft:
            origin = CGPoint(x: padding, y: imageSize.height - textSize.height - padding)
        case .topRight:
            origin = CGPoint(x: imageSize.width - textSize.width - padding,
                             y: imageSize.height - textSize.height - padding)
        }

        attrString.draw(in: CGRect(origin: origin, size: textSize))

        NSGraphicsContext.current = savedContext

        return rep.cgImage ?? cgImage
    }
}

extension ImageExportService {
    typealias Writer = @Sendable (CGImage, URL, ExportFormat, Double, Bool) throws -> Void

    /// Publish only a fully encoded file. Keep the staging file on the same volume.
    static func writeAtomically(_ image: CGImage, to url: URL, request: GroupedExtractionRequest,
                                writer: Writer) throws {
        let scratch = url.deletingLastPathComponent()
            .appendingPathComponent(".\(UUID().uuidString).\(request.format.fileExtension)")
        defer { try? FileManager.default.removeItem(at: scratch) }
        try writer(image, scratch, request.format, request.quality, request.lossless)
        try FileManager.default.moveItem(at: scratch, to: url)
    }
}
