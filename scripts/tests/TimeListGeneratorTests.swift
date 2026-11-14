import Foundation
import CoreMedia

@main struct TimeListGeneratorTests {
    static func main() {
        var failures = 0
        var checks = 0
        func expect(_ condition: Bool, _ label: String) {
            checks += 1
            if !condition { print("FAIL \(label)"); failures += 1 }
        }
        // Characterize the production conversion defect independently of endpoint count.
        let original = TimeListGenerator.times(for: .intervalFrames(count: 1), duration: 2, fps: 30)
        for i in 0..<min(60, original.count) {
            expect(original[i].value == Int64(i * 20) && original[i].timescale == 600,
                   "30fps ordinal \(i): expected \(i * 20)/600 got \(original[i].value)/\(original[i].timescale)")
        }
        expect(original.count == 60, "2s/30fps has 60 requests")
        if failures > 0 { print("FAIL: conversion characterization; \(failures) failures"); exit(1) }
        func check(_ mode: ExtractionMode, _ duration: Double, _ fps: Float = 30, _ expected: [Double]? = nil) {
            let times = TimeListGenerator.times(for: mode, duration: duration, fps: fps)
            expect(TimeListGenerator.count(for: mode, duration: duration, fps: fps) == times.count, "count agrees duration=\(duration) fps=\(fps)")
            expect(times.allSatisfy { $0.isNumeric && CMTimeGetSeconds($0) >= 0 && CMTimeGetSeconds($0) < duration }, "half-open output")
            if let expected { expect(times.map(CMTimeGetSeconds) == expected, "expected \(expected), got \(times.map(CMTimeGetSeconds))") }
        }
        check(.interval(seconds: 1), 2, 30, [0, 1])
        check(.intervalFrames(count: 1), 12, 0.25, [0, 4, 8])
        check(.interval(seconds: 1), 0.1, 30, [0])
        check(.interval(seconds: 1), 2.1, 30, [0, 1, 2])
        for d in [Double(2).nextDown, 2, Double(2).nextUp, 0.0000001, 0.0001, 0.001, 1.9999, 2.0001] {
            for step in [0.0007, 0.01, 1.0 / 30, 0.5, 1, 2] { check(.interval(seconds: step), d) }
            for fps: Float in [0.25, 23.976, 29.97, 30, 42.31884, 59.94] { check(.intervalFrames(count: 1), d, fps) }
        }
        // Independent enumeration oracle checks completeness too: count/times
        // agreement alone could conceal both omitting the same valid requests.
        for duration in [Double(2).nextDown, 2, Double(2).nextUp, 0.0000001, 0.001, 0.12345] {
            for step in [0.00001, 0.0001, 0.0007, 1.0 / 30, 0.03, 0.4] {
                var expected: [Int64] = []
                for i in 0..<300_000 {
                    let seconds = Double(i) * step
                    let ticks = (Double(i) * (step * 600)).rounded()
                    if seconds >= duration || ticks / 600 >= duration { break }
                    expected.append(Int64(ticks))
                }
                let actual = TimeListGenerator.times(for: .interval(seconds: step), duration: duration)
                expect(actual.map(\.value) == expected, "complete fine-interval sequence \(duration)/\(step)")
                expect(TimeListGenerator.count(for: .interval(seconds: step), duration: duration) == expected.count, "O(1) count matches enumeration")
            }
        }
        // Fractional rates use nearest tick (ties away from zero), computed from the ordinal.
        for fps: Float in [0.25, 23.976, 29.97, 42.31884, 59.94] {
            let times = TimeListGenerator.times(for: .intervalFrames(count: 3), duration: 12, fps: fps)
            for (i, time) in times.enumerated() {
                expect(time.value == Int64((Double(i) * 1800 / Double(fps)).rounded()), "fractional ordinal tick rule")
            }
        }
        for d in [Double.nan, .infinity, -.infinity, 0, -1, .greatestFiniteMagnitude] {
            check(.interval(seconds: 1), d, 30, [])
        }
        for step in [Double.nan, .infinity, -.infinity, 0, -1, .leastNonzeroMagnitude] { check(.interval(seconds: step), 2, 30, []) }
        for fps: Float in [.nan, .infinity, -.infinity, 0, -1] { check(.intervalFrames(count: 1), 2, fps, []) }
        check(.intervalFrames(count: 0), 2, 30, [])
        check(.intervalFrames(count: -1), 2, 30, [])
        func t(_ s: Double) -> CMTime { CMTime(seconds: s, preferredTimescale: 60_000) }
        check(.timestamps([t(1), t(0), t(1), t(-1), t(2), t(2.1), t(1.9999), .invalid, .positiveInfinity]), 2, 30, [0, 1])
        check(.timestamps([t(1.999), t(2)]), 2, 30, [1199.0 / 600])
        check(.timestamps([t(0.5), t(0.5005)]), 2, 30, [0.5])
        let fps: Float = 42.31884
        let pairs = [(3,4),(3,5),(3,6),(3,7),(4,30),(4,31),(4,32),(4,33),(5,31),(5,32),(5,33),(5,34)]
        let requests = pairs.map { CMTime(seconds: Double($0.0 * 42 + $0.1) / Double(fps), preferredTimescale: 600) }
        let manual = TimeListGenerator.times(for: .timestamps(requests), duration: 8.608333333333333, fps: fps)
        expect(manual == requests, "all twelve original requested times survive unchanged")
        print("\(failures == 0 ? "PASS" : "FAIL"): \(checks) time-list checks; \(failures) failures")
        exit(failures == 0 ? 0 : 1)
    }
}
