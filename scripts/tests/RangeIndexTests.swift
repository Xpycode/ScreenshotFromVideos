// These tests enter at the index and plan APIs. The Ranges UI will be tested in Wave 3.
import AVFoundation
import Foundation

struct RangeTestFailure: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

@main struct RangeIndexTests {
    static func check(_ condition: Bool, _ message: String) throws {
        if !condition { throw RangeTestFailure(message) }
    }

    static func main() async {
        do { try await run() }
        catch {
            FileHandle.standardError.write(Data("FAIL \(error.localizedDescription)\n".utf8))
            exit(1)
        }
    }

    static func run() async throws {
        let directory = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        for fixture in NumberedMovieFixture.all {
            do { try await testFixture(fixture, in: directory) }
            catch {
                let detail = error as NSError
                let cause = detail.userInfo[NSUnderlyingErrorKey] as? NSError
                let underlying = cause.map { " (\($0.domain) \($0.code))" } ?? ""
                throw RangeTestFailure("\(fixture.name): \(detail.localizedDescription) [\(detail.domain) \(detail.code)]\(underlying)")
            }
        }
        try testMultipleSamples()
        print("PASS range selection, held/late lookups, multi-sample filtering, interruption and cancellation")
    }

    static func testFixture(_ fixture: NumberedMovieFixture, in directory: URL) async throws {
        let url = try await fixture.write(in: directory)
        let reference = try await fixture.readDecoded(at: url)
        try check(reference.map(\.time) == fixture.times, "\(fixture.name): decoded times \(reference.map { CMTimeGetSeconds($0.time) }) differ from authored \(fixture.times.map(CMTimeGetSeconds))")
        try check(reference.map(\.id) == Array(fixture.times.indices), "\(fixture.name): decoded frame IDs differ")

        let index = try await SourceFrameIndex.build(for: url)
        try check(index.frames.map(\.presentationTime) == reference.map(\.time), "\(fixture.name): index vs decoded times")
        try check(index.frames.map(\.ordinal) == reference.map(\.id), "\(fixture.name): index vs decoded IDs")
        try check(index.sourceURL == url, "Lost source identity")
        try check(index.frame(at: fixture.times.last!)?.ordinal == fixture.times.count - 1, "Last frame")
        try check(index.frame(at: fixture.endTime)?.ordinal == fixture.times.count - 1, "At movie end")
        try check(index.frame(at: .invalid) == nil, "Invalid playhead")
        if fixture.name == "variable" {
            let held = fixture.times[8] + CMTime(value: 1, timescale: 4)
            try check(index.frame(at: held)?.ordinal == 8, "Playhead in a held frame")
            try check(index.frame(at: fixture.times[9])?.ordinal == 9, "Boundary after a held frame")
            try check(fixture.times[1] - fixture.times[0] < CMTime(value: 1, timescale: 1_000), "Close timestamp fixture")
            try testPlans(index)
        }
        if fixture.name == "late" {
            try check(index.frame(at: .zero) == nil, "No frame displayed during the leading empty edit")
            let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
            generator.requestedTimeToleranceBefore = .zero
            generator.requestedTimeToleranceAfter = .zero
            for frame in index.frames {
                let result = try await generator.image(at: frame.presentationTime)
                try check(result.actualTime == frame.presentationTime, "Image generator disagrees with asset timeline")
            }
        }
        if fixture.name == "cut" {
            let plan = try RangeExportPlan(index: index, selectedRanges: [10...19, 0...9], interval: "4")
            try check(plan.groups.map { $0.entries.map(\.frame.ordinal) } == [[0, 4, 8], [10, 14, 18]], "Two cut ranges")
            try await testInterruptedRead(at: url)
            try await testEditedCoverage(at: url)
        }
        if fixture.reorders {
            let order = try await fixture.readCompressedTimes(at: url)
            try check(order != order.sorted() && order.sorted() == fixture.times, "Fixture must actually contain reordered H.264 frames")
        }
        print("PASS \(fixture.name) (\(reference.count) authored timestamps and decoded frame IDs)")
    }

