import Foundation

struct RangeExportPlan: Sendable {
    enum ValidationError: LocalizedError {
        case noRange, invalidInterval, rangeOutsideSource

        var errorDescription: String? {
            switch self {
            case .noRange: "Select a range to export."
            case .invalidInterval: "Enter a positive whole number for the frame interval."
            case .rangeOutsideSource: "The selected range extends outside the video."
            }
        }
    }

    struct Entry: Sendable {
        /// Zero based, for adding the user's preferred starting number.
        let position: Int
        let frame: SourceFrameIndex.Frame
    }

    struct Group: Sendable {
        /// One based, in source order. Each group gets its own destination.
        let number: Int
        let range: ClosedRange<Int>
        let entries: [Entry]
    }

    let sourceURL: URL
    let groups: [Group]
    var fileCount: Int { groups.reduce(0) { $0 + $1.entries.count } }

    init(index: SourceFrameIndex, selectedRanges: [ClosedRange<Int>], interval: String) throws {
        guard !selectedRanges.isEmpty else { throw ValidationError.noRange }
        guard let step = Int(interval.trimmingCharacters(in: .whitespacesAndNewlines)), step > 0 else {
            throw ValidationError.invalidInterval
        }
        sourceURL = index.sourceURL
        let ordered = selectedRanges.sorted { ($0.lowerBound, $0.upperBound) < ($1.lowerBound, $1.upperBound) }
        groups = try ordered.enumerated().map { offset, range in
            guard index.frames.indices.contains(range.lowerBound), index.frames.indices.contains(range.upperBound) else {
                throw ValidationError.rangeOutsideSource
            }
            // Counting positions first also handles Int.max as a valid interval.
            let lastPosition = (range.upperBound - range.lowerBound) / step
            let entries = (0...lastPosition).map { position in
                Entry(position: position, frame: index.frames[range.lowerBound + position * step])
            }
            return Group(number: offset + 1, range: range, entries: entries)
        }
    }
}
