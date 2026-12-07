import AVFoundation
import Foundation

/// Display order on the original asset timeline. Built on demand for range selection.
struct SourceFrameIndex: Sendable {
    struct Frame: Equatable, Sendable {
        let ordinal: Int
        let presentationTime: CMTime
    }

    enum ReadError: LocalizedError {
        case noVideoTrack, incomplete, noDisplayedFrames

        var errorDescription: String? {
            switch self {
            case .noVideoTrack: "The file has no video track."
            case .incomplete: "The video frame index could not be completed."
            case .noDisplayedFrames: "The video has no displayed frames."
            }
        }
    }

    let sourceURL: URL
    let frames: [Frame]
    let duration: CMTime
    private let mediaRanges: [CMTimeRange]

    /// Builds an index from frames another backend already resolved (MKV); the memberwise
    /// initializer is private because of `mediaRanges`.
    init(sourceURL: URL, frames: [Frame], duration: CMTime, mediaRanges: [CMTimeRange]) {
        self.sourceURL = sourceURL
        self.frames = frames
        self.duration = duration
        self.mediaRanges = mediaRanges
    }

    /// `progress` (0...1, from the compressed timestamps against the duration) is used by `AVFrameSource.index`.
    static func build(for url: URL, progress: (@Sendable (Double) -> Void)? = nil) async throws -> Self {
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        return try await build(asset: asset, sourceURL: url, progress: progress)
    }

    static func build(asset: AVAsset, sourceURL: URL, progress: (@Sendable (Double) -> Void)? = nil) async throws -> Self {
        try Task.checkCancellation()
        guard let track = try await asset.loadTracks(withMediaType: .video).first else {
            throw ReadError.noVideoTrack
        }
        let duration = try await asset.load(.duration)
        let segments = try await track.load(.segments)
        let mediaRanges = segments.isEmpty ? [try await track.load(.timeRange)]
            : segments.filter { !$0.isEmpty }.map(\.timeMapping.target)
        let reader = try AVAssetReader(asset: asset)
        // No output settings: read compressed samples without decoding or copying the payload.
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw ReadError.incomplete }
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? ReadError.incomplete }
        guard let progress, duration.isNumeric, duration > .zero else {
            return try read(sourceURL: sourceURL, duration: duration, mediaRanges: mediaRanges,
                            reader: reader, nextBuffer: output.copyNextSampleBuffer)
        }
        // Decode order is close to presentation order, so the latest timestamp is a fair estimate.
        var reported = 0.0
        progress(0)
        return try read(sourceURL: sourceURL, duration: duration, mediaRanges: mediaRanges, reader: reader) {
            let buffer = output.copyNextSampleBuffer()
            if let time = buffer?.outputPresentationTimeStamp, time.isNumeric {
                let fraction = min(1, max(0, time.seconds / duration.seconds))
                if fraction >= reported + 0.01 {
                    reported = fraction
                    progress(fraction)
                }
            }
            return buffer
        }
    }

    static func read(sourceURL: URL, duration: CMTime, mediaRanges: [CMTimeRange], reader: AVAssetReader,
                     nextBuffer: () -> CMSampleBuffer?) throws -> Self {
        // AVFoundation requires cancelReading to be serialized with copyNextSampleBuffer.
        defer { if reader.status == .reading { reader.cancelReading() } }
        var times: [CMTime] = []
        while true {
            try Task.checkCancellation()
            guard let buffer = nextBuffer() else { break }
            try appendDisplayedTimes(from: buffer, to: &times)
        }
        try Task.checkCancellation()
        switch reader.status {
        case .completed: break
        case .cancelled: throw CancellationError()
        default: throw reader.error ?? ReadError.incomplete
        }
        guard !times.isEmpty else { throw ReadError.noDisplayedFrames }
        times.sort()
        let frames = times.enumerated().map { Frame(ordinal: $0.offset, presentationTime: $0.element) }
        try Task.checkCancellation()
        return Self(sourceURL: sourceURL, frames: frames, duration: duration, mediaRanges: mediaRanges)
    }

    static func appendDisplayedTimes(from buffer: CMSampleBuffer, to times: inout [CMTime]) throws {
        let count = buffer.numSamples
        guard count > 0 else { return } // Empty media and edit-boundary markers.
        let attachments = CMSampleBufferGetSampleAttachmentsArray(buffer, createIfNecessary: false) as? [[CFString: Any]]
        func isHidden(_ index: Int) -> Bool {
            attachments?[index][kCMSampleAttachmentKey_DoNotDisplay] as? Bool == true
        }
        // The output timestamp includes any edit mapping from media time to asset time.
        if count == 1 {
            let time = buffer.outputPresentationTimeStamp
            if !isHidden(0), time.isNumeric { times.append(time) }
            return
        }
        let timing: [CMSampleTimingInfo]
        do { timing = try buffer.outputSampleTimingInfos() }
        catch let error as NSError where error == CMSampleBuffer.Error.bufferHasNoSampleTimingInfo { return }
        guard !timing.isEmpty else { return }
        guard timing.count == count || timing.count == 1 else { throw ReadError.incomplete }
        var contiguousTime = timing[0].presentationTimeStamp
        for index in 0..<count {
            let time: CMTime
            if timing.count == 1 {
                // A single timing record describes contiguous, equal-duration samples.
                time = contiguousTime
                contiguousTime = contiguousTime + timing[0].duration
            } else {
                time = timing[index].presentationTimeStamp
            }
            if !isHidden(index), time.isNumeric { times.append(time) }
        }
    }

    /// Half-open display spans, omitting empty video edits and any trailing audio.
    func displaySpans(for ordinals: ClosedRange<Int>) -> [CMTimeRange] {
        let after = ordinals.upperBound + 1
        let end = frames.indices.contains(after) ? frames[after].presentationTime : duration
        let span = CMTimeRange(start: frames[ordinals.lowerBound].presentationTime, end: end)
        return mediaRanges.compactMap { media in
            let overlap = CMTimeRangeGetIntersection(span, otherRange: media)
            return overlap.isValid && !overlap.isEmpty ? overlap : nil
        }
    }

    /// The most recent frame at the playhead, including a held frame or the movie's end.
    func frame(at time: CMTime) -> Frame? {
        guard time.isNumeric, time <= duration else { return nil }
        // Empty edits and audio continuing past the last video segment have no source frame.
        guard let range = mediaRanges.last(where: { $0.start <= time }),
              range.containsTime(time) || (time == duration && range.end == duration) else { return nil }
        var low = 0
        var high = frames.count
        while low < high {
            let middle = low + (high - low) / 2
            if frames[middle].presentationTime <= time {
                low = middle + 1
            } else {
                high = middle
            }
        }
        guard low > 0, frames[low - 1].presentationTime >= range.start else { return nil }
        return frames[low - 1]
    }
}