    static func testPlans(_ index: SourceFrameIndex) throws {
        func plan(_ ranges: [ClosedRange<Int>], _ interval: String) throws -> RangeExportPlan {
            try RangeExportPlan(index: index, selectedRanges: ranges, interval: interval)
        }
        let overlap = try plan([4...12, 0...8], "4")
        try check(overlap.sourceURL == index.sourceURL && overlap.fileCount == 6, "Source identity and preview count")
        try check(overlap.groups.map(\.number) == [1, 2], "Source order group numbers")
        try check(overlap.groups.map { $0.entries.map(\.position) } == [[0, 1, 2], [0, 1, 2]], "Per-group positions")
        try check(overlap.groups.map { $0.entries.map(\.frame.ordinal) } == [[0, 4, 8], [4, 8, 12]], "Keep overlapping frames")
        try check(try plan([12...22], "4").groups[0].entries.map(\.frame) ==
            [index.frames[12], index.frames[16], index.frames[20]], "Inclusive manual range")
        try check(try plan([22...22], "4").fileCount == 1, "Single frame")
        try check(try plan([12...22], "1").groups[0].entries.map(\.frame.ordinal) == Array(12...22), "Interval 1")
        try check(try plan([3...8], String(Int.max)).groups[0].entries.map(\.frame.ordinal) == [3], "Oversized interval")
        for interval in ["", "0", "-1", "1.5", "hi", String(repeating: "9", count: 30)] {
            do {
                _ = try plan([0...1], interval)
                throw RangeTestFailure("Accepted interval '\(interval)'")
            } catch RangeExportPlan.ValidationError.invalidInterval { }
        }
        do {
            _ = try plan([], "4")
            throw RangeTestFailure("Accepted empty selection")
        } catch RangeExportPlan.ValidationError.noRange { }
        for range in [-1...0, 0...index.frames.count] {
            do {
                _ = try plan([range], "1")
                throw RangeTestFailure("Accepted out-of-index range")
            } catch RangeExportPlan.ValidationError.rangeOutsideSource { }
        }
    }

