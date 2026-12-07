import CoreGraphics
import CryptoKit
import Foundation
import ImageIO
import MKVReaderShim
import Synchronization
import UniformTypeIdentifiers

/// Headless checks for the MKV frame reader (direct-MKV task 2.1) against the 1.3 fixture run.
/// Pixels are judged by the fixture's own marker verifier (`bin/marker-verifier`) from PNG files
/// this program writes, never by the reader's own idea of which picture it decoded.
/// Usage: MKVReaderTests <fixture-run> <evidence-dir>
@main struct MKVReaderTests {
    static func main() async {
        let arguments = CommandLine.arguments
        guard arguments.count == 3 else {
            print("usage: MKVReaderTests <fixture-run> <evidence-dir>")
            exit(2)
        }
        let run = URL(fileURLWithPath: arguments[1], isDirectory: true)
        let evidence = URL(fileURLWithPath: arguments[2], isDirectory: true)
        do {
            try await Suite(run: run, evidence: evidence).run()
        } catch {
            tally.expect(false, "suite aborted: \(error)")
        }
        let (checks, failures) = tally.totals
        print("SUMMARY checks=\(checks) failures=\(failures)")
        exit(failures == 0 ? 0 : 1)
    }
}

// MARK: - Tally and helpers

final class Tally: Sendable {
    private let state = Mutex<(checks: Int, failures: Int)>((0, 0))

    func expect(_ condition: Bool, _ label: @autoclosure () -> String) {
        let message = condition ? nil : label()
        state.withLock { state in
            state.checks += 1
            if !condition { state.failures += 1 }
        }
        if let message { print("FAIL \(message)") }
    }

    var totals: (Int, Int) { state.withLock { ($0.checks, $0.failures) } }
}

let tally = Tally()

func expect(_ condition: Bool, _ label: @autoclosure () -> String) { tally.expect(condition, label()) }

/// Expects `body` to throw an error accepted by `matches`.
func expectThrows<T>(_ label: String, _ body: () async throws -> T, _ matches: (any Error) -> Bool) async {
    do {
        _ = try await body()
        expect(false, "\(label): expected an error, got a result")
    } catch {
        expect(matches(error), "\(label): unexpected error \(error)")
    }
}

func isRead(_ expected: MediaReadError) -> (any Error) -> Bool { { ($0 as? MediaReadError) == expected } }
func isOpen(_ expected: MediaOpenError) -> (any Error) -> Bool { { ($0 as? MediaOpenError) == expected } }

final class Recorder<Value: Sendable>: Sendable {
    private let values = Mutex<[Value]>([])
    func append(_ value: Value) { values.withLock { $0.append(value) } }
    var all: [Value] { values.withLock { $0 } }
}

/// Opens once, so a task can wait for something set up after it was created.
final class Gate: Sendable {
    private let state = Mutex<(open: Bool, waiters: [CheckedContinuation<Void, Never>])>((false, []))

    func wait() async {
        await withCheckedContinuation { continuation in
            let resume = state.withLock { state -> Bool in
                if state.open { return true }
                state.waiters.append(continuation)
                return false
            }
            if resume { continuation.resume() }
        }
    }

    func open() {
        let waiters = state.withLock { state in
            state.open = true
            defer { state.waiters = [] }
            return state.waiters
        }
        waiters.forEach { $0.resume() }
    }
}

final class TaskBox: Sendable {
    private let task = Mutex<Task<MediaFrameIndex, any Error>?>(nil)
    func set(_ value: Task<MediaFrameIndex, any Error>) { task.withLock { $0 = value } }
    func cancel() { task.withLock { $0?.cancel() } }
}

func sha256(_ url: URL) throws -> String {
    SHA256.hash(data: try Data(contentsOf: url)).map { String(format: "%02x", $0) }.joined()
}

func writePNG(_ image: CGImage, to url: URL) throws {
    guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)
    else { throw CocoaError(.fileWriteUnknown) }
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
}

// MARK: - Manifest

struct Patch: Sendable {
    let name: String
    let x, y, w, h: Int
    let rgb: [Int]
    let tolerance: Int
}

struct TrackFacts: Sendable {
    let index: Int
    let markerTrack: Int
    let pts: [Int64]
    let displayEnd: Int64
    let displayWidth: Int
    let displayHeight: Int
    let keyframeOrdinals: [Int]
}

struct FixtureFacts: Sendable {
    let id: String
    let url: URL
    let sha256: String
    let expectedOpen: String
    let selectedIndex: Int?
    let tracks: [TrackFacts]
    let hasAudio: Bool
    /// Clip-clock seconds and the expected result: an ordinal, "gap" or "endpoint_excluded".
    let everySecond: [(seconds: Int64, result: String)]
    let patches: [Patch]

    var selected: TrackFacts? { tracks.first { $0.index == selectedIndex } }
}

