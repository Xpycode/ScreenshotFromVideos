//
//  StripModel.swift
//  ScreenshotFromVideos
//
//  Owns the strip's zoom/scroll state and the render task.
//  Single source of truth; ThumbnailStripView reads, doesn't mutate.
//

import Foundation
import AVFoundation
import CoreGraphics
import Observation

@MainActor
@Observable
final class StripModel {
    var zoomLevel: Double = 1.0
    var isMagnifying: Bool = false
    var isScrolling: Bool = false
    var visibleTimeRange: ClosedRange<Double> = 0...1
    let duration: Double
    let nominalFPS: Float
    private let frameDuration: CMTime?
    private let lastNominalFrame: Int?
    let cache: ThumbnailCache
    let provider: any ThumbnailProvider
    var cacheVersion: Int = 0
    /// The clip's exact index (MKV). Cells then name the picture they show, and at every-frame
    /// zoom there is one cell per indexed picture, keyed by its ordinal.
    let frameIndex: MediaFrameIndex?
    /// The outline, frame counter and arrow anchor follow the player's presented key (MKV)
    /// instead of its clock.
    let followsPresentedFrame: Bool

    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var zoomBaseline: Double = 1.0
    @ObservationIgnored private var zoomRenderDeadline: ContinuousClock.Instant?
    @ObservationIgnored private var cachedTimes: (density: Double, times: [CMTime])?

    init(duration: Double, nominalFPS: Float, minimumFrameDuration: CMTime? = nil,
         lastNominalFrame: Int? = nil, cache: ThumbnailCache, provider: any ThumbnailProvider,
         frameIndex: MediaFrameIndex? = nil, followsPresentedFrame: Bool = false) {
        self.frameIndex = frameIndex?.count == 0 ? nil : frameIndex
        self.followsPresentedFrame = followsPresentedFrame || frameIndex != nil
        self.duration = max(0, duration)
        self.nominalFPS = nominalFPS.isFinite && nominalFPS > 0 ? nominalFPS : 30
        // A constant-rate track supplies the exact rational cadence (e.g. 1001/30000).
        // On a variable-rate track the shortest sample can differ from the nominal grid.
        if let step = minimumFrameDuration, step.isNumeric, step > .zero,
           abs(Float(1 / step.seconds) - nominalFPS) <= nominalFPS.ulp {
            frameDuration = step
        } else {
            frameDuration = nil
        }
        self.lastNominalFrame = lastNominalFrame
        self.cache = cache
        self.provider = provider
    }

    var density: Double {
        // Cap at the source frame rate so max zoom reaches 1:1 (every frame),
        // even for 60 fps clips. Below the cap, density grows ~exponentially
        // with zoomLevel. The 256-in-flight decode cap in scheduleRender()
        // bounds the extra work a high-fps source implies at full zoom.
        let cap = Double(nominalFPS)
        let value = pow(2.0, zoomLevel * 0.6)
        return min(cap, max(0.5, value))
    }

    var thumbWidth: CGFloat {
        let t = max(0, min(1, (zoomLevel - 1) / 9))
        let smooth = t * t * (3 - 2 * t)
        return 60 + (240 - 60) * smooth
    }

    var widthBucket: Int { ThumbnailCache.bucket(for: thumbWidth) }

    var pointsPerSecond: CGFloat { thumbWidth * CGFloat(density) }

    /// Source frames skipped between two adjacent thumbnails at the current
    /// zoom (≥ 1). At max zoom this reaches 1 ("every frame") for any source,
    /// since `density` caps at the clip's frame rate.
    var framesPerThumbnail: Int {
        guard density > 0 else { return 1 }
        return max(1, Int((Double(nominalFPS) / density).rounded()))
    }

    /// Real-time gap between two adjacent thumbnails, in seconds.
    var secondsPerThumbnail: Double { density > 0 ? 1.0 / density : 0 }