    static func testEditedCoverage(at url: URL) async throws {
        let asset = AVURLAsset(url: url)
        let source = try await asset.loadTracks(withMediaType: .video)[0]
        let composition = AVMutableComposition()
        let track = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)!
        let tenth = CMTime(value: 1, timescale: 10)
        let slice = CMTimeRange(start: .zero, duration: tenth)
        try track.insertTimeRange(slice, of: source, at: .zero)
        try track.insertTimeRange(slice, of: source, at: tenth + tenth)
        // A second track keeps the asset alive beyond the indexed first track.
        let longerTrack = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)!
        try longerTrack.insertTimeRange(CMTimeRange(start: .zero, duration: CMTime(value: 5, timescale: 10)), of: source, at: .zero)
        let edited = url.deletingLastPathComponent().appendingPathComponent("edited.mov")
        let index = try await SourceFrameIndex.build(asset: composition, sourceURL: edited)
        try check(index.frames.count == 6 && index.duration == CMTime(value: 5, timescale: 10), "Edited track and movie duration")
        let spans = index.displaySpans(for: 0...5)
        try check(spans == [CMTimeRange(start: .zero, duration: tenth),
                            CMTimeRange(start: tenth + tenth, duration: tenth)],
                  "Highlighted ranges omit empty edits and trailing non-video time")
        try check(index.frame(at: tenth) == nil, "Start of empty edit")
        try check(index.frame(at: CMTime(value: 15, timescale: 100)) == nil, "Inside empty edit")
        try check(index.frame(at: CMTime(value: 2, timescale: 10))?.ordinal == 3, "Video resumes after empty edit")
        try check(index.frame(at: CMTime(value: 4, timescale: 10)) == nil && index.frame(at: index.duration) == nil, "After the video track ends")
    }

    static func testInterruptedRead(at url: URL) async throws {
        let asset = AVURLAsset(url: url)
        let track = try await asset.loadTracks(withMediaType: .video)[0]
        let duration = try await asset.load(.duration)
        for cancelReader in [false, true] {
            let reader = try AVAssetReader(asset: asset)
            let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
            reader.add(output)
            try check(reader.startReading(), "Start interrupted reader")
            var count = 0
            do {
                _ = try SourceFrameIndex.read(sourceURL: url, duration: duration, mediaRanges: [CMTimeRange(start: .zero, duration: duration)], reader: reader) {
                    if count == 2 {
                        if cancelReader { reader.cancelReading() }
                        return nil
                    }
                    count += 1
                    return output.copyNextSampleBuffer()
                }
                throw RangeTestFailure("Published a partial index")
            } catch is CancellationError where cancelReader { }
              catch SourceFrameIndex.ReadError.incomplete where !cancelReader { }
            try check(count == 2, "Interrupted after two samples")
        }
        let task = Task {
            let reader = try AVAssetReader(asset: asset)
            let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
            reader.add(output)
            try check(reader.startReading(), "Start reader before cancelling task")
            var count = 0
            do {
                _ = try SourceFrameIndex.read(sourceURL: url, duration: duration,
                    mediaRanges: [CMTimeRange(start: .zero, duration: duration)], reader: reader) {
                    count += 1
                    if count == 2 { withUnsafeCurrentTask { $0?.cancel() } }
                    return output.copyNextSampleBuffer()
                }
                throw RangeTestFailure("Cancelled task published a partial index")
            } catch is CancellationError {
                try check(count == 2 && reader.status == .cancelled, "Cancel active reader between buffers")
                throw CancellationError()
            }
        }
        do {
            _ = try await task.value
            throw RangeTestFailure("Published index from cancelled task")
        } catch is CancellationError { }
    }

    static func testMultipleSamples() throws {
        let step = CMTime(value: 1, timescale: 30)
        var timing = CMSampleTimingInfo(duration: step, presentationTimeStamp: .zero, decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        let status = CMSampleBufferCreate(allocator: nil, dataBuffer: nil, dataReady: true, makeDataReadyCallback: nil,
            refcon: nil, formatDescription: nil, sampleCount: 3, sampleTimingEntryCount: 1, sampleTimingArray: &timing,
            sampleSizeEntryCount: 0, sampleSizeArray: nil, sampleBufferOut: &sample)
        try check(status == noErr, "Create multi-sample buffer (\(status))")
        guard let sample, let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true)
        else { throw RangeTestFailure("Missing multi-sample attachments") }
        let middle = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 1), to: CFMutableDictionary.self)
        CFDictionarySetValue(middle, Unmanaged.passUnretained(kCMSampleAttachmentKey_DoNotDisplay).toOpaque(),
            Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
        let editedStart = CMTime(value: 3, timescale: 1)
        try check(CMSampleBufferSetOutputPresentationTimeStamp(sample, newValue: editedStart) == noErr, "Apply edit")
        var times: [CMTime] = []
        try SourceFrameIndex.appendDisplayedTimes(from: sample, to: &times)
        try check(times == [editedStart, editedStart + step + step], "Multi-sample timing expansion and do-not-display")

        let records = [step, CMTime.invalid, step + step + step].map {
            CMSampleTimingInfo(duration: step, presentationTimeStamp: $0, decodeTimeStamp: .invalid)
        }
        let varied = try CMSampleBuffer(dataBuffer: nil, formatDescription: nil, numSamples: 3,
                                        sampleTimings: records, sampleSizes: [])
        times.removeAll()
        try SourceFrameIndex.appendDisplayedTimes(from: varied, to: &times)
        try check(times == [step, step + step + step], "Only skip the invalid timestamp in an explicit timing array")

        let untimed = try CMSampleBuffer(dataBuffer: nil, formatDescription: nil, numSamples: 3,
                                         sampleTimings: [], sampleSizes: [])
        times.removeAll()
        try SourceFrameIndex.appendDisplayedTimes(from: untimed, to: &times)
        try check(times.isEmpty, "A buffer without timing has no indexable frame")
    }
}
