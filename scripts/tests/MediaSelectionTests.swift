import CoreMedia
import Foundation

/// Headless checks for the backend-neutral frame keys (Core/Media) and MKV ordinal selection.
@main struct MediaSelectionTests {
    nonisolated(unsafe) static var checks = 0
    nonisolated(unsafe) static var failures = 0

    static func expect(_ condition: Bool, _ label: @autoclosure () -> String) {
        checks += 1
        if !condition { print("FAIL \(label())"); failures += 1 }
    }

    static let generation = UUID()
    static let ms = MediaTimeBase(numerator: 1, denominator: 1000)!
    static let mpegTS = MediaTimeBase(numerator: 1, denominator: 90000)!
    static let ntsc = MediaTimeBase(numerator: 1001, denominator: 30000)!

    static func index(_ pts: [Int64], end: Int64, timeBase: MediaTimeBase = ms,
                      generation: UUID = generation, stream: Int = 0) -> MediaFrameIndex {
        guard let index = MediaFrameIndex(generation: generation, streamIndex: stream, timeBase: timeBase,
                                          presentationTimestamps: pts, displayEnd: end) else {
            fatalError("fixture index rejected: \(pts) end \(end)")
        }
        return index
    }

    static func seconds(_ numerator: Int64, _ denominator: Int64 = 1) -> MediaRational {
        MediaRational(numerator: numerator, denominator: denominator)!
    }

    static func ordinals(_ selection: OrdinalSelection?) -> [Int]? {
        selection?.entries.map { $0.frame.ordinal ?? -1 }
    }

    /// Independent oracle: walk the instants with rational comparisons and the index's own lookup.
    static func oracle(_ index: MediaFrameIndex, every interval: MediaRational) -> [Int] {
        var result: [Int] = []
        var k: Int64 = 0
        while true {
            let instant = seconds(k * interval.numerator, interval.denominator)
            if instant >= index.clipEnd { break }
            if let frame = index.frame(at: instant) { result.append(frame.ordinal!) }
            k += 1
        }
        return result
    }

    static func main() {
        twentyEightFrames()
        offsetClip()
        emptyAndInvalid()
        endpoints()
        equalPTS()
        cmTimeRoundTrips()
        keyResolution()
        oracleAgreement()
        print("\(checks) checks, \(failures) failures")
        if failures > 0 { print("FAIL: MediaSelectionTests"); exit(1) }
        print("PASS: MediaSelectionTests")
    }

    /// Spec: 28-frame 1 fps clip → Interval 10 s writes 0, 10, 20; Manual first+last writes 0, 27.
    static func twentyEightFrames() {
        let clip = index((0..<28).map { Int64($0) * 1000 }, end: 28_000)
        let interval = OrdinalSelection.everySeconds(seconds(10), in: clip)
        expect(ordinals(interval) == [0, 10, 20], "28f every 10 s → 0, 10, 20, got \(String(describing: ordinals(interval)))")
        expect(interval?.entries.map(\.position) == [0, 1, 2], "28f positions 0, 1, 2")
        expect(interval?.entries.map(\.sampleTime) == [seconds(0), seconds(10), seconds(20)], "28f sample instants")
        expect(OrdinalSelection.count(everySeconds: seconds(10), in: clip) == 3, "28f predicted count 3")
        let manual = OrdinalSelection.manual([clip.frames[27], clip.frames[0], clip.frames[27], clip.frames[0]], in: clip)
        expect(ordinals(manual) == [0, 27], "28f manual first+last → 0, 27, got \(String(describing: ordinals(manual)))")
        expect(manual.unresolved.isEmpty, "28f manual all resolved")
        expect(manual.entries.allSatisfy { $0.sampleTime == nil }, "manual has no sample instants")
        expect(ordinals(OrdinalSelection.everyFrames(10, in: clip)) == [0, 10, 20], "28f every 10 frames")
        // Frame 28 is never produced, whatever the mode.
        let every = [OrdinalSelection.everySeconds(seconds(1), in: clip), OrdinalSelection.everyFrames(1, in: clip),
                     OrdinalSelection.everySeconds(seconds(1, 2), in: clip)]
        expect(every.allSatisfy { ordinals($0)?.last == 27 && ordinals($0)!.allSatisfy { $0 < 28 } }, "28f never yields 28")
        expect(ordinals(every[0]) == Array(0..<28), "28f every second → each frame once")
        expect(ordinals(every[2]) == (0..<28).flatMap { [$0, $0] }, "28f every half second → each frame twice")
        expect(Set(every[2]!.entries).count == 56, "repeated pictures are distinct entries")
        expect(clip.frame(at: seconds(28)) == nil, "28f endpoint holds no picture")
        expect(clip.frame(at: seconds(27_999, 1000))?.ordinal == 27, "28f last picture held until the end")
    }