    var totalContentWidth: CGFloat { CGFloat(duration) * pointsPerSecond }

    private var samplesEveryFrame: Bool { density == Double(nominalFPS) }

    /// Every-frame zoom of an indexed clip: cell i is picture i. The grid's density is the
    /// clip's average picture rate, so viewport rows map to cell indices exactly as for native.
    private var exactCells: [MediaFrame]? {
        guard samplesEveryFrame, let frameIndex else { return nil }
        return frameIndex.frames
    }

    /// The nominal rate an indexed clip's strip uses: its average picture rate, which makes
    /// every-frame zoom one cell per picture.
    static func averagePictureRate(of index: MediaFrameIndex) -> Float? {
        let seconds = index.clipEnd.seconds
        guard index.count > 0, seconds.isFinite, seconds > 0 else { return nil }
        let rate = Float(Double(index.count) / seconds)
        return rate.isFinite && rate > 0 ? rate : nil
    }

    /// The indexed picture held at a clip-clock time: the first picture in the leading gap, the
    /// last at or after the endpoint (as the player shows them).
    private func heldFrame(at time: CMTime) -> MediaFrame? {
        guard let frameIndex, let first = frameIndex.frames.first, let last = frameIndex.frames.last,
              let clipTime = MediaRational(time) ?? MediaRational(decimalSeconds: time.seconds) else { return nil }
        return frameIndex.frame(at: clipTime) ?? (clipTime < first.clipTime ? first : last)
    }

    private func nominalFrameStart(_ ordinal: Int) -> CMTime {
        if let frameDuration {
            return CMTimeMultiply(frameDuration, multiplier: Int32(ordinal))
        }
        return CMTime(seconds: Double(ordinal) / Double(nominalFPS), preferredTimescale: 600_000)
    }

    /// The displayed frame holds until the next sample starts. Compare rational times so
    /// landing exactly on a fractional-rate frame differs from landing one tick before it.
    func nominalFrame(at time: CMTime) -> Int {
        guard time.isNumeric, duration.isFinite, duration > 0 else { return 0 }
        let seconds = max(0, min(time.seconds, duration))
        let rate = frameDuration.map { 1 / $0.seconds } ?? Double(nominalFPS)
        let nearest = Int(min(Double(lastNominalFrame ?? 1_000_000_000), (seconds * rate).rounded()))
        let start = nominalFrameStart(nearest)
        // The duration is a timeline endpoint, outside the final frame's display span.
        if start > time || start.seconds >= duration { return max(0, nearest - 1) }
        return nearest
    }

    func playheadTimecode(at time: CMTime) -> String {
        // An indexed clip's frames are not on a nominal grid; show its exact source time.
        if followsPresentedFrame { return TimestampFormatter.sourceString(from: time) }
        let displayTime = time.seconds >= duration || nominalFPS < 0.5
            ? time : nominalFrameStart(nominalFrame(at: time))
        return TimestampFormatter.timecode(from: displayTime, fps: nominalFPS)
    }

    private var endTime: CMTime {
        CMTime(seconds: duration, preferredTimescale: 600_000_000)
    }

    /// At every-frame zoom there is one cell per nominal source frame. Coarser grids
    /// retain a nearest-sample selection and their existing endpoint navigation.
    var thumbnailCount: Int {
        guard duration.isFinite, duration > 0 else { return 0 }
        if let exactCells { return exactCells.count }
        if samplesEveryFrame { return nominalFrame(at: endTime) + 1 }
        return Int(min(1_000_000_000, (duration * density).rounded(.down))) + 1
    }

    func activeThumbnail(at time: CMTime) -> Int? {
        guard time.isNumeric, duration.isFinite, duration > 0 else { return nil }
        if exactCells != nil { return heldFrame(at: time)?.ordinal }
        if samplesEveryFrame { return nominalFrame(at: time) }
        let seconds = max(0, min(duration, time.seconds))
        return Int(min(Double(thumbnailCount - 1), (seconds * density).rounded()))
    }