func loadManifest(_ run: URL) throws -> [String: FixtureFacts] {
    let data = try Data(contentsOf: run.appendingPathComponent("manifest.json"))
    guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
          let fixtures = root["fixtures"] as? [[String: Any]] else { throw CocoaError(.fileReadCorruptFile) }
    var result: [String: FixtureFacts] = [:]
    for fixture in fixtures {
        guard let id = fixture["id"] as? String,
              let containers = fixture["containers"] as? [String: Any],
              let mkv = containers["mkv"] as? [String: Any],
              let path = mkv["absolute_path"] as? String,
              let sha = mkv["sha256"] as? String else { continue }
        var tracks: [TrackFacts] = []
        for track in mkv["video_tracks"] as? [[String: Any]] ?? [] {
            let display = track["display_size"] as? [Int] ?? [0, 0]
            tracks.append(TrackFacts(index: track["index"] as? Int ?? -1, markerTrack: track["marker_track"] as? Int ?? -1,
                                     pts: (track["pts"] as? [Int] ?? []).map(Int64.init),
                                     displayEnd: Int64(track["display_end_pts"] as? Int ?? -1),
                                     displayWidth: display[0], displayHeight: display[1],
                                     keyframeOrdinals: track["keyframe_ordinals"] as? [Int] ?? []))
        }
        var samples: [(Int64, String)] = []
        if let selected = mkv["selected_samples"] as? [String: Any],
           let seconds = selected["every_1_second_from_clip_zero"] as? [[String: Any]] {
            for sample in seconds {
                let t = Int64(sample["t_s"] as? Int ?? -1)
                let result = sample["result"].map { "\($0)" } ?? "?"
                samples.append((t, result))
            }
        }
        var patches: [Patch] = []
        if let intended = fixture["intended"] as? [String: Any], let colour = intended["colour"] as? [String: Any] {
            for patch in colour["patches"] as? [[String: Any]] ?? [] {
                patches.append(Patch(name: patch["name"] as? String ?? "?", x: patch["x"] as? Int ?? 0,
                                     y: patch["y"] as? Int ?? 0, w: patch["w"] as? Int ?? 0, h: patch["h"] as? Int ?? 0,
                                     rgb: patch["rgb"] as? [Int] ?? [], tolerance: patch["tolerance"] as? Int ?? 0))
            }
        }
        result[id] = FixtureFacts(id: id, url: URL(fileURLWithPath: path), sha256: sha,
                                  expectedOpen: fixture["expected_open"] as? String ?? "?",
                                  selectedIndex: mkv["selected_video_index"] as? Int, tracks: tracks,
                                  hasAudio: mkv["audio"] is [String: Any], everySecond: samples, patches: patches)
    }
    return result
}

// MARK: - Suite

final class Suite {
    let run: URL
    let evidence: URL
    let images: URL
    let backend = MKVBackend()
    var expectRows: [String] = []
    var rejectRows: [String] = []
    var patchRows: [String] = []
    var peaks: [String] = []
    var fixtures: [String: FixtureFacts] = [:]

    init(run: URL, evidence: URL) {
        self.run = run
        self.evidence = evidence
        images = evidence.appendingPathComponent("images", isDirectory: true)
    }

    func run() async throws {
        try FileManager.default.createDirectory(at: images, withIntermediateDirectories: true)
        fixtures = try loadManifest(run)
        expect(fixtures.count == 11, "manifest lists 11 fixtures (got \(fixtures.count))")
        let baseline = MKVLiveObjects.current
        expect(baseline == .none, "no live FFmpeg objects at start: \(baseline)")

        var hashesBefore: [String: String] = [:]
        for (id, fixture) in fixtures {
            hashesBefore[id] = try sha256(fixture.url)
            expect(hashesBefore[id] == fixture.sha256, "\(id): source matches the manifest SHA-256 before the run")
        }

        await testCanOpen()
        for id in ["A", "B", "F28", "CUT20", "ORIENTED", "SILENT", "EQPTS"] {
            guard let fixture = fixtures[id] else { expect(false, "fixture \(id) missing"); continue }
            try await testReadable(fixture)
        }
        try await testEqualPTS()
        try await testTypedOpenErrors()
        try await testTruncatedMidStream()
        try await testCancellation()
        try await testShimCancellationMidDecode()
        try await testCacheBound()
        await testPlaybackNotWired()

        let live = MKVLiveObjects.current
        expect(live == .none, "every reader, frame, packet, scaler and picture buffer released at the end: \(live)")
        print("LIVE end \(live)")

        for (id, fixture) in fixtures {
            let after = try sha256(fixture.url)
            expect(after == hashesBefore[id], "\(id): source SHA-256 unchanged after the run")
        }
        print("SHA256 unchanged for \(fixtures.count) fixture files")

        try runVerifier()
        let peakLog = peaks.joined(separator: "\n") + "\n"
        try peakLog.write(to: evidence.appendingPathComponent("peak-cache.tsv"), atomically: true, encoding: .utf8)
    }

    // MARK: canOpen