    /// Spec: pictures at 0.5, 1 and 3 s, ending at 4 s → every second 1, 1, 2; every second frame 0, 2.
    static func offsetClip() {
        for (timeBase, scale) in [(ms, Int64(1000)), (mpegTS, Int64(90_000))] {
            let clip = index([scale / 2, scale, 3 * scale], end: 4 * scale, timeBase: timeBase)
            let label = "offset@\(timeBase)"
            let seconds1 = OrdinalSelection.everySeconds(seconds(1), in: clip)
            expect(ordinals(seconds1) == [1, 1, 2], "\(label) every second → 1, 1, 2, got \(String(describing: ordinals(seconds1)))")
            expect(seconds1?.entries.map(\.position) == [0, 1, 2], "\(label) distinct positions")
            expect(seconds1?.entries.map(\.sampleTime) == [seconds(1), seconds(2), seconds(3)], "\(label) samples at 1, 2, 3 s")
            expect(Set(seconds1!.entries).count == 3, "\(label) repeated ordinal 1 gives distinct entries")
            expect(OrdinalSelection.count(everySeconds: seconds(1), in: clip) == 3, "\(label) predicted count matches")
            let frames2 = OrdinalSelection.everyFrames(2, in: clip)
            expect(ordinals(frames2) == [0, 2], "\(label) every second frame → 0, 2")
            expect(OrdinalSelection.count(everyFrames: 2, in: clip) == 2, "\(label) frame count prediction")
            expect(ordinals(OrdinalSelection.everySeconds(seconds(1, 2), in: clip)) == [0, 1, 1, 1, 1, 2, 2],
                   "\(label) every half second skips only the gap at 0")
            expect(ordinals(OrdinalSelection.everySeconds(seconds(5), in: clip)) == [], "\(label) only instant 0 is in the gap")
            expect(OrdinalSelection.count(everySeconds: seconds(5), in: clip) == 0, "\(label) gap-only count 0")
            expect(clip.frame(at: seconds(1, 4)) == nil, "\(label) leading gap holds no picture")
            expect(clip.frame(at: seconds(4)) == nil, "\(label) endpoint holds no picture")
            expect(clip.frame(at: seconds(0)) == nil, "\(label) clip clock includes the gap (no rebase)")
            expect(clip.frames[0].clipTime == seconds(1, 2), "\(label) first picture at 0.5 s on the clip clock")
            expect(clip.displayEnd(ofOrdinal: 1) == 3 * scale, "\(label) picture lasts until the next PTS")
            expect(clip.displayEnd(ofOrdinal: 2) == 4 * scale, "\(label) last picture lasts until the endpoint")
        }
    }

    static func emptyAndInvalid() {
        let empty = index([], end: 0)
        expect(empty.count == 0 && empty.sourceFrames.isEmpty, "empty index")
        expect(OrdinalSelection.everyFrames(1, in: empty)?.count == 0, "empty every frame → nothing")
        expect(OrdinalSelection.count(everyFrames: 3, in: empty) == 0, "empty frame count 0")
        expect(OrdinalSelection.everySeconds(seconds(1), in: empty)?.count == 0, "empty every second → nothing")
        expect(OrdinalSelection.count(everySeconds: seconds(1), in: empty) == 0, "empty seconds count 0")
        let stray = MediaFrame(generation: generation, streamIndex: 0, ordinal: 0, pts: 0, timeBase: ms)!
        let manual = OrdinalSelection.manual([stray], in: empty)
        expect(manual.count == 0 && manual.unresolved == [stray], "empty manual reports the unresolved key")
        expect(OrdinalSelection.manual([], in: empty).count == 0, "empty manual list")
        expect(empty.frame(at: seconds(0)) == nil, "empty index holds nothing")

        let clip = index([0, 1000], end: 2000)
        expect(OrdinalSelection.everyFrames(0, in: clip) == nil, "every 0 frames rejected")
        expect(OrdinalSelection.everyFrames(-2, in: clip) == nil, "negative frame step rejected")
        expect(OrdinalSelection.count(everyFrames: 0, in: clip) == nil, "count for 0 frames rejected")
        expect(OrdinalSelection.everySeconds(seconds(0), in: clip) == nil, "every 0 s rejected")
        expect(OrdinalSelection.everySeconds(seconds(-1), in: clip) == nil, "negative interval rejected")
        expect(OrdinalSelection.count(everySeconds: seconds(0), in: clip) == nil, "count for 0 s rejected")
        expect(ordinals(OrdinalSelection.everyFrames(Int.max, in: clip)) == [0], "huge frame step gives ordinal 0")
        expect(ordinals(OrdinalSelection.everySeconds(seconds(Int64.max / 2), in: clip)) == [0], "huge interval gives instant 0")

        expect(MediaFrameIndex(generation: generation, streamIndex: 0, timeBase: ms,
                               presentationTimestamps: [0, 2000, 1000], displayEnd: 3000) == nil, "decreasing PTS rejected")
        expect(MediaFrameIndex(generation: generation, streamIndex: 0, timeBase: ms,
                               presentationTimestamps: [0, 1000], displayEnd: 1000) == nil, "endpoint at last PTS rejected")
        expect(MediaTimeBase(numerator: 0, denominator: 1000) == nil, "zero time base rejected")
        expect(MediaTimeBase(numerator: 1, denominator: -1) == nil, "negative time base rejected")
        expect(MediaFrame(generation: generation, streamIndex: 0, ordinal: -1, pts: 0, timeBase: ms) == nil, "negative ordinal rejected")
    }

