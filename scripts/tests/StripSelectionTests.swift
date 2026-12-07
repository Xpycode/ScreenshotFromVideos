import AVFoundation

@main
struct StripSelectionTests {
    static func check(_ condition: Bool, _ message: String) {
        guard condition else {
            print("FAIL: \(message)")
            exit(1)
        }
    }

    @MainActor static func main() async throws {
        let renderer = ThumbnailRenderer(asset: AVMutableComposition())
        let cache = ThumbnailCache(totalCostLimit: 1024)
        let model = StripModel(duration: 28, nominalFPS: 1, cache: cache, provider: renderer)
        check(model.allTimes.count == 28 && model.allTimes.last?.seconds == 27,
              "28 seconds at 1 fps must have cells 0 through 27")
        for (ticks, frame) in [(0, 0), (1300, 13), (2700, 27), (1590, 15),
                               (557, 5), (599, 5), (600, 6), (2800, 27)] {
            let time = CMTime(value: Int64(ticks), timescale: 100)
            check(model.nominalFrame(at: time) == frame, "wrong frame counter at \(time.seconds)")
            check(model.activeThumbnail(at: time) == frame, "wrong outline at \(time.seconds)")
            let seconds = ticks == 2800 ? 28 : frame
            check(model.playheadTimecode(at: time) == String(format: "00:00:%02d:00", seconds),
                  "wrong timecode at \(time.seconds)")
        }

        let step = CMTime(value: 1001, timescale: 30000)
        let total = CMTimeMultiply(step, multiplier: 240)
        let ntsc = StripModel(duration: total.seconds, nominalFPS: Float(30000.0 / 1001.0),
                              minimumFrameDuration: step, cache: cache, provider: renderer)
        let nearestCoarseCell = ntsc.allTimes[1]
        check(ntsc.activeThumbnail(at: CMTimeMultiplyByRatio(nearestCoarseCell, multiplier: 3, divisor: 4)) == 1,
              "coarse zoom still selects the nearest sample")
        ntsc.zoomLevel = 12
        check(ntsc.allTimes.count == 240, "fractional-rate clip has one cell per nominal source frame")
        for index in 1..<240 {
            let start = CMTimeMultiply(step, multiplier: Int32(index))
            check(ntsc.allTimes[index] == start, "fractional-rate seek at cell \(index) is exact")
            check(ntsc.activeThumbnail(at: start) == index, "exact frame start selects its cell")
            check(ntsc.activeThumbnail(at: start - CMTime(value: 1, timescale: 60000)) == index - 1,
                  "one tick before the boundary still displays the earlier frame")
        }
        let partial = StripModel(duration: 3.2, nominalFPS: 1, cache: cache, provider: renderer)
        check(partial.allTimes.map(\.seconds) == [0, 1, 2, 3], "keep the final partial frame")
        check(partial.activeThumbnail(at: .invalid) == nil, "invalid player time clears the outline")
        // 61 H.264 frames at 30000/1001 fps in a movie with a 1000 Hz container clock.
        // ffmpeg -f lavfi -i color=size=32x32:rate=30000/1001 -frames:v 61
        //        -c:v libx264 -pix_fmt yuv420p -movie_timescale 1000 ntsc61.mp4
        let movie = try await VideoMetadataLoader.load(URL(fileURLWithPath: CommandLine.arguments[1]))
        let padded = StripModel(duration: movie.duration, nominalFPS: movie.nominalFrameRate,
                                minimumFrameDuration: movie.minimumFrameDuration, lastNominalFrame: movie.lastNominalFrame,
                                cache: cache, provider: renderer)
        padded.zoomLevel = 12
        check(padded.thumbnailCount == 61, "the 61-frame H.264 movie produced \(padded.thumbnailCount) cells")
        let movieEnd = CMTime(seconds: movie.duration, preferredTimescale: 1000)
        check(movieEnd > CMTimeMultiply(step, multiplier: 61), "fixture retains its rounded container end")
        check(padded.activeThumbnail(at: movieEnd) == 60 &&
              padded.allTimes.last == CMTimeMultiply(step, multiplier: 60),
              "the last thumbnail and counter point to the last available sample")
        print("PASS: held frames, backward seeks, duration endpoint, coarse zoom and fractional-rate boundaries")
    }
}
