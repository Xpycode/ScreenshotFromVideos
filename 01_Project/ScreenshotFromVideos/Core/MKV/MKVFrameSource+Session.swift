//
//  MKVFrameSource+Session.swift
//  ScreenshotFromVideos
//
//  The C reader (MKVReaderShim) behind one MKV frame source. Its pointer lives in a
//  non-Sendable core owned by an actor whose executor is a private serial queue, so every
//  FFmpeg call for that reader runs on one queue and never on the cooperative thread pool.
//  Cancellation reaches the C loops through an atomic token polled once per packet.
//

import CoreGraphics
import CoreMedia
import Foundation
import MKVReaderShim
import Synchronization

/// Cancellation shared between Swift tasks and the C poll callback; safe from any thread.
/// A child token also reports its parent's cancellation (a source's close cancels its reads).
final class MKVCancelToken: Sendable {
    private let flag = Atomic<Bool>(false)
    private let parent: MKVCancelToken?

    init(parent: MKVCancelToken? = nil) { self.parent = parent }

    func cancel() { flag.store(true, ordering: .releasing) }

    var isCancelled: Bool { flag.load(ordering: .acquiring) || (parent?.isCancelled ?? false) }
}

/// The verified physical track. FFmpeg reports `AVStream.id` 0 for every Matroska track, so the
/// stream index is paired with a fingerprint of the track header.
struct MKVTrackIdentity: Hashable, Sendable {
    let streamIndex: Int
    let fingerprint: UInt64
    let codecID: Int32
    let codedWidth: Int
    let codedHeight: Int
}

/// Facts about the selected track, read when the file is opened.
struct MKVStreamInfo: Equatable, Sendable {
    let track: MKVTrackIdentity
    let timeBase: MediaTimeBase
    /// After pixel aspect and orientation.
    let displayWidth: Int
    let displayHeight: Int
    /// Counterclockwise turn applied to the coded picture (0, 90, 180, 270).
    let rotationCounterclockwise: Int
    /// The orientation includes a mirror image.
    let mirrored: Bool
    let pixelAspectNumerator: Int
    let pixelAspectDenominator: Int
    let bitDepth: Int
    let hasAudio: Bool
    /// FFmpeg codec name, e.g. "h264".
    let codecName: String
    let profileName: String
    let startMicroseconds: Int64?
    let durationMicroseconds: Int64?
    let nominalFrameRate: Double?
    let videoTrackCount: Int
    /// Index among the moving-picture tracks (cover art excluded), in file order.
    let videoPosition: Int
    let audioTrackCount: Int
    let attachedPictureCount: Int

    init?(_ info: MKVRInfo) {
        guard let timeBase = MediaTimeBase(numerator: info.time_base_num, denominator: info.time_base_den),
              info.display_width > 0, info.display_height > 0 else { return nil }
        track = MKVTrackIdentity(streamIndex: Int(info.track.stream_index), fingerprint: info.track.fingerprint,
                                 codecID: info.track.codec_id, codedWidth: Int(info.track.coded_width),
                                 codedHeight: Int(info.track.coded_height))
        self.timeBase = timeBase
        displayWidth = Int(info.display_width)
        displayHeight = Int(info.display_height)
        rotationCounterclockwise = Int(info.rotation_ccw)
        // Each of transpose, flip x and flip y reverses handedness; an odd count leaves a mirror image.
        mirrored = (info.orient_transpose + info.orient_flip_x + info.orient_flip_y) % 2 == 1
        pixelAspectNumerator = Int(info.sar_num)
        pixelAspectDenominator = Int(info.sar_den)
        bitDepth = Int(info.bit_depth)
        hasAudio = info.has_audio != 0
        codecName = Self.string(info.codec_name)
        profileName = Self.string(info.profile_name)
        startMicroseconds = info.start_time_us == .min ? nil : info.start_time_us
        durationMicroseconds = info.duration_us == .min ? nil : info.duration_us
        nominalFrameRate = info.frame_rate_num > 0 && info.frame_rate_den > 0
            ? Double(info.frame_rate_num) / Double(info.frame_rate_den) : nil
        videoTrackCount = Int(info.video_tracks)
        videoPosition = Int(info.video_position)
        audioTrackCount = Int(info.audio_tracks)
        attachedPictureCount = Int(info.attached_pictures)
    }