    func testCanOpen() async {
        guard let a = fixtures["A"], let b = fixtures["B"] else { return }
        expect(backend.canOpen(a.url), "canOpen: .mkv")
        let mov = a.url.deletingPathExtension().appendingPathExtension("mov")
        let mp4 = b.url.deletingPathExtension().appendingPathExtension("mp4")
        expect(!backend.canOpen(mov), "canOpen: .mov is not MKV")
        expect(!backend.canOpen(mp4), "canOpen: .mp4 is not MKV")
        expect(!backend.canOpen(URL(string: "https://example.com/clip.mkv")!), "canOpen: remote URL refused")
        await expectThrows("open .mov through MKV", { try await self.backend.openClip(mov, generation: UUID()) }) {
            if case .unreadable = $0 as? MediaOpenError { return true } else { return false }
        }
        await expectThrows("open a missing file", {
            try await self.backend.openClip(self.run.appendingPathComponent("missing – ü.mkv"), generation: UUID())
        }) { if case .unreadable = $0 as? MediaOpenError { return true } else { return false } }
        await expectThrows("open a remote URL", {
            try await self.backend.openClip(URL(string: "https://example.com/clip.mkv")!, generation: UUID())
        }) { if case .unreadable = $0 as? MediaOpenError { return true } else { return false } }
    }

    // MARK: Readable fixtures

    func save(_ image: CGImage, _ name: String) throws -> String {
        let url = images.appendingPathComponent(name + ".png")
        try writePNG(image, to: url)
        return url.path
    }

    func expectMarker(_ path: String, track: Int, ordinal: Int, width: Int, height: Int, label: String) {
        expectRows.append("\(path)\t\(track)\t\(ordinal)\t\(width)\t\(height)\t\(label)")
    }

    func rejectMarker(_ path: String, track: Int, ordinal: Int, label: String) {
        rejectRows.append("\(path)\t\(track)\t\(ordinal)\t0\t0\t\(label)")
    }