    /// Full-clip thumbnail times, memoized per density so the view and
    /// scheduleRender share one array instance instead of each rebuilding it.
    var allTimes: [CMTime] {
        if let cached = cachedTimes, cached.density == density {
            return cached.times
        }
        let count = thumbnailCount
        if let exactCells {
            let times = exactCells.map(\.presentationTime)
            cachedTimes = (density, times)
            return times
        }
        let times = samplesEveryFrame ? (0..<count).map(nominalFrameStart) : (0..<count).map {
            CMTime(seconds: Double($0) / density, preferredTimescale: 600)
        }
        cachedTimes = (density, times)
        return times
    }

    /// Highlight sampled playhead positions inside the range. A range shorter than the
    /// spacing can fall between thumbnails, so use its nearest cell in that case.
    func highlightedCells(in spans: [CMTimeRange]) -> IndexSet {
        guard !spans.isEmpty else { return [] }
        let times = allTimes
        guard !times.isEmpty else { return [] }
        func lowerBound(_ target: CMTime) -> Int {
            var low = 0, high = times.count
            while low < high {
                let mid = low + (high - low) / 2
                if times[mid] < target { low = mid + 1 } else { high = mid }
            }
            return low
        }

        var cells = IndexSet()
        for span in spans {
            let start = lowerBound(span.start), end = lowerBound(span.end)
            if start < end {
                cells.insert(integersIn: start..<end)
            } else {
                let next = min(start, times.count - 1), previous = max(0, next - 1)
                let nearest = span.start - times[previous] < times[next] - span.start ? previous : next
                cells.insert(nearest)
            }
        }
        return cells
    }

    /// The cell drawn at a grid time. Native cells are time samples with millisecond cache keys;
    /// a backend with an exact index can name the picture here instead.
    func thumbnailRequest(for time: CMTime) -> ThumbnailRequest {
        ThumbnailRequest(time: time, frame: heldFrame(at: time))
    }

    /// The request for one strip cell. At every-frame zoom of an indexed clip, cell i is picture i
    /// (so equal-PTS pictures keep their own cells); otherwise the cell's time decides.
    func thumbnailRequest(atCell index: Int, time: CMTime) -> ThumbnailRequest {
        if let exactCells, exactCells.indices.contains(index) {
            return ThumbnailRequest(time: exactCells[index].presentationTime, frame: exactCells[index])
        }
        return thumbnailRequest(for: time)
    }

    /// The cell that shows a presented picture: its ordinal at every-frame zoom, else the cell
    /// nearest its time. nil when the key belongs to another clip or track.
    func activeCell(for frame: MediaFrame) -> Int? {
        if let frameIndex {
            guard frame.generation == frameIndex.generation, frame.streamIndex == frameIndex.streamIndex else { return nil }
            if exactCells != nil, let resolved = frameIndex.resolve(frame) { return resolved.ordinal }
        }
        return activeThumbnail(at: frame.presentationTime)
    }

    /// The frame counter for a presented picture: its ordinal, or nil while it has none.
    func frameNumber(for frame: MediaFrame?) -> Int? {
        guard let frame else { return nil }
        return frame.ordinal ?? frameIndex?.resolve(frame)?.ordinal
    }

    /// Requests for every cell whose time falls in `range` (see `thumbnailTimes(in:)`).
    func thumbnailRequests(in range: ClosedRange<Double>) -> [ThumbnailRequest] {
        guard let first = thumbnailIndices(in: range) else { return [] }
        let all = allTimes
        return first.map { thumbnailRequest(atCell: $0, time: all[$0]) }
    }