    static func endpoints() {
        let clip = index((0..<28).map { Int64($0) * 1000 }, end: 28_000)
        expect(ordinals(OrdinalSelection.everySeconds(seconds(7), in: clip)) == [0, 7, 14, 21], "28f every 7 s excludes 28")
        expect(ordinals(OrdinalSelection.everySeconds(seconds(14), in: clip)) == [0, 14], "28f every 14 s excludes 28")
        expect(ordinals(OrdinalSelection.everySeconds(seconds(28), in: clip)) == [0], "28f every 28 s gives only 0")
        expect(ordinals(OrdinalSelection.everySeconds(seconds(100), in: clip)) == [0], "interval past the end gives only 0")
        expect(ordinals(OrdinalSelection.everyFrames(27, in: clip)) == [0, 27], "every 27 frames reaches the last")
        expect(ordinals(OrdinalSelection.everyFrames(28, in: clip)) == [0], "every 28 frames stops at the count")

        // 29.97 fps (1001/30000): 30 pictures end at 1.001 s. One second holds picture 29, not 30.
        let ntscClip = index((0..<30).map { Int64($0) }, end: 30, timeBase: ntsc)
        expect(ordinals(OrdinalSelection.everySeconds(seconds(1), in: ntscClip)) == [0, 29], "29.97 every second → 0, 29")
        expect(ordinals(OrdinalSelection.everySeconds(seconds(1001, 30000), in: ntscClip)) == Array(0..<30),
               "29.97 every frame duration → every picture exactly once")
        expect(ordinals(OrdinalSelection.everySeconds(seconds(1001, 3000), in: ntscClip)) == [0, 10, 20],
               "29.97 every ten frame durations")

        // Decimal intervals are exact: 0.3 s means 3/10 s, not the binary 0.2999…
        expect(MediaRational(decimalSeconds: 0.3) == seconds(3, 10), "0.3 parses as 3/10")
        expect(MediaRational(decimalSeconds: 10) == seconds(10), "10.0 parses as 10")
        expect(MediaRational(decimalSeconds: 1e-5) == seconds(1, 100_000), "1e-05 parses exactly")
        expect(MediaRational(decimalSeconds: 2.5e3) == seconds(2500), "2.5e3 parses exactly")
        expect(MediaRational(decimalSeconds: .nan) == nil && MediaRational(decimalSeconds: .infinity) == nil,
               "non-finite seconds rejected")
        let tenths = index((0..<10).map { Int64($0) }, end: 10, timeBase: MediaTimeBase(numerator: 1, denominator: 10)!)
        let every03 = OrdinalSelection.everySeconds(MediaRational(decimalSeconds: 0.3)!, in: tenths)
        expect(ordinals(every03) == [0, 3, 6, 9], "every 0.3 s lands exactly on 0.3 s pictures, got \(String(describing: ordinals(every03)))")
    }