    func testReadable(_ fixture: FixtureFacts) async throws {
        let id = fixture.id
        guard let track = fixture.selected else { expect(false, "\(id): manifest has a selected track"); return }
        let generation = UUID()
        let clip = try await backend.openClip(fixture.url, generation: generation)
        let meta = clip.metadata
        expect(meta.codecName == "h264", "\(id): codec h264 (got \(meta.codecName))")
        expect(meta.streamIndex == track.index, "\(id): selected stream \(track.index) (got \(meta.streamIndex))")
        expect(meta.timeBase == MediaTimeBase(numerator: 1, denominator: 1000), "\(id): time base 1/1000 (got \(meta.timeBase))")
        expect(meta.displayWidth == track.displayWidth && meta.displayHeight == track.displayHeight,
               "\(id): display size \(track.displayWidth)x\(track.displayHeight) (got \(meta.displayWidth)x\(meta.displayHeight))")
        expect(meta.hasAudio == fixture.hasAudio, "\(id): hasAudio \(fixture.hasAudio)")
        expect(clip.generation == generation, "\(id): clip carries its generation")

        let reader = try await clip.makeMKVFrameSource()
        let progress = Recorder<Double>()
        let index = try await reader.index(progress: { progress.append($0) })
        let reported = progress.all
        expect(reported.last == 1 && zip(reported, reported.dropFirst()).allSatisfy({ $0 <= $1 }),
               "\(id): index progress rises to 1 (got \(reported))")
        expect(index.frames.map(\.pts) == track.pts, "\(id): indexed PTS equal the manifest")
        expect(index.frames.enumerated().allSatisfy { $0.offset == $0.element.ordinal }, "\(id): ordinals 0..<count")
        expect(index.displayEnd == track.displayEnd, "\(id): display end \(track.displayEnd) (got \(index.displayEnd))")
        expect(index.generation == generation && index.streamIndex == track.index, "\(id): index keyed to clip and track")
        let report = reader.indexReport
        expect(report?.truncated == false && report?.truncationReason == nil,
               "\(id): not truncated (\(report?.truncationReason ?? "-"))")
        expect(report?.keyframeCount == track.keyframeOrdinals.count,
               "\(id): \(track.keyframeOrdinals.count) keyframes (got \(String(describing: report?.keyframeCount)))")
        let count = index.count

        // Nonsequential full-resolution reads: last, first, middle, keyframes and their neighbours.
        var order = [count - 1, 0, count / 2, count / 2 - 1, 1, count - 2]
        for key in track.keyframeOrdinals { order += [key, key - 1] }
        if id == "A" { order += [13, 12, 28, 29] }
        var seen = Set<Int>()
        order = order.filter { (0..<count).contains($0) && seen.insert($0).inserted }
        for ordinal in order {
            let frame = index.frames[ordinal]
            let image = try await reader.image(for: frame, maxSize: nil)
            expect(image.width == track.displayWidth && image.height == track.displayHeight,
                   "\(id) #\(ordinal): full size \(image.width)x\(image.height)")
            let path = try save(image, "\(id)-random-\(ordinal)")
            expectMarker(path, track: track.markerTrack, ordinal: ordinal, width: track.displayWidth,
                         height: track.displayHeight, label: "\(id) random #\(ordinal)")
            let neighbour = ordinal + 1 < count ? ordinal + 1 : ordinal - 1
            if track.pts[neighbour] != track.pts[ordinal] {
                rejectMarker(path, track: track.markerTrack, ordinal: neighbour, label: "\(id) random #\(ordinal) is not #\(neighbour)")
            }
            // A key carrying the next ordinal with this picture's PTS names no picture.
            if ordinal + 1 < count, track.pts[ordinal + 1] != track.pts[ordinal],
               let mixed = MediaFrame(generation: generation, streamIndex: track.index, ordinal: ordinal + 1,
                                      pts: frame.pts, timeBase: frame.timeBase) {
                await expectThrows("\(id): ordinal \(ordinal + 1) with #\(ordinal)'s PTS", {
                    try await reader.image(for: mixed, maxSize: nil)
                }, isRead(.keyMismatch(mixed)))
            }
        }

        // Pending key (PTS only) resolves to the unique picture.
        let middle = index.frames[count / 2]
        if let pending = MediaFrame(generation: generation, streamIndex: track.index, ordinal: nil, pts: middle.pts,
                                    timeBase: middle.timeBase), id != "EQPTS" {
            let image = try await reader.image(for: pending, maxSize: nil)
            let path = try save(image, "\(id)-pending-\(count / 2)")
            expectMarker(path, track: track.markerTrack, ordinal: count / 2, width: track.displayWidth,
                         height: track.displayHeight, label: "\(id) pending key #\(count / 2)")
        }

        // Bounded-size thumbnail.
        let thumb = try await reader.image(for: index.frames[count - 1], maxSize: CGSize(width: 160, height: 160))
        let scale = min(160 / Double(track.displayWidth), 160 / Double(track.displayHeight), 1)
        let thumbWidth = Int((Double(track.displayWidth) * scale).rounded())
        let thumbHeight = Int((Double(track.displayHeight) * scale).rounded())
        expect(thumb.width == thumbWidth && thumb.height == thumbHeight,
               "\(id): thumbnail fits 160x160 as \(thumbWidth)x\(thumbHeight) (got \(thumb.width)x\(thumb.height))")
        let thumbPath = try save(thumb, "\(id)-thumb-\(count - 1)")
        expectMarker(thumbPath, track: track.markerTrack, ordinal: count - 1, width: thumbWidth, height: thumbHeight,
                     label: "\(id) thumbnail #\(count - 1)")

        // Error keys.
        let first = index.frames[0]
        if let stale = MediaFrame(generation: UUID(), streamIndex: track.index, ordinal: 0, pts: first.pts, timeBase: first.timeBase) {
            await expectThrows("\(id): stale generation", { try await reader.image(for: stale, maxSize: nil) },
                               isRead(.staleGeneration))
        }
        if let other = MediaFrame(generation: generation, streamIndex: track.index + 1, ordinal: 0, pts: first.pts,
                                  timeBase: first.timeBase) {
            await expectThrows("\(id): another stream index", { try await reader.image(for: other, maxSize: nil) },
                               isRead(.wrongTrack))
        }
        if let beyond = MediaFrame(generation: generation, streamIndex: track.index, ordinal: count, pts: first.pts,
                                   timeBase: first.timeBase) {
            await expectThrows("\(id): ordinal \(count)", { try await reader.image(for: beyond, maxSize: nil) },
                               isRead(.ordinalOutOfRange(count)))
        }
        if let otherBase = MediaTimeBase(numerator: 1, denominator: 90000),
           let wrongBase = MediaFrame(generation: generation, streamIndex: track.index, ordinal: 0, pts: first.pts,
                                      timeBase: otherBase) {
            await expectThrows("\(id): another time base", { try await reader.image(for: wrongBase, maxSize: nil) },
                               isRead(.keyMismatch(wrongBase)))
        }

        // Clip clock: every whole second from zero, as the manifest predicts (gap and endpoint typed).
        for (seconds, result) in fixture.everySecond {
            let instant = MediaRational(seconds)
            switch result {
            case "gap":
                await expectThrows("\(id): \(seconds) s is in the leading gap", { try await reader.frame(at: instant) },
                                   isRead(.leadingGap))
            case "endpoint_excluded":
                await expectThrows("\(id): \(seconds) s is the endpoint", { try await reader.frame(at: instant) },
                                   isRead(.atOrAfterEnd))
            default:
                let frame = try await reader.frame(at: instant)
                expect(frame.ordinal.map(String.init) == result, "\(id): \(seconds) s holds #\(result) (got \(frame))")
            }
        }
        expect(!fixture.everySecond.isEmpty, "\(id): manifest has clip-clock samples")

        // Independent readers: a second reader adopts the index and runs alongside the first.
        let second = try await clip.makeMKVFrameSource()
        let adopted = try await second.index(progress: { _ in })
        expect(adopted.frames == index.frames, "\(id): second reader shares the same index")
        let lastFrame = index.frames[count - 1]
        async let fromFirst = reader.image(for: index.frames[0], maxSize: nil)
        async let fromSecond = second.image(for: lastFrame, maxSize: nil)
        let (imageA, imageB) = try await (fromFirst, fromSecond)
        expectMarker(try save(imageA, "\(id)-parallel-0"), track: track.markerTrack, ordinal: 0, width: track.displayWidth,
                     height: track.displayHeight, label: "\(id) parallel reader 1 #0")
        expectMarker(try save(imageB, "\(id)-parallel-\(count - 1)"), track: track.markerTrack, ordinal: count - 1,
                     width: track.displayWidth, height: track.displayHeight, label: "\(id) parallel reader 2 #\(count - 1)")

        // In-order sequence (export / scene scan): every picture, one forward pass.
        var sequenced: [Int] = []
        for try await decoded in second.images(for: index.frames, maxSize: nil) {
            guard let ordinal = decoded.frame.ordinal else { continue }
            sequenced.append(ordinal)
            let path = try save(decoded.image, "\(id)-sequence-\(ordinal)")
            expectMarker(path, track: track.markerTrack, ordinal: ordinal, width: track.displayWidth,
                         height: track.displayHeight, label: "\(id) sequence #\(ordinal)")
        }
        expect(sequenced == Array(0..<count), "\(id): sequence yields every ordinal in order")
        var outOfOrder = second.images(for: [index.frames[1], index.frames[0]], maxSize: nil).makeAsyncIterator()
        await expectThrows("\(id): sequence out of order", { try await outOfOrder.next() }, isRead(.outOfOrder))

        if id == "ORIENTED" {
            let image = try await reader.image(for: index.frames[0], maxSize: nil)
            let path = try save(image, "ORIENTED-patches-0")
            for patch in fixture.patches {
                patchRows.append([path, "ORIENTED #0", patch.name, "\(patch.x)", "\(patch.y)", "\(patch.w)", "\(patch.h)",
                                  "\(patch.rgb[0])", "\(patch.rgb[1])", "\(patch.rgb[2])", "\(patch.tolerance)"]
                    .joined(separator: "\t"))
            }
            expect(fixture.patches.count == 8, "ORIENTED: 8 colour patches in the manifest")
            expect(clip.stream.rotationCounterclockwise == 90 && !clip.stream.mirrored,
                   "ORIENTED: rotation 90° counterclockwise, not mirrored (got \(clip.stream.rotationCounterclockwise))")
            expect(clip.stream.track.codedWidth == 240 && clip.stream.track.codedHeight == 320, "ORIENTED: coded 240x320")
        }
        if id == "A" {
            for (milliseconds, expected) in [(2399, "12"), (2400, "13"), (2939, "29")] {
                let frame = try await reader.frame(at: MediaRational(numerator: Int64(milliseconds), denominator: 1000)!)
                expect(frame.ordinal.map(String.init) == expected, "A: \(milliseconds) ms holds #\(expected) (got \(frame))")
            }
            await expectThrows("A: 2940 ms is the endpoint", {
                try await reader.frame(at: MediaRational(numerator: 2940, denominator: 1000)!)
            }, isRead(.atOrAfterEnd))
        }
        if id == "B" {
            for (pts, error) in [(Int64(100), MediaReadError.leadingGap), (4000, .atOrAfterEnd)] {
                if let key = MediaFrame(generation: generation, streamIndex: track.index, ordinal: nil, pts: pts,
                                        timeBase: first.timeBase) {
                    await expectThrows("B: pending key at \(pts)", { try await reader.image(for: key, maxSize: nil) }, isRead(error))
                }
            }
            if let between = MediaFrame(generation: generation, streamIndex: track.index, ordinal: nil, pts: 999,
                                        timeBase: first.timeBase) {
                await expectThrows("B: pending key between pictures", { try await reader.image(for: between, maxSize: nil) },
                                   isRead(.keyMismatch(between)))
            }
            await expectThrows("B: negative clip time", { try await reader.frame(at: MediaRational(-1)) }, isRead(.leadingGap))
            // The alternate track (marker 2) must never be what we read.
            if let alternate = fixture.tracks.first(where: { $0.index != track.index }) {
                let image = try await reader.image(for: index.frames[2], maxSize: nil)
                rejectMarker(try save(image, "B-not-alternate"), track: alternate.markerTrack, ordinal: 3,
                             label: "B reads the default track, not the alternate")
            }
            expect(clip.stream.attachedPictureCount == 1 && clip.stream.videoTrackCount == 2,
                   "B: one cover art ignored, two moving-picture tracks")
        }

        let statsFirst = await reader.cacheStatistics()
        let statsSecond = await second.cacheStatistics()
        for (label, stats) in [("random", statsFirst), ("sequence", statsSecond)] {
            expect(stats.peakBytes > 0 && stats.peakBytes <= stats.limitBytes,
                   "\(id) \(label): peak cache \(stats.peakBytes) within \(stats.limitBytes)")
            peaks.append("\(id)\t\(label)\t\(stats.peakBytes)\t\(stats.limitBytes)")
            print("PEAK \(id) \(label) peak=\(stats.peakBytes) limit=\(stats.limitBytes)")
        }

        // After close: every key and reader of this generation is refused.
        await clip.closeAndWait()
        expect(reader.isClosed && second.isClosed, "\(id): clip close closes its readers")
        await expectThrows("\(id): read after close", { try await reader.image(for: index.frames[0], maxSize: nil) },
                           isRead(.closed))
        await expectThrows("\(id): index after close", { try await second.index(progress: { _ in }) }, isRead(.closed))
        await expectThrows("\(id): new reader after close", { try await clip.makeMKVFrameSource() }, isRead(.closed))
        print("OK \(id): \(count) pictures, end \(index.displayEnd), \(order.count) random reads, sequence of \(sequenced.count)")
    }