    private func thumbnailIndices(in range: ClosedRange<Double>) -> ClosedRange<Int>? {
        guard density > 0, range.upperBound > range.lowerBound, thumbnailCount > 0 else { return nil }
        if range.lowerBound <= 0 && range.upperBound >= duration { return 0...(thumbnailCount - 1) }
        let loIdx = max(0, Int((max(0, range.lowerBound) * density).rounded(.down)))
        let hiIdx = min(thumbnailCount - 1, Int((min(duration, range.upperBound) * density).rounded(.down)))
        return loIdx <= hiIdx ? loIdx...hiIdx : nil
    }

    func thumbnailTimes(in range: ClosedRange<Double>) -> [CMTime] {
        guard density > 0, range.upperBound > range.lowerBound, thumbnailCount > 0 else { return [] }
        let all = allTimes
        if range.lowerBound <= 0 && range.upperBound >= duration {
            // O(1) copy-on-write share of the whole-clip array.
            return all
        }
        let loIdx = max(0, Int((max(0, range.lowerBound) * density).rounded(.down)))
        let hiIdx = min(thumbnailCount - 1, Int((min(duration, range.upperBound) * density).rounded(.down)))
        guard loIdx <= hiIdx else { return [] }
        return Array(all[loIdx...hiIdx])
    }

    var prefetchRange: ClosedRange<Double> {
        let span = max(0, visibleTimeRange.upperBound - visibleTimeRange.lowerBound)
        let pad: Double
        if isMagnifying { pad = span * 0.5 }
        else if isScrolling { pad = 0 }
        else { pad = span * 0.2 }
        let lo = max(0, visibleTimeRange.lowerBound - pad)
        let hi = min(duration, visibleTimeRange.upperBound + pad)
        return lo...max(lo, hi)
    }

    var tolerance: CMTime {
        // Half the inter-thumbnail gap at every density: adjacent targets'
        // tolerance windows touch but never overlap, so neighbouring cells
        // still resolve to distinct frames while the decoder gets latitude
        // to snap to a nearby keyframe. Strip-thumbnail tolerance only —
        // export/extraction tolerances live elsewhere and must not change.
        guard density > 0 else { return CMTime(seconds: 0.5, preferredTimescale: 600) }
        return CMTime(seconds: 0.5 / density, preferredTimescale: 600)
    }

    func onZoomChange(magnification: Double) {
        // `magnification` is absolute (1.0 at gesture start), so apply against
        // the baseline captured in onMagnifyStart — multiplying zoomLevel
        // directly would compound on every tick.
        let next = max(1.0, min(12.0, zoomBaseline * magnification))
        zoomLevel = next
        zoomRenderDeadline = .now + .milliseconds(80)
        scheduleRender()
    }

    func commitZoom(_ magnification: Double) {
        zoomBaseline = zoomLevel
    }

    func onMagnifyStart() {
        isMagnifying = true
        zoomBaseline = zoomLevel
        scheduleRender()
    }

    func onMagnifyEnd() {
        isMagnifying = false
        scheduleRender()
    }

    func onVisibleRangeChange(_ range: ClosedRange<Double>) {
        visibleTimeRange = range
        scheduleRender()
    }

    func onScrollPhaseChange(isScrolling: Bool) {
        self.isScrolling = isScrolling
        scheduleRender()
    }

    // MARK: - Zoom (keyboard / scroll-wheel / slider entry points)

    private let zoomStep: Double = 0.5

    func zoomIn() { setZoom(zoomLevel + zoomStep) }
    func zoomOut() { setZoom(zoomLevel - zoomStep) }
    func resetZoom() { setZoom(1.0) }

    func setZoom(_ value: Double) {
        let next = max(1.0, min(12.0, value))
        guard next != zoomLevel else { return }
        zoomLevel = next
        zoomBaseline = next
        zoomRenderDeadline = .now + .milliseconds(80)
        scheduleRender()
    }

    func applyZoomDelta(_ delta: CGFloat) {
        // scrollingDeltaY: positive = scroll up = zoom in (Preview/Maps idiom).
        // 0.03 multiplier covers the [1, 12] range in ~10 scroll-unit gestures.
        setZoom(zoomLevel + Double(delta) * 0.03)
    }