    static func equalPTS() {
        let clip = index([0, 1000, 1000, 2000], end: 3000)
        expect(clip.frames[1] != clip.frames[2], "equal-PTS pictures differ by ordinal")
        expect(Set(clip.frames).count == 4, "equal-PTS pictures hash distinctly")
        expect(ordinals(OrdinalSelection.everyFrames(1, in: clip)) == [0, 1, 2, 3], "every frame keeps both tied pictures")
        let manual = OrdinalSelection.manual([clip.frames[2], clip.frames[1], clip.frames[2]], in: clip)
        expect(ordinals(manual) == [1, 2], "manual keeps tied pictures distinct and dedupes repeats")
        let pending = MediaFrame(generation: generation, streamIndex: 0, ordinal: nil, pts: 1000, timeBase: ms)!
        expect(clip.resolve(pending) == nil, "pending key with a tied PTS is ambiguous")
        let reported = OrdinalSelection.manual([pending, clip.frames[0]], in: clip)
        expect(ordinals(reported) == [0] && reported.unresolved == [pending], "ambiguous manual key is reported, not guessed")
        // A tie's earlier member is never held: it ends where it starts.
        expect(ordinals(OrdinalSelection.everySeconds(seconds(1), in: clip)) == [0, 2, 3], "every second holds the last tied picture")
        expect(clip.displayEnd(ofOrdinal: 1) == 1000 && clip.displayEnd(ofOrdinal: 2) == 2000, "tie display ends")
        expect(clip.frame(at: seconds(1))?.ordinal == 2, "held picture at a tie is the last of the group")
        let sourceFrames = clip.sourceFrames
        expect(sourceFrames.map(\.ordinal) == [0, 1, 2, 3], "native frames keep ordinals")
        expect(sourceFrames[1] != sourceFrames[2], "native frames stay distinct at a tie")
    }

    static func cmTimeRoundTrips() {
        for timeBase in [ms, mpegTS, ntsc] {
            let num = Int64(timeBase.numerator)
            let limit = Int64.max / num
            for pts in [0, 1, -1, 2, 999, 12_345, 1 << 33, -(1 << 33), limit - 1, limit, -limit] as [Int64] {
                let label = "\(pts)@\(timeBase)"
                guard let frame = MediaFrame(generation: generation, streamIndex: 1, ordinal: 0, pts: pts, timeBase: timeBase) else {
                    expect(false, "\(label) frame constructible")
                    continue
                }
                let time = frame.presentationTime
                expect(time.value == pts * num && time.timescale == timeBase.denominator, "\(label) value = pts·num, timescale = den")
                expect(timeBase.ticks(exactly: time) == pts, "\(label) CMTime → pts round trip")
                expect(timeBase.time(ticks: pts) == time, "\(label) pts → CMTime")
                expect(MediaRational(time) == frame.clipTime, "\(label) CMTime and clip time agree exactly")
                let (doubledValue, overflow) = pts.multipliedReportingOverflow(by: num * 2)
                if let doubled = Int32(exactly: Int64(timeBase.denominator) * 2), !overflow {
                    expect(timeBase.ticks(exactly: CMTime(value: doubledValue, timescale: doubled)) == pts,
                           "\(label) exact on another timescale")
                }
                let native = MediaFrame(generation: generation, streamIndex: 1, ordinal: 0, presentationTime: time)
                expect(native?.presentationTime == time && native?.pts == time.value, "\(label) native bridge keeps the CMTime")
            }
            if num > 1 {
                expect(MediaFrame(generation: generation, streamIndex: 0, ordinal: 0, pts: limit + 1, timeBase: timeBase) == nil,
                       "\(timeBase) overflowing pts rejected")
            }
            // Ordering is preserved through the bridge, including adjacent ticks.
            let times = [-3, -1, 0, 1, 2, 90_000, 90_001].map { timeBase.time(ticks: Int64($0))! }
            expect(zip(times, times.dropFirst()).allSatisfy { CMTimeCompare($0, $1) < 0 }, "\(timeBase) order preserved")
            expect(timeBase.ticks(exactly: CMTime(value: 1, timescale: 7)) == nil, "\(timeBase) off-grid time rejected")
            expect(timeBase.ticks(exactly: .invalid) == nil && timeBase.ticks(exactly: .positiveInfinity) == nil,
                   "\(timeBase) non-numeric time rejected")
        }
        expect(MediaFrame(generation: generation, streamIndex: 0, ordinal: 0, pts: .min, timeBase: ms) == nil,
               "Int64.min pts rejected")
        expect(abs(CMTimeGetSeconds(MediaFrame(generation: generation, streamIndex: 0, ordinal: 0, pts: 1, timeBase: ntsc)!
            .presentationTime) - 1001.0 / 30000.0) < 1e-15, "1001/30000 seconds")
        // SourceFrameIndex.Frame conversion both ways.
        let frame = MediaFrame(generation: generation, streamIndex: 0, ordinal: 7, pts: 7007, timeBase: ntsc)!
        let source = frame.sourceFrame
        expect(source?.ordinal == 7 && source?.presentationTime == frame.presentationTime, "MediaFrame → SourceFrameIndex.Frame")
        let back = source.flatMap { MediaFrame($0, generation: generation, streamIndex: 0) }
        expect(back?.presentationTime == frame.presentationTime && back?.ordinal == 7, "SourceFrameIndex.Frame → MediaFrame")
        expect(MediaFrame(generation: generation, streamIndex: 0, ordinal: nil, pts: 1, timeBase: ms)?.sourceFrame == nil,
               "pending key has no native frame")
    }