    // MARK: Equal PTS

    func testEqualPTS() async throws {
        guard let fixture = fixtures["EQPTS"], let track = fixture.selected else { expect(false, "EQPTS missing"); return }
        let clip = try await backend.openClip(fixture.url, generation: UUID())
        let reader = try await clip.makeMKVFrameSource()
        let index = try await reader.index(progress: { _ in })
        let four = index.frames[4], five = index.frames[5]
        expect(four.pts == 160 && five.pts == 160, "EQPTS: ordinals 4 and 5 share PTS 160")
        expect(four != five && four.ordinal == 4 && five.ordinal == 5, "EQPTS: the two keys stay distinct")
        expect(reader.indexReport?.equalPTSGroups == 1, "EQPTS: one equal-PTS group reported")
        expect(index.displayEnd(ofOrdinal: 4) == 160 && index.displayEnd(ofOrdinal: 5) == 200,
               "EQPTS: #4 is never held; #5 holds until 200")
        for frame in [five, four] {
            guard let ordinal = frame.ordinal else { continue }
            let image = try await reader.image(for: frame, maxSize: nil)
            let path = try save(image, "EQPTS-tie-\(ordinal)")
            expectMarker(path, track: track.markerTrack, ordinal: ordinal, width: 320, height: 240, label: "EQPTS tie #\(ordinal)")
            rejectMarker(path, track: track.markerTrack, ordinal: ordinal == 4 ? 5 : 4,
                         label: "EQPTS tie #\(ordinal) is not its twin")
        }
        if let pending = MediaFrame(generation: clip.generation, streamIndex: track.index, ordinal: nil, pts: 160,
                                    timeBase: four.timeBase) {
            await expectThrows("EQPTS: PTS 160 alone is ambiguous", { try await reader.image(for: pending, maxSize: nil) },
                               isRead(.ambiguousKey(pending)))
        }
        let held = try await reader.frame(at: MediaRational(numerator: 160, denominator: 1000)!)
        expect(held.ordinal == 5, "EQPTS: 160 ms holds the last of the group (#5)")
        let manual = OrdinalSelection.manual([five, four, five], in: index)
        expect(manual.frames.compactMap(\.ordinal) == [4, 5], "EQPTS: manual keeps 4 and 5 apart and dedupes")
        var tie: [Int] = []
        for try await decoded in reader.images(for: [four, five], maxSize: nil) {
            if let ordinal = decoded.frame.ordinal {
                tie.append(ordinal)
                expectMarker(try save(decoded.image, "EQPTS-tie-sequence-\(ordinal)"), track: track.markerTrack,
                             ordinal: ordinal, width: 320, height: 240, label: "EQPTS tie sequence #\(ordinal)")
            }
        }
        expect(tie == [4, 5], "EQPTS: in-order pass yields 4 then 5")
        await clip.closeAndWait()
    }