    // Hard cap on concurrent decode requests per render batch. During fast
    // pinch the visibleTimeRange is stale (set by scroll geometry, lags zoom)
    // so `prefetchRange × new density` can compute hundreds of cells; without
    // a cap, AVAssetImageGenerator fans out enough decodes to saturate
    // VTDecoderXPCService and lock up the system.
    private static let maxInFlight = 256

    // A cacheVersion bump invalidates the whole grid, so bumping per decoded
    // image means up to `maxInFlight` invalidations per batch. ~100 ms caps
    // that at ~10/s — fast enough to still read as a progressive fill, slow
    // enough that the grid isn't re-evaluated per image. Note a slow fill
    // (images arriving further apart than this) bumps on every image, which
    // is the right behavior: few images, each should appear promptly.
    private static let cacheVersionThrottle: Duration = .milliseconds(100)

    func scheduleRender() {
        task?.cancel()
        let bucket = widthBucket
        let tol = tolerance
        let range = prefetchRange
        let batchRequests = thumbnailRequests(in: range)
        let visibleCenter = (visibleTimeRange.lowerBound + visibleTimeRange.upperBound) / 2
        let shouldDebounce = isScrolling || isMagnifying
        // Slider/key zoom can emit new timestamps faster than a large source
        // decodes its first thumbnail. Geometry callbacks must share this
        // deadline too, or they immediately bypass the zoom debounce.
        let zoomDeadline = zoomRenderDeadline
        task = Task { [weak self] in
            if shouldDebounce {
                try? await Task.sleep(for: .milliseconds(80))
                if Task.isCancelled { return }
            }
            if let zoomDeadline, ContinuousClock.now < zoomDeadline {
                do { try await Task.sleep(until: zoomDeadline, clock: .continuous) }
                catch { return }
            }
            guard !Task.isCancelled, let self else { return }
            let missing = batchRequests.filter { request in
                self.cache.image(for: request.key(widthBucket: bucket)) == nil
            }
            if missing.isEmpty { return }
            // Prioritize cells closest to the visible center, then cap.
            // Off-center prefetch loses first when we have to drop.
            let prioritized = missing.sorted {
                abs(CMTimeGetSeconds($0.time) - visibleCenter) < abs(CMTimeGetSeconds($1.time) - visibleCenter)
            }
            // Select the nearest window first, then decode it in timeline order.
            // Center-out alternation repeatedly seeks across GOPs; chronological
            // requests measured ~3.4x faster on the 1920-wide test clip.
            let capped = prioritized.prefix(Self.maxInFlight).sorted { $0.time < $1.time }
            // nil means "nothing bumped yet", so the batch's first image lands
            // immediately instead of waiting out a throttle window.
            var lastBump: ContinuousClock.Instant?
            // Images stored but not yet signalled to the grid. Also stays false
            // for a batch cancelled before its first image, which is the common
            // case while dragging the zoom slider — without this those batches
            // would each fire a whole-grid invalidation for nothing.
            var pendingSinceBump = false
            // Cancellation may return from inside the loop. Publish every stored
            // image even then: the successor skips cache hits and might have no
            // new images with which to trigger another refresh.
            defer {
                if pendingSinceBump { self.cacheVersion &+= 1 }
            }
            for await (request, image) in self.provider.thumbnails(for: capped, targetWidth: bucket,
                                                                   tolerance: tol) {
                if Task.isCancelled { return }
                let key = request.key(widthBucket: bucket)
                self.cache.store(image, for: key, cost: ThumbnailCache.cost(of: image))
                pendingSinceBump = true
                let now = ContinuousClock.now
                let due = lastBump.map { now - $0 >= Self.cacheVersionThrottle } ?? true
                if due {
                    lastBump = now
                    pendingSinceBump = false
                    self.cacheVersion &+= 1
                }
            }
        }
    }
}