    /// The backend-neutral facts. The duration is the container end on the clip clock (source PTS).
    var metadata: MediaMetadata {
        var duration: CMTime?
        if let durationMicroseconds {
            let (end, overflow) = (startMicroseconds ?? 0).addingReportingOverflow(durationMicroseconds)
            if !overflow { duration = CMTime(value: end, timescale: 1_000_000) }
        }
        return MediaMetadata(codecName: codecName, streamIndex: track.streamIndex, timeBase: timeBase,
                             displayWidth: displayWidth, displayHeight: displayHeight, duration: duration,
                             nominalFrameRate: nominalFrameRate, hasAudio: hasAudio,
                             videoPosition: videoPosition, codedWidth: track.codedWidth,
                             codedHeight: track.codedHeight)
    }

    static func string<T>(_ tuple: T) -> String {
        withUnsafeBytes(of: tuple) { bytes in
            String(decoding: bytes.prefix(while: { $0 != 0 }), as: UTF8.self)
        }
    }

    /// The name shown in "Video encoded as … isn't supported yet."
    static func displayCodecName(codec: String, bitDepth: Int) -> String {
        switch codec {
        case "h264": bitDepth == 8 ? "H.264" : "H.264 \(bitDepth)-bit"
        case "hevc": "HEVC"
        case "": "an unknown codec"
        default: codec.uppercased()
        }
    }
}

/// How the index scan ended and what it found; for the UI and the evidence.
struct MKVIndexReport: Equatable, Sendable {
    let pictureCount: Int
    let keyframeCount: Int
    /// Groups of distinct pictures that share one PTS (kept apart by ordinal).
    let equalPTSGroups: Int
    /// Exclusive end of the last picture, in time-base ticks.
    let displayEnd: Int64
    let displayEndSource: String
    /// The file ends early or is damaged. The index holds the readable pictures before that point;
    /// they read exactly, and nothing past them is offered.
    let truncated: Bool
    /// Why the file counts as truncated (nil when it does not).
    let truncationReason: String?
    /// Packets before the first keyframe that cannot be decoded and were left out.
    let skippedLeadingPackets: Int
}

/// The presentation-order packet list of one track, shareable between readers of the same clip.
struct MKVPacketIndex: Sendable {
    let entries: [MKVREntry]
    let report: MKVIndexReport
}

/// Decoded-picture memory of one reader (working frame, kept frame and RGBA output).
struct MKVCacheStatistics: Equatable, Sendable {
    let peakBytes: Int
    let limitBytes: Int
}

/// Receives the C poll callback for one call. Used only on the session's queue.
private final class MKVPollContext {
    let token: MKVCancelToken
    let progress: (@Sendable (Double) -> Void)?
    private var reported = -1.0

    init(token: MKVCancelToken, progress: (@Sendable (Double) -> Void)?) {
        self.token = token
        self.progress = progress
    }

    func poll(_ fraction: Double) -> Bool {
        if fraction >= 0, let progress, fraction >= 1 ? reported < 1 : fraction - reported >= 0.01 {
            reported = fraction
            progress(fraction)
        }
        return token.isCancelled
    }

    func withContext<T>(_ body: (UnsafeMutableRawPointer) -> T) -> T {
        withExtendedLifetime(self) { body(Unmanaged.passUnretained(self).toOpaque()) }
    }

    static let callback: MKVRPollFn = { context, fraction in
        guard let context else { return 0 }
        return Unmanaged<MKVPollContext>.fromOpaque(context).takeUnretainedValue().poll(fraction) ? 1 : 0
    }
}

/// Owns one C reader. Not Sendable: it lives inside one `MKVReaderSession`.
private final class MKVReaderCore {
    let reader: OpaquePointer
    var hasIndex = false

    init(reader: OpaquePointer) { self.reader = reader }

    deinit { mkvr_close(reader) }
}