    // MARK: Typed open errors

    func testTypedOpenErrors() async throws {
        if let hevc = fixtures["HEVC"] {
            expect(backend.canOpen(hevc.url), "HEVC: canOpen by extension")
            await expectThrows("HEVC", { try await self.backend.openClip(hevc.url, generation: UUID()) },
                               isOpen(.unsupportedCodec("HEVC")))
        }
        if let audio = fixtures["AUDIO_ONLY"] {
            await expectThrows("audio only", { try await self.backend.openClip(audio.url, generation: UUID()) },
                               isOpen(.audioOnly))
        }
        if let corrupt = fixtures["CORRUPT_HEADER"] {
            await expectThrows("corrupt header", { try await self.backend.openClip(corrupt.url, generation: UUID()) }) {
                if case .unreadable = $0 as? MediaOpenError { return true } else { return false }
            }
        }
        expect(MKVStreamInfo.displayCodecName(codec: "h264", bitDepth: 10) == "H.264 10-bit", "10-bit H.264 is named")
        expect(MediaOpenError.unsupportedCodec("HEVC").errorDescription == "Video encoded as HEVC isn't supported yet.",
               "HEVC message")
        expect(MKVLiveObjects.current == .none, "failed opens leave no live objects: \(MKVLiveObjects.current)")
    }

    // MARK: Truncated mid-stream (CORRUPT_MID)

