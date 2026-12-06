//
//  VideoMetadataLoader.swift
//  ScreenshotFromVideos
//
//  Distilled from VideoWallpaper/Core/VideoMetadataLoader.swift —
//  reduced to a single-URL async loader, no playlist coupling.
//

import Foundation
import AVFoundation

struct VideoMetadata: Equatable {
    let duration: Double  // seconds
    let width: Int
    let height: Int
    let nominalFrameRate: Float  // fps; falls back to 30 when track reports 0
    let minimumFrameDuration: CMTime?
    let lastNominalFrame: Int?
}

enum VideoMetadataError: LocalizedError {
    case noVideoTrack

    var errorDescription: String? {
        switch self {
        case .noVideoTrack: return "File has no video track"
        }
    }
}

enum VideoMetadataLoader {
    /// Loads duration and the transform-applied dimensions for a video URL.
    /// Rotated videos report their post-transform (displayed) size.
    static func load(_ url: URL) async throws -> VideoMetadata {
        let asset = AVURLAsset(url: url)

        let duration = try await asset.load(.duration)
        let durationSeconds = CMTimeGetSeconds(duration)

        let tracks = try await asset.loadTracks(withMediaType: .video)
        guard let videoTrack = tracks.first else { throw VideoMetadataError.noVideoTrack }

        let naturalSize = try await videoTrack.load(.naturalSize)
        let transform = try await videoTrack.load(.preferredTransform)
        let transformed = naturalSize.applying(transform)

        let rawFPS = try await videoTrack.load(.nominalFrameRate)
        let fps: Float = rawFPS.isFinite && rawFPS > 0 ? rawFPS : 30

        let step = try? await videoTrack.load(.minFrameDuration)
        let last = await lastFrameBeforeRoundedEnd(asset: asset, track: videoTrack, duration: duration,
                                                   fps: fps, step: step)

        return VideoMetadata(
            duration: durationSeconds.isFinite && durationSeconds > 0 ? durationSeconds : 0,
            width: Int(abs(transformed.width)),
            height: Int(abs(transformed.height)),
            nominalFrameRate: fps,
            minimumFrameDuration: step,
            lastNominalFrame: last
        )
    }

    /// A movie time base can round its duration a fraction of a tick past the next
    /// constant-rate frame boundary. Probe just the last sample of that video edit to
    /// distinguish a phantom endpoint from a real partial frame.
    private static func lastFrameBeforeRoundedEnd(asset: AVAsset, track: AVAssetTrack,
                                                  duration: CMTime, fps: Float, step: CMTime?) async -> Int? {
        guard let step, step.isNumeric, step > .zero, duration.isNumeric, duration > .zero,
              abs(Float(1 / step.seconds) - fps) <= fps.ulp else { return nil }
        let count = (duration.seconds / step.seconds).rounded()
        guard count >= 1, count <= 1_000_000_000 else { return nil }
        let boundary = CMTimeMultiply(step, multiplier: Int32(count))
        let excess = duration - boundary
        guard excess > .zero, excess <= CMTime(value: 1, timescale: duration.timescale),
              excess < step,
              (try? await asset.load(.providesPreciseDurationAndTiming)) == true,
              let segments = try? await track.load(.segments),
              let edit = segments.last(where: { !$0.isEmpty })?.timeMapping,
              edit.target.end == duration, edit.source.isValid, !edit.source.isEmpty,
              let cursor = track.makeSampleCursor(presentationTimeStamp: edit.source.end) else { return nil }
        // The end of an edit is exclusive. A sample exactly there belongs to the next edit.
        if cursor.presentationTimeStamp >= edit.source.end {
            guard cursor.stepInPresentationOrder(byCount: -1) == -1 else { return nil }
        }
        guard edit.source.containsTime(cursor.presentationTimeStamp) else { return nil }
        let last = CMTimeMapTimeFromRangeToRange(cursor.presentationTimeStamp, fromRange: edit.source,
                                                 toRange: edit.target)
        guard last.isNumeric, (last.seconds / step.seconds).rounded() == count - 1 else { return nil }
        return Int(count) - 1
    }
}