/// One reader's FFmpeg state, confined to a private serial queue (the actor's executor).
actor MKVReaderSession {
    private let queue: DispatchSerialQueue
    private var core: MKVReaderCore?
    private var everOpened = false

    nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    init(label: String) {
        queue = DispatchSerialQueue(label: label, qos: .userInitiated)
    }

    /// Opens the file. `expecting` pins the verified track (a later reader of the same clip);
    /// nil selects it by the track rule. Throws `MediaOpenError`.
    func open(path: String, expecting: MKVTrackIdentity?, cacheLimit: Int) throws -> MKVStreamInfo {
        guard !everOpened else { throw MediaOpenError.unreadable("the reader was already used") }
        everOpened = true
        var info = MKVRInfo()
        var reader: OpaquePointer?
        let status = mkvr_open(path, Int32(expecting?.streamIndex ?? -1), expecting?.fingerprint ?? 0,
                               max(0, cacheLimit), &info, &reader)
        guard status == MKVR_OK, let reader else { throw Self.openError(status, info: info) }
        let core = MKVReaderCore(reader: reader)
        guard let stream = MKVStreamInfo(info) else { throw MediaOpenError.unreadable("the video track has no usable size or time base") }
        if let expecting, stream.track != expecting {
            throw MediaOpenError.unreadable("the file changed since it was opened")
        }
        self.core = core
        return stream
    }

    var hasIndex: Bool { core?.hasIndex ?? false }

    /// Scans every packet of the track (no decoding). Reports 0…1 progress.
    func buildIndex(token: MKVCancelToken, progress: @escaping @Sendable (Double) -> Void) throws -> MKVPacketIndex {
        guard let core else { throw MediaReadError.closed }
        let context = MKVPollContext(token: token, progress: progress)
        let status = context.withContext { mkvr_build_index(core.reader, MKVPollContext.callback, $0) }
        switch status {
        case MKVR_OK: break
        case MKVR_ERR_CANCELLED: throw CancellationError()
        case MKVR_ERR_TRACK_CHANGED: throw MediaOpenError.unreadable("the file changed since it was opened")
        default: throw MediaOpenError.unreadable(String(cString: mkvr_status_name(status)))
        }
        core.hasIndex = true
        var info = MKVRIndexInfo()
        mkvr_index_info(core.reader, &info)
        guard info.count > 0, let pointer = mkvr_index_entries(core.reader) else {
            throw MediaOpenError.unreadable("the video track has no readable pictures")
        }
        let entries = Array(UnsafeBufferPointer(start: pointer, count: Int(info.count)))
        let source = switch info.display_end_source {
        case 0: "last PTS + packet duration"
        case 1: "container duration"
        default: "last PTS + 1 tick (no duration known)"
        }
        let report = MKVIndexReport(pictureCount: entries.count, keyframeCount: Int(info.keyframes),
                                    equalPTSGroups: Int(info.tie_groups), displayEnd: info.display_end_pts,
                                    displayEndSource: source, truncated: info.truncated != 0,
                                    truncationReason: Self.truncationReason(info),
                                    skippedLeadingPackets: Int(info.skipped_leading))
        return MKVPacketIndex(entries: entries, report: report)
    }

    /// Installs an index another reader of the same track built.
    func adopt(_ index: MKVPacketIndex) throws {
        guard let core else { throw MediaReadError.closed }
        guard !core.hasIndex else { return }
        let status = index.entries.withUnsafeBufferPointer { buffer in
            mkvr_adopt_index(core.reader, buffer.baseAddress, Int64(buffer.count), index.report.displayEnd,
                             index.report.truncated ? 1 : 0)
        }
        guard status == MKVR_OK else { throw MediaOpenError.unreadable(String(cString: mkvr_status_name(status))) }
        core.hasIndex = true
    }

    /// Decodes the picture at an indexed ordinal. `sequential` lets an in-order read continue decoding.
    func read(ordinal: Int, maxSize: CGSize?, sequential: Bool, token: MKVCancelToken) throws -> CGImage {
        guard let core else { throw MediaReadError.closed }
        let (width, height) = Self.pixelLimits(maxSize)
        var picture = MKVRPicture()
        let context = MKVPollContext(token: token, progress: nil)
        let status = context.withContext {
            mkvr_read(core.reader, Int64(ordinal), width, height, sequential ? 1 : 0, MKVPollContext.callback, $0, &picture)
        }
        switch status {
        case MKVR_OK: break
        case MKVR_ERR_CANCELLED: throw CancellationError()
        case MKVR_ERR_ORDINAL_RANGE: throw MediaReadError.ordinalOutOfRange(ordinal)
        default: throw MediaReadError.decodeFailed(String(cString: mkvr_status_name(status)))
        }
        return try Self.image(from: &picture)
    }

    var cacheStatistics: MKVCacheStatistics {
        guard let core else { return MKVCacheStatistics(peakBytes: closedPeak, limitBytes: closedLimit) }
        return MKVCacheStatistics(peakBytes: mkvr_peak_cache_bytes(core.reader), limitBytes: mkvr_cache_limit(core.reader))
    }

    private var closedPeak = 0
    private var closedLimit = 0

    /// Releases the decoder and file handle. Idempotent.
    func shutdown() {
        if let core {
            closedPeak = mkvr_peak_cache_bytes(core.reader)
            closedLimit = mkvr_cache_limit(core.reader)
        }
        core = nil
    }

    // MARK: Helpers

    private static func truncationReason(_ info: MKVRIndexInfo) -> String? {
        switch info.truncated {
        case 0: return nil
        case 2:
            let declared = Double(info.declared_end_us) / 1_000_000
            let data = Double(info.data_end_us) / 1_000_000
            return String(format: "the file's data ends at %.3f s, before its declared end at %.3f s", data, declared)
        default: return "the file is damaged or cut short after its last readable picture"
        }
    }

    private static func pixelLimits(_ maxSize: CGSize?) -> (Int32, Int32) {
        guard let maxSize else { return (0, 0) }
        func limit(_ value: CGFloat) -> Int32 {
            guard value.isFinite else { return 0 }
            return Int32(clamping: max(1, Int(value.rounded(.down))))
        }
        return (limit(maxSize.width), limit(maxSize.height))
    }

    /// Wraps the C buffer without copying; the data provider frees it with the image.
    private static func image(from picture: inout MKVRPicture) throws -> CGImage {
        guard let pixels = picture.rgba, picture.width > 0, picture.height > 0 else {
            mkvr_picture_free(&picture)
            throw MediaReadError.decodeFailed("the decoder returned no picture")
        }
        guard let provider = CGDataProvider(dataInfo: nil, data: pixels, size: picture.bytes,
                                            releaseData: { _, data, size in
                                                mkvr_rgba_free(UnsafeMutableRawPointer(mutating: data), size)
                                            }) else {
            mkvr_picture_free(&picture)
            throw MediaReadError.decodeFailed("could not wrap the decoded picture")
        }
        picture.rgba = nil  // owned by the provider now
        // The converted values are the video's own (BT.709 for the fixtures and screen recordings)
        // and are passed through unchanged as sRGB, which is how the libmpv surface shows them.
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let image = CGImage(width: Int(picture.width), height: Int(picture.height), bitsPerComponent: 8,
                                  bitsPerPixel: 32, bytesPerRow: picture.bytes_per_row, space: space,
                                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                                  provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        else { throw MediaReadError.decodeFailed("could not create the image") }
        return image
    }

    private static func openError(_ status: MKVRStatus, info: MKVRInfo) -> MediaOpenError {
        switch status {
        case MKVR_ERR_UNSUPPORTED:
            .unsupportedCodec(MKVStreamInfo.displayCodecName(codec: MKVStreamInfo.string(info.codec_name),
                                                              bitDepth: Int(info.bit_depth)))
        case MKVR_ERR_AUDIO_ONLY: .audioOnly
        case MKVR_ERR_NO_VIDEO: .noVideoTrack
        case MKVR_ERR_TRACK_CHANGED: .unreadable("the file changed since it was opened")
        case MKVR_ERR_OPEN: .unreadable("it isn't a readable Matroska file")
        default: .unreadable(String(cString: mkvr_status_name(status)))
        }
    }
}

/// Live FFmpeg objects across every MKV reader (leak evidence for tests and diagnostics).
struct MKVLiveObjects: Equatable, Sendable, CustomStringConvertible {
    let readers, formatContexts, codecContexts, frames, packets, scalers, pictureBuffers: Int

    static var current: MKVLiveObjects {
        let live = mkvr_live()
        return MKVLiveObjects(readers: Int(live.readers), formatContexts: Int(live.format_ctx),
                              codecContexts: Int(live.codec_ctx), frames: Int(live.frames),
                              packets: Int(live.packets), scalers: Int(live.sws_ctx),
                              pictureBuffers: Int(live.buffers))
    }

    static let none = MKVLiveObjects(readers: 0, formatContexts: 0, codecContexts: 0, frames: 0, packets: 0,
                                     scalers: 0, pictureBuffers: 0)

    var description: String {
        "readers=\(readers) format=\(formatContexts) codec=\(codecContexts) frames=\(frames) "
            + "packets=\(packets) sws=\(scalers) buffers=\(pictureBuffers)"
    }
}