    /// Decision: a file cut part-way opens with the readable pictures before the cut (an OBS
    /// recording that stopped abruptly is the common case). Each one reads exactly; the report says
    /// the file is truncated; nothing after the cut is offered.
    func testTruncatedMidStream() async throws {
        guard let fixture = fixtures["CORRUPT_MID"], let silent = fixtures["SILENT"]?.selected else {
            expect(false, "CORRUPT_MID or SILENT missing")
            return
        }
        let clip = try await backend.openClip(fixture.url, generation: UUID())
        let reader = try await clip.makeMKVFrameSource()
        let index = try await reader.index(progress: { _ in })
        let report = reader.indexReport
        expect(report?.truncated == true, "CORRUPT_MID: reported as truncated")
        expect(clip.indexReport == report, "CORRUPT_MID: the clip exposes the same report")
        expect(index.count > 0 && index.count <= 21, "CORRUPT_MID: 1…21 readable pictures (got \(index.count))")
        print("CORRUPT_MID: \(index.count) readable pictures of 50, end \(index.displayEnd) (\(report?.displayEndSource ?? "?")); "
              + "truncated: \(report?.truncationReason ?? "no")")
        var read = 0
        for try await decoded in reader.images(for: index.frames, maxSize: nil) {
            guard let ordinal = decoded.frame.ordinal else { continue }
            guard let marker = silent.pts.firstIndex(of: decoded.frame.pts) else {
                expect(false, "CORRUPT_MID #\(ordinal): PTS \(decoded.frame.pts) is not a SILENT picture")
                continue
            }
            expectMarker(try save(decoded.image, "CORRUPT_MID-\(ordinal)"), track: silent.markerTrack, ordinal: marker,
                         width: 320, height: 240, label: "CORRUPT_MID #\(ordinal) is SILENT #\(marker)")
            read += 1
        }
        expect(read == index.count, "CORRUPT_MID: every readable picture decodes (\(read)/\(index.count))")
        await clip.closeAndWait()
    }

    // MARK: Cancellation

    func testCancellation() async throws {
        guard let fixture = fixtures["SILENT"] else { return }
        let clip = try await backend.openClip(fixture.url, generation: UUID())
        let reader = try await clip.makeMKVFrameSource()

        // Index: cancelled from its own first progress report.
        let box = TaskBox()
        let gate = Gate()
        let task = Task {
            await gate.wait()
            return try await reader.index(progress: { _ in box.cancel() })
        }
        box.set(task)
        gate.open()
        await expectThrows("index cancelled from progress", { try await task.value }) { $0 is CancellationError }
        let afterIndex = MKVLiveObjects.current
        expect(afterIndex.frames == 0 && afterIndex.packets == 0, "index cancel releases frames and packets: \(afterIndex)")
        expect(reader.indexReport == nil, "a cancelled scan publishes no index")
        let index = try await reader.index(progress: { _ in })
        expect(index.count == 50, "the reader still indexes after a cancelled scan")

        // Sequence: the consumer cancels its own task after the first picture.
        let consumer = Task { () -> [Int] in
            var ordinals: [Int] = []
            do {
                for try await decoded in reader.images(for: index.frames, maxSize: nil) {
                    ordinals.append(decoded.frame.ordinal ?? -1)
                    withUnsafeCurrentTask { $0?.cancel() }
                }
            } catch is CancellationError {
                ordinals.append(-2)
            } catch {
                ordinals.append(-3)
            }
            return ordinals
        }
        let consumed = await consumer.value
        expect(consumed.first == 0 && consumed.count <= 2 && !consumed.contains(-3),
               "sequence stops after cancellation (got \(consumed))")
        let afterSequence = MKVLiveObjects.current
        expect(afterSequence.frames == 0 && afterSequence.packets == 0 && afterSequence.scalers == 0,
               "sequence cancel releases frames, packets and scalers: \(afterSequence)")

        // Close while a read is queued: refused with .closed, and the reader is released.
        let pending = Task { try await reader.image(for: index.frames[49], maxSize: nil) }
        reader.close()
        do {
            _ = try await pending.value
            expect(true, "read finished before close")
        } catch {
            expect((error as? MediaReadError) == .closed, "read during close is refused as closed (got \(error))")
        }
        await reader.closeAndWait()
        await clip.closeAndWait()
        let afterClose = MKVLiveObjects.current
        expect(afterClose.readers == 0 && afterClose.frames == 0 && afterClose.packets == 0,
               "closing releases the reader: \(afterClose)")
    }

