//
//  MKVBackend.swift
//  ScreenshotFromVideos
//
//  Opens Matroska files through the bundled FFmpeg (direct-MKV task 2.1). Only the selected
//  local file is read: the Matroska demuxer is forced (no probing, so a playlist or other
//  container renamed .mkv is never interpreted), the protocol whitelist is `file`, and
//  linked segments or other external references are never followed.
//
//  Track rule: the default H.264 8-bit moving-picture track, else the first one in file order;
//  cover art (attached pictures) is ignored. A clip whose moving pictures are all in another
//  codec or bit depth throws `unsupportedCodec` naming it; audio alone throws `audioOnly`.
//
//  A file that is cut short or damaged part-way (for example a recording that stopped when the
//  recorder crashed) opens, and its index holds the readable pictures before the damage, each
//  read exactly; `MKVClip.indexReport?.truncated` says so. Damage before any picture is
//  `unreadable`.
//

import Foundation

struct MKVBackend: MediaBackend {
    /// File extensions handled without looking inside the file.
    static let fileExtensions: Set<String> = ["mkv", "webm"]
    /// Extensions AVFoundation opens; never sniffed for the EBML magic.
    static let nativeExtensions: Set<String> = ["mp4", "mov", "m4v"]

    /// Per-reader bound on decoded-picture memory; nil chooses one from the picture size.
    var cacheLimitBytes: Int?

    init(cacheLimitBytes: Int? = nil) {
        self.cacheLimitBytes = cacheLimitBytes
    }

    /// The default bound: room for eight full-size RGBA pictures, and never less than 64 MiB.
    static func defaultCacheLimit(for stream: MKVStreamInfo) -> Int {
        let picture = max(stream.displayWidth * stream.displayHeight, stream.track.codedWidth * stream.track.codedHeight) * 4
        return max(64 << 20, 8 * picture)
    }

    func canOpen(_ url: URL) -> Bool {
        guard url.isFileURL else { return false }
        let fileExtension = url.pathExtension.lowercased()
        if Self.fileExtensions.contains(fileExtension) { return true }
        // AVFoundation owns these; no need to open the file on the main actor to look for the EBML magic.
        if Self.nativeExtensions.contains(fileExtension) { return false }
        return Self.hasEBMLSignature(url)
    }

    func open(_ url: URL, generation: UUID) async throws -> any MediaClip {
        try await openClip(url, generation: generation)
    }

    /// `open` with the concrete clip type.
    func openClip(_ url: URL, generation: UUID) async throws -> MKVClip {
        guard url.isFileURL else { throw MediaOpenError.unreadable("only local files can be opened") }
        try Task.checkCancellation()
        let probe = MKVReaderSession(label: "MKV open")
        let stream: MKVStreamInfo
        do {
            stream = try await probe.open(path: url.path(percentEncoded: false), expecting: nil, cacheLimit: 0)
            await probe.shutdown()
        } catch {
            await probe.shutdown()
            throw error
        }
        try Task.checkCancellation()
        return MKVClip(url: url, generation: generation, stream: stream,
                       cacheLimitBytes: cacheLimitBytes ?? Self.defaultCacheLimit(for: stream))
    }

    /// Matroska and WebM files start with the EBML magic 1A 45 DF A3.
    private static func hasEBMLSignature(_ url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        guard let bytes = try? handle.read(upToCount: 4) else { return false }
        return bytes == Data([0x1A, 0x45, 0xDF, 0xA3])
    }
}
