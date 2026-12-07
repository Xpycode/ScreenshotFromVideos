//
//  ThumbnailProvider.swift
//  ScreenshotFromVideos
//
//  What the strip asks a backend for. Native wraps `ThumbnailRenderer`
//  (AVAssetImageGenerator, millisecond cache keys, unchanged); an exact-frame backend
//  can answer requests that carry a `MediaFrame` and be cached by that key.
//

import CoreGraphics
import CoreMedia

/// One strip cell to draw.
struct ThumbnailRequest: Equatable, Sendable {
    /// Clip-clock time of the cell: its seek target, its order, and the native decode time.
    let time: CMTime
    /// The exact picture when the backend's index names it; nil for time-sampled native cells.
    let frame: MediaFrame?

    init(time: CMTime, frame: MediaFrame? = nil) {
        self.time = time
        self.frame = frame
    }

    /// Exact key when the picture is known, otherwise the native millisecond key.
    func key(widthBucket: Int) -> ThumbKey {
        if let frame { return ThumbKey(frame: frame, widthBucket: widthBucket) }
        return ThumbKey(timeMillis: Int64((CMTimeGetSeconds(time) * 1000).rounded()), widthBucket: widthBucket)
    }
}

/// Decodes strip thumbnails for one clip.
protocol ThumbnailProvider {
    /// Decodes the requests in the given order, fitting about 2× `targetWidth` (Retina) with aspect
    /// kept. Each image is yielded with the request it answers, never the time actually decoded, so the
    /// cache identity is the request's. Ending iteration cancels the work; failed cells are skipped.
    /// `tolerance` applies to time-sampled requests; exact-frame requests ignore it.
    func thumbnails(for requests: [ThumbnailRequest], targetWidth: Int,
                    tolerance: CMTime) -> AsyncStream<(ThumbnailRequest, CGImage)>
}

extension ThumbnailRenderer: ThumbnailProvider {
    func thumbnails(for requests: [ThumbnailRequest], targetWidth: Int,
                    tolerance: CMTime) -> AsyncStream<(ThumbnailRequest, CGImage)> {
        let images = render(times: requests.map(\.time), targetWidth: targetWidth, tolerance: tolerance)
        return AsyncStream { continuation in
            let task = Task {
                for await (time, image) in images {
                    let request = requests.first { CMTimeCompare($0.time, time) == 0 } ?? ThumbnailRequest(time: time)
                    continuation.yield((request, image))
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}
