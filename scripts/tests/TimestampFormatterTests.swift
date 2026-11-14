import Foundation
import CoreMedia

@main
struct TimestampFormatterTests {
    static func main() {
        var checks = 0
        func expect<T: Equatable>(_ actual: T, _ expected: T, _ label: String) {
            checks += 1
            guard actual == expected else {
                print("FAIL \(label): expected \(expected), got \(actual)")
                exit(1)
            }
        }
        func time(_ seconds: Double) -> CMTime { CMTime(seconds: seconds, preferredTimescale: 1_000_000) }
        // This fails on the original production formatter without triggering its divide-by-zero crash.
        expect(TimestampFormatter.timecode(from: time(4), fps: 0.5), "00:00:04:00", "sub-1 FPS elapsed seconds")
        for fps: Float in [0.25, 0.49, 0.5, 0.99] {
            for seconds in [4.0, 59.9, 60, 3599.9, 3600] {
                let whole = Int(seconds)
                let label = String(format: "%02d:%02d:%02d:00", whole / 3600, whole / 60 % 60, whole % 60)
                expect(TimestampFormatter.timecode(from: time(seconds), fps: fps), label, "fractional \(fps), \(seconds)")
            }
        }
        expect(TimestampFormatter.frameNumber(from: time(4), fps: 0.25), 1, "absolute fractional frame")
        for (fps, label): (Float, String) in [(1, "00:00:04:00"), (23.976, "00:00:04:00"), (29.97, "00:00:04:00"), (30, "00:00:04:00"), (42.31884, "00:00:04:01"), (59.94, "00:00:04:00")] {
            expect(TimestampFormatter.timecode(from: time(4), fps: fps), label, "nominal \(fps)")
        }
        for (seconds, label) in [(59.966667, "00:00:59:29"), (60.0, "00:01:00:00"), (3599.966667, "00:59:59:29"), (3600.0, "01:00:00:00")] {
            expect(TimestampFormatter.timecode(from: time(seconds), fps: 30), label, "transition \(seconds)")
        }
        // Original screenshot request labels: construct their requested times, not decoded samples.
        let screenshotFPS: Float = 42.31884
        for (second, frame) in [(3, 4), (3, 5), (3, 6), (3, 7), (4, 30), (4, 31), (4, 32), (4, 33), (5, 31), (5, 32), (5, 33), (5, 34)] {
            let absoluteFrame = second * 42 + frame
            let request = time(Double(absoluteFrame) / Double(screenshotFPS))
            expect(TimestampFormatter.timecode(from: request, fps: screenshotFPS),
                   String(format: "00:00:%02d:%02d", second, frame), "original screenshot label")
            expect(TimestampFormatter.frameNumber(from: request, fps: screenshotFPS), absoluteFrame, "original screenshot frame")
        }
        expect(TimestampFormatter.timecode(from: time(60), fps: 29.97), "00:00:59:28", "retain non-drop behavior")
        expect(TimestampFormatter.string(from: time(64.125)), "01:04.125", "milliseconds")
        expect(TimestampFormatter.string(from: time(3664.125)), "01:01:04.125", "hour milliseconds")
        let invalidTimes: [CMTime] = [.invalid, .indefinite, .positiveInfinity, .negativeInfinity, time(-1), CMTime(value: Int64.max, timescale: 1)]
        for invalid in invalidTimes {
            expect(TimestampFormatter.string(from: invalid), "00:00.000", "invalid milliseconds")
            expect(TimestampFormatter.timecode(from: invalid, fps: 30), "00:00:00:00", "invalid timecode")
            expect(TimestampFormatter.frameNumber(from: invalid, fps: 30), 0, "invalid frame")
        }
        for fps: Float in [0, -1, .nan, .infinity, -.infinity, .greatestFiniteMagnitude] {
            expect(TimestampFormatter.timecode(from: time(4), fps: fps), "00:00:00:00", "invalid FPS timecode")
            expect(TimestampFormatter.frameNumber(from: time(4), fps: fps), 0, "invalid FPS frame")
        }
        // Large representable values must not overflow intermediate f*60 or f*3600 products.
        expect(TimestampFormatter.timecode(from: .zero, fps: 1e17), "00:00:00:00", "large representable rate")
        expect(TimestampFormatter.timecode(from: CMTime(value: Int64.max, timescale: 2), fps: 30), "00:00:00:00", "frame product overflow")
        expect(TimestampFormatter.frameNumber(from: CMTime(value: Int64.max, timescale: 2), fps: 30), 0, "absolute product overflow")
        expect(TimestampFormatter.timecode(from: time(4), fps: .leastNonzeroMagnitude), "00:00:04:00", "tiny positive FPS")
        print("PASS: \(checks) timestamp formatter checks")
    }
}