    static func keyResolution() {
        let clip = index((0..<28).map { Int64($0) * 1000 }, end: 28_000)
        let pending = MediaFrame(generation: generation, streamIndex: 0, ordinal: nil, pts: 5000, timeBase: ms)!
        expect(pending != clip.frames[5], "pending key differs from its resolved form")
        expect(clip.resolve(pending) == clip.frames[5], "pending key resolves by exact PTS")
        expect(pending.withOrdinal(5) == clip.frames[5], "withOrdinal completes the key")
        let stale = MediaFrame(generation: UUID(), streamIndex: 0, ordinal: 5, pts: 5000, timeBase: ms)!
        let wrongTrack = MediaFrame(generation: generation, streamIndex: 1, ordinal: 5, pts: 5000, timeBase: ms)!
        let wrongBase = MediaFrame(generation: generation, streamIndex: 0, ordinal: 5, pts: 5, timeBase: MediaTimeBase(numerator: 1, denominator: 1)!)!
        let mismatch = MediaFrame(generation: generation, streamIndex: 0, ordinal: 6, pts: 5000, timeBase: ms)!
        let absent = MediaFrame(generation: generation, streamIndex: 0, ordinal: nil, pts: 5500, timeBase: ms)!
        let beyond = MediaFrame(generation: generation, streamIndex: 0, ordinal: 28, pts: 28_000, timeBase: ms)!
        for (frame, label) in [(stale, "stale generation"), (wrongTrack, "wrong track"), (wrongBase, "other time base"),
                               (mismatch, "ordinal/PTS mismatch"), (absent, "absent PTS"), (beyond, "ordinal past the end")] {
            expect(clip.resolve(frame) == nil, "\(label) refused")
        }
        let manual = OrdinalSelection.manual([pending, clip.frames[5], stale, mismatch, stale, clip.frames[2]], in: clip)
        expect(ordinals(manual) == [2, 5], "manual dedupes pending and resolved keys of one picture")
        expect(manual.unresolved == [stale, mismatch], "manual reports each unresolved key once")
        expect(manual.entries.map(\.position) == [0, 1], "manual positions follow ordinal order")
    }

    /// The O(1) counts and the walking selection must match an independent instant-by-instant oracle.
    static func oracleAgreement() {
        let clips: [(String, MediaFrameIndex)] = [
            ("28f", index((0..<28).map { Int64($0) * 1000 }, end: 28_000)),
            ("offset", index([500, 1000, 3000], end: 4000)),
            ("vfr-hold", index([0, 33, 67, 100, 2100, 2133, 2167, 2167, 5000], end: 5033)),
            ("negative-start", index([-40, 0, 40, 80], end: 120)),
            ("late-single", index([2_700_000], end: 2_700_001, timeBase: mpegTS)),
            ("ntsc", index((0..<90).map { Int64($0) }, end: 90, timeBase: ntsc)),
        ]
        let intervals = [seconds(1), seconds(1, 2), seconds(1, 3), seconds(3, 10), seconds(7, 100), seconds(2),
                         seconds(1001, 30000), seconds(1, 1000), seconds(33, 1000), seconds(5)]
        for (name, clip) in clips {
            for interval in intervals {
                let expected = oracle(clip, every: interval)
                let actual = OrdinalSelection.everySeconds(interval, in: clip)
                expect(ordinals(actual) == expected, "\(name) every \(interval) s matches oracle")
                expect(OrdinalSelection.count(everySeconds: interval, in: clip) == expected.count, "\(name) every \(interval) s count")
                expect(actual?.entries.map(\.position) == Array(expected.indices), "\(name) every \(interval) s positions")
                expect(actual?.entries.allSatisfy { $0.sampleTime! < clip.clipEnd && clip.frame(at: $0.sampleTime!) == $0.frame } == true,
                       "\(name) every \(interval) s instants resolve to their entries")
            }
            for step in 1...5 {
                let expected = Array(stride(from: 0, to: clip.count, by: step))
                expect(ordinals(OrdinalSelection.everyFrames(step, in: clip)) == expected, "\(name) every \(step) frames")
                expect(OrdinalSelection.count(everyFrames: step, in: clip) == expected.count, "\(name) every \(step) frames count")
            }
        }
    }
}