    /// Cancels a full-resolution read inside the C decode loop and shows every frame and packet
    /// allocated for it is released, and that the reader still reads afterwards.
    func testShimCancellationMidDecode() async throws {
        guard let fixture = fixtures["SILENT"] else { return }
        final class Probe {
            var polls = 0
            var cancelAt = 0
            var liveAtCancel = mkvr_live()
        }
        let poll: MKVRPollFn = { context, _ in
            guard let context else { return 0 }
            let probe = Unmanaged<Probe>.fromOpaque(context).takeUnretainedValue()
            probe.polls += 1
            if probe.cancelAt > 0 && probe.polls >= probe.cancelAt {
                probe.liveAtCancel = mkvr_live()
                return 1
            }
            return 0
        }
        var info = MKVRInfo()
        var reader: OpaquePointer?
        let status = mkvr_open(fixture.url.path, -1, 0, 64 << 20, &info, &reader)
        guard status == MKVR_OK, let reader else { expect(false, "shim open SILENT: \(status)"); return }
        defer { mkvr_close(reader) }
        expect(mkvr_build_index(reader, nil, nil) == MKVR_OK, "shim index SILENT")
        let probe = Probe()
        probe.cancelAt = 20
        var picture = MKVRPicture()
        let cancelled = withExtendedLifetime(probe) {
            mkvr_read(reader, 49, 0, 0, 0, poll, Unmanaged.passUnretained(probe).toOpaque(), &picture)
        }
        expect(cancelled == MKVR_ERR_CANCELLED, "shim: read cancelled at poll 20 (got \(cancelled), polls \(probe.polls))")
        expect(probe.liveAtCancel.frames >= 2 && probe.liveAtCancel.packets >= 1,
               "shim: frames and packets were live inside the loop (\(probe.liveAtCancel.frames) frames, \(probe.liveAtCancel.packets) packets)")
        let after = mkvr_live()
        expect(after.frames == 0 && after.packets == 0 && after.sws_ctx == 0 && picture.rgba == nil,
               "shim: cancel released every frame and packet (frames \(after.frames), packets \(after.packets))")
        print("CANCEL mid-decode: live at cancel frames=\(probe.liveAtCancel.frames) packets=\(probe.liveAtCancel.packets); after frames=\(after.frames) packets=\(after.packets)")
        probe.cancelAt = 0
        let again = withExtendedLifetime(probe) {
            mkvr_read(reader, 49, 0, 0, 0, poll, Unmanaged.passUnretained(probe).toOpaque(), &picture)
        }
        expect(again == MKVR_OK && picture.ordinal == 49 && picture.width == 320, "shim: the reader reads after a cancel")
        mkvr_picture_free(&picture)
    }

    // MARK: Cache bound

    func testCacheBound() async throws {
        guard let fixture = fixtures["A"] else { return }
        let clip = try await backend.openClip(fixture.url, generation: UUID())
        expect(clip.cacheLimitBytes == 64 << 20, "default cache bound for 320x240 is 64 MiB (got \(clip.cacheLimitBytes))")
        let tight = try await clip.makeMKVFrameSource(cacheLimitBytes: 100_000)
        let index = try await tight.index(progress: { _ in })
        await expectThrows("A: a read over the cache bound", { try await tight.image(for: index.frames[5], maxSize: nil) }) {
            if case .decodeFailed(let reason) = $0 as? MediaReadError { return reason.contains("cache limit") }
            return false
        }
        let stats = await tight.cacheStatistics()
        expect(stats.peakBytes <= 100_000, "tight bound never exceeded (peak \(stats.peakBytes))")
        await clip.closeAndWait()
    }

    // MARK: Playback stub

    func testPlaybackNotWired() async {
        guard let fixture = fixtures["A"], let clip = try? await backend.openClip(fixture.url, generation: UUID()) else {
            expect(false, "A opens for the player wiring check")
            return
        }
        // Wired to task 2.2's player: same generation and track, closed with the clip, refused after.
        let (made, closed, afterClose) = await Self.checkPlayerWiring(clip)
        expect(made, "makePlaybackController returns a player for the clip's generation")
        expect(closed, "closing the clip closes its player")
        expect(afterClose == .closed, "makePlaybackController is refused after close (got \(String(describing: afterClose)))")
    }

    @MainActor static func checkPlayerWiring(_ clip: MKVClip) async -> (Bool, Bool, MediaReadError?) {
        let player = try? clip.makePlaybackController()
        let made = player?.generation == clip.generation
        clip.close()
        var closed = false
        for _ in 0..<50 where !closed {
            try? await Task.sleep(for: .milliseconds(20))
            closed = player?.status == .closed
        }
        do { _ = try clip.makePlaybackController(); return (made, closed, nil) }
        catch { return (made, closed, error as? MediaReadError) }
    }

    // MARK: Verifier

    func runVerifier() throws {
        let verifier = run.appendingPathComponent("bin/marker-verifier")
        func check(_ mode: String, _ rows: [String], _ name: String) throws {
            let tsv = evidence.appendingPathComponent(name)
            try (rows.joined(separator: "\n") + "\n").write(to: tsv, atomically: true, encoding: .utf8)
            let process = Process()
            process.executableURL = verifier
            process.arguments = [mode, tsv.path]
            let log = evidence.appendingPathComponent(name + ".log")
            FileManager.default.createFile(atPath: log.path, contents: nil)
            let handle = try FileHandle(forWritingTo: log)
            process.standardOutput = handle
            process.standardError = handle
            try process.run()
            process.waitUntilExit()
            try handle.close()
            expect(process.terminationStatus == 0, "marker-verifier \(mode): \(rows.count) rows (exit \(process.terminationStatus), see \(log.path))")
            print("VERIFIER \(mode) rows=\(rows.count) exit=\(process.terminationStatus)")
        }
        try check("expect", expectRows, "expect.tsv")
        try check("reject", rejectRows, "reject.tsv")
        try check("patches-expect", patchRows, "patches.tsv")
        expect(expectRows.count >= 240 && rejectRows.count >= 45 && patchRows.count == 8,
               "verifier coverage: \(expectRows.count) expected, \(rejectRows.count) rejected, \(patchRows.count) patches")
    }
}
