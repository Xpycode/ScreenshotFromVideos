//
//  TimeListGenerator+Indexed.swift
//  ScreenshotFromVideos
//
//  Interval and Manual selection for indexed (MKV) clips. Every rule is exact: ordinals and
//  integer PTS through `OrdinalSelection`, never the 600-tick clock, the nominal frame rate or
//  millisecond deduplication that the native paths use.
//

import Foundation
import CoreMedia

extension TimeListGenerator {
    /// The pictures an indexed clip exports for `mode`. `manual` supplies the queued keys for
    /// `.timestamps` (the mode's own times are ignored). nil when the interval is not a positive,
    /// representable number.
    static func selection(for mode: ExtractionMode, in index: MediaFrameIndex,
                          manual: [MediaFrame]) -> OrdinalSelection? {
        switch mode {
        case .interval(let seconds):
            guard let interval = MediaRational(decimalSeconds: seconds) else { return nil }
            return OrdinalSelection.everySeconds(interval, in: index)
        case .intervalFrames(let count):
            return OrdinalSelection.everyFrames(count, in: index)
        case .timestamps:
            return OrdinalSelection.manual(manual, in: index)
        }
    }

    /// Entry count of `selection(for:in:manual:)`; 0 when there is none. O(1) for intervals.
    static func count(for mode: ExtractionMode, in index: MediaFrameIndex, manual: [MediaFrame]) -> Int {
        switch mode {
        case .interval(let seconds):
            guard let interval = MediaRational(decimalSeconds: seconds) else { return 0 }
            return OrdinalSelection.count(everySeconds: interval, in: index) ?? 0
        case .intervalFrames(let count):
            return OrdinalSelection.count(everyFrames: count, in: index) ?? 0
        case .timestamps:
            return OrdinalSelection.manual(manual, in: index).count
        }
    }
}

extension SourceFrameIndex {
    /// The native index shape for an indexed clip, so range marking, planning and highlights share
    /// one code path. Times are exact (value = pts·num, timescale = den). The clip spans from its
    /// first picture to its end, so the leading gap has no source frame. nil for an empty index.
    init?(indexed index: MediaFrameIndex, sourceURL: URL) {
        guard let first = index.frames.first else { return nil }
        let end = index.displayEndTime
        self.init(sourceURL: sourceURL, frames: index.sourceFrames, duration: end,
                  mediaRanges: [CMTimeRange(start: first.presentationTime, end: end)])
    }
}
