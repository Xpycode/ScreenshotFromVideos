//
//  MKVLatencyProbe.swift — task 3.2 (direct-MKV plan): where the MKV first-picture, seek and
//  playback-pacing time goes. Investigation only.
//
//  The app's own player sources (Core/MKV/MKVPlayback*.swift, the C render shim, the reader and
//  backend) are compiled in unchanged, except MKVPlaybackOptions.swift, which the runner copies with
//  ONE added line so a measurement can append libmpv options (`MKVLatencyHook.extraOptions`). With no
//  extra options the list is the app's list exactly. Extra options come last, so they win.
//
//  Timestamps (all DispatchTime uptime nanoseconds, the same mach clock libmpv's mp_time uses):
//  - harness calls (open, seek, play),
//  - every line the controller logs (its log sink, timestamped on arrival; the controller calls it
//    synchronously, the renderer from the render queue),
//  - every presentation: render-call return (`renderedAt`) and main-actor publish (`publishedAt`),
//  - the controller's event stream (.seeking / .status), timestamped when the consumer sees it,
//  - optionally libmpv's own debug log (`log-file`, millisecond stamps on libmpv's clock); the
//    analysis aligns it on the `loadfile`/`seek` commands, whose harness-side times are known.
//
//  Usage: MKVLatencyProbe FIXTURES_RUN OUT_DIR MODE LABEL
//    MODE latency | pacing
//  Env: SFV_LAT_OPTS="name=value;name=value"  extra libmpv options (after the app's)
//       SFV_LAT_MPVLOG=1                      write libmpv's debug log per session
//

import AppKit
import CoreMedia
import Foundation
import IOSurface
import MediaStackC
import Synchronization

// MARK: - Option hook (read by the runner's copy of MKVPlaybackOptions.swift)

enum MKVLatencyHook {
    nonisolated(unsafe) static var current: [MKVPlaybackOptions.Option] = []
    static func extraOptions() -> [MKVPlaybackOptions.Option] { current }
}

func now() -> UInt64 { DispatchTime.now().uptimeNanoseconds }

final class Sink: @unchecked Sendable {
    private let lines = Mutex<[(UInt64, String)]>([])
    func append(_ line: String) { let t = now(); lines.withLock { $0.append((t, line)) } }
    func drain() -> [(UInt64, String)] { lines.withLock { let all = $0; $0.removeAll(); return all } }
}

// MARK: - Fixtures

struct Track {
    let index: Int
    let timeBase: MediaTimeBase
    let pts: [Int64]
    let displayEnd: Int64
    let width: Int
    let height: Int
    let codec: String
    let position: Int
    let codedWidth: Int
    let codedHeight: Int
}

struct Fixture {
    let id: String
    let path: String
    let track: Track
    let hasAudio: Bool
    let duration: Double?

    func metadata() -> MediaMetadata {
        MediaMetadata(codecName: track.codec, streamIndex: track.index, timeBase: track.timeBase,
                      displayWidth: track.width, displayHeight: track.height,
                      duration: duration.map { CMTime(value: Int64(($0 * 1000).rounded()), timescale: 1000) },
                      nominalFrameRate: nil, hasAudio: hasAudio,
                      videoPosition: track.position, codedWidth: track.codedWidth, codedHeight: track.codedHeight)
    }

    func index(_ generation: UUID) -> MediaFrameIndex {
        MediaFrameIndex(generation: generation, streamIndex: track.index, timeBase: track.timeBase,
                        presentationTimestamps: track.pts, displayEnd: track.displayEnd)!
    }
}

func loadFixtures(_ run: URL) throws -> [String: Fixture] {
    let data = try Data(contentsOf: run.appendingPathComponent("manifest.json"))
    let root = try JSONSerialization.jsonObject(with: data) as! [String: Any]
    var result: [String: Fixture] = [:]
    for entry in root["fixtures"] as! [[String: Any]] {
        guard let id = entry["id"] as? String, let containers = entry["containers"] as? [String: Any],
              let mkv = containers["mkv"] as? [String: Any], let path = mkv["absolute_path"] as? String,
              let selected = mkv["selected_video_index"] as? Int else { continue }
        for (position, raw) in ((mkv["video_tracks"] as? [[String: Any]]) ?? []).enumerated() where raw["index"] as? Int == selected {
            let coded = raw["coded_size"] as! [Int]
            let parts = (raw["time_base"] as! String).split(separator: "/").compactMap { Int32($0) }
            let size = raw["display_size"] as! [Int]
            let track = Track(index: selected, timeBase: MediaTimeBase(numerator: parts[0], denominator: parts[1])!,
                              pts: (raw["pts"] as! [Int]).map(Int64.init), displayEnd: Int64(raw["display_end_pts"] as! Int),
                              width: size[0], height: size[1], codec: raw["codec"] as! String,
                              position: position, codedWidth: coded[0], codedHeight: coded[1])
            let duration = (mkv["format_duration_s"] as? String).flatMap(Double.init) ?? (mkv["format_duration_s"] as? Double)
            result[id] = Fixture(id: id, path: path, track: track, hasAudio: mkv["audio"] is [String: Any], duration: duration)
        }
    }
    return result
}

// MARK: - Event log

/// One row per event: label (process run), variant, session, op, event, time since the op began (ms), detail.
@MainActor
final class Recorder {
    let label: String
    let variant: String
    let out: URL
    var rows: [String] = []

    init(label: String, variant: String, out: URL) {
        self.label = label
        self.variant = variant
        self.out = out
    }

    func add(_ session: String, _ op: String, _ event: String, _ t: UInt64, _ t0: UInt64, _ detail: String = "") {
        let ms = (Double(Int64(bitPattern: t &- t0))) / 1_000_000
        rows.append([label, variant, session, op, event, String(format: "%.3f", ms), String(t), detail.replacingOccurrences(of: "\t", with: " ")]
            .joined(separator: "\t"))
    }

    func write() throws {
        let file = out.appendingPathComponent("events-\(label).tsv")
        let header = "label\tvariant\tsession\top\tevent\tms\tabs_ns\tdetail"
        try ([header] + rows).joined(separator: "\n").appending("\n").write(to: file, atomically: true, encoding: .utf8)
    }
}

// MARK: - Session

@MainActor
final class Session {
    let name: String
    let fixture: Fixture
    let recorder: Recorder
    let generation: UUID
    let sink = Sink()
    var controller: MKVPlaybackController!
    var op = "open"
    var opStart: UInt64 = 0
    var presentations: [(info: MKVPresentationInfo, at: UInt64)] = []
    var eventsTask: Task<Void, Never>?
    let index: MediaFrameIndex

    init(name: String, fixture: Fixture, recorder: Recorder) {
        self.name = name
        self.fixture = fixture
        self.recorder = recorder
        generation = UUID()
        index = fixture.index(generation)
        metadataOverride = nil
    }

    /// A clip opened through the app's own backend: metadata and index come from its reader.
    init(name: String, clip: MKVClip, index built: MediaFrameIndex, recorder: Recorder) {
        self.name = name
        self.recorder = recorder
        generation = clip.generation
        index = built
        metadataOverride = clip.metadata
        let t = Track(index: clip.metadata.streamIndex, timeBase: clip.metadata.timeBase, pts: built.frames.map(\.pts),
                      displayEnd: built.displayEnd, width: clip.metadata.displayWidth, height: clip.metadata.displayHeight,
                      codec: clip.metadata.codecName)
        fixture = Fixture(id: clip.url.lastPathComponent, path: clip.url.path, track: t, hasAudio: clip.metadata.hasAudio, duration: nil)
    }

    let metadataOverride: MediaMetadata?

    func open(out: URL, mpvLog: Bool, extra: [MKVPlaybackOptions.Option], withIndex: Bool = true) throws {
        var options = extra
        if mpvLog {
            let dir = out.appendingPathComponent("mpvlog")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            options.append(.init("log-file", dir.appendingPathComponent("\(recorder.label)-\(name).log").path, required: false))
        }
        MKVLatencyHook.current = options
        var configuration = MKVPlaybackConfiguration.standard
        configuration.audioOutput = "null"  // never Core Audio in a headless measurement
        let sink = self.sink
        configuration.log = { sink.append($0) }
        op = "open"
        opStart = now()
        recorder.add(name, op, "harness.init-begin", opStart, opStart, fixture.id)
        controller = try MKVPlaybackController(url: URL(fileURLWithPath: fixture.path), generation: generation,
                                               metadata: metadataOverride ?? fixture.metadata(), configuration: configuration)
        recorder.add(name, op, "harness.init-returned", now(), opStart)
        MKVLatencyHook.current = []
        controller.presentationObserver = { [unowned self] info in
            self.presentations.append((info, now()))
            let key = info.key.map { "ord=\($0.ordinal.map(String.init) ?? "pending") pts=\($0.pts)" } ?? "nil(\(info.unresolvedReason ?? ""))"
            self.recorder.add(self.name, self.op, "present.rendered", info.renderedAt, self.opStart,
                              "seq=\(info.sequence) flags=\(info.flagsDescription) id=\(info.frameID) tagpts=\(info.tagPTS) \(key) paused=\(info.paused)")
            self.recorder.add(self.name, self.op, "present.published", info.publishedAt, self.opStart, "seq=\(info.sequence)")
        }
        let stream = controller.events()
        eventsTask = Task { @MainActor [weak self] in
            for await event in stream {
                guard let self else { return }
                switch event {
                case .seeking(let value): self.recorder.add(self.name, self.op, "event.seeking", now(), self.opStart, "\(value)")
                case .status(let value): self.recorder.add(self.name, self.op, "event.status", now(), self.opStart, "\(value)")
                default: break
                }
            }
        }
        if withIndex { controller.setFrameIndex(index) }
    }

    /// Moves the controller's log lines into the event log under the op that was running.
    func flushSink() {
        for (t, line) in sink.drain() { recorder.add(name, op, "log", t, opStart, line) }
    }

    func waitFor(timeoutMs: Int = 5000, _ condition: () -> Bool) async -> Bool {
        let start = now()
        while Double(now() - start) / 1e6 < Double(timeoutMs) {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(1))
        }
        return condition()
    }

    /// No seek pending and nothing published for `quietMs`.
    func settle(quietMs: Int = 300) async {
        let start = now()
        while Double(now() - start) / 1e6 < 6000 {
            try? await Task.sleep(for: .milliseconds(5))
            let last = presentations.last?.at ?? start
            if !controller.isSeeking, controller.status != .loading, Double(now() - max(last, start)) / 1e6 >= Double(quietMs) { break }
        }
        flushSink()
    }

    func firstPicture() async -> Bool {
        let ok = await waitFor(timeoutMs: 6000) { presentations.contains { $0.info.hasPicture } }
        if let first = presentations.first(where: { $0.info.hasPicture }) {
            recorder.add(name, op, "milestone.first-picture-published", first.info.publishedAt, opStart)
        }
        return ok
    }

    func seek(ordinal: Int) async -> Bool {
        flushSink()
        op = "seek#\(ordinal)"
        let before = presentations.count
        opStart = now()
        recorder.add(name, op, "harness.seek-call", opStart, opStart, "from=\(controller.presentedFrame?.ordinal.map(String.init) ?? "?")")
        controller.seek(to: index.frames[ordinal])
        recorder.add(name, op, "harness.seek-returned", now(), opStart)
        let ok = await waitFor { presentations[before...].contains { $0.info.key?.ordinal == ordinal } }
        if let hit = presentations[before...].first(where: { $0.info.key?.ordinal == ordinal }) {
            recorder.add(name, op, "milestone.target-published", hit.info.publishedAt, opStart, "seq=\(hit.info.sequence)")
        }
        await settle(quietMs: 150)
        return ok
    }

    /// `reseekAfterRate` (host-side candidate fix, measured here only): set the rate, pause again, re-issue
    /// an exact seek to the presented picture so libmpv recomputes its frame timer at the new speed, then play.
    func play(rate: Float, spanMs: Int, reseekAfterRate: Bool = false, poll: Bool = false) async {
        if reseekAfterRate && rate != 1, let ordinal = controller.presentedFrame?.ordinal {
            _ = controller.setRate(rate)
            controller.pause()
            await settle(quietMs: 100)
            _ = await seek(ordinal: ordinal)
        }
        flushSink()
        op = "play\(rate)x"
        opStart = now()
        let poller = poll ? PropertyPoller(handle: mpvHandle(of: controller), session: name, op: op, t0: opStart) : nil
        poller?.start()
        recorder.add(name, op, "harness.play-call", opStart, opStart, reseekAfterRate ? "reseek-after-rate" : "")
        if rate == 1 || reseekAfterRate { controller.play() } else { _ = controller.setRate(rate) }
        try? await Task.sleep(for: .milliseconds(spanMs))
        controller.pause()
        recorder.add(name, op, "harness.pause-call", now(), opStart)
        await settle()
        if let poller {
            poller.stop()
            for row in poller.rows() { recorder.add(name, op, "poll", row.0, opStart, row.1) }
        }
    }

    func close() {
        flushSink()
        op = "close"
        controller.close()
        eventsTask?.cancel()
    }
}

// MARK: - Modes

@MainActor
func parseExtraOptions() -> [MKVPlaybackOptions.Option] {
    guard let text = ProcessInfo.processInfo.environment["SFV_LAT_OPTS"], !text.isEmpty else { return [] }
    return text.split(separator: ";").compactMap { (pair: Substring) -> MKVPlaybackOptions.Option? in
        let parts = pair.split(separator: "=", maxSplits: 1).map(String.init)
        guard parts.count == 2 else { return nil }
        return MKVPlaybackOptions.Option(parts[0], parts[1], required: false)
    }
}

@MainActor
func runLatency(fixtures: [String: Fixture], recorder: Recorder, out: URL, mpvLog: Bool, extra: [MKVPlaybackOptions.Option]) async throws -> Int {
    var failures = 0
    // Opens: the first in the process is "cold"; then warm repeats.
    for (i, id) in ["A", "A", "A", "B", "SILENT"].enumerated() {
        let s = Session(name: "open\(i)-\(id)", fixture: fixtures[id]!, recorder: recorder)
        try s.open(out: out, mpvLog: mpvLog, extra: extra)
        if !(await s.firstPicture()) { failures += 1; print("FAIL \(s.name): no first picture") }
        await s.settle()
        s.close()
    }
    // Seeks on a paused A (same targets as the 2.2 runner), then B (audio track present).
    let a = Session(name: "seeks-A", fixture: fixtures["A"]!, recorder: recorder)
    try a.open(out: out, mpvLog: mpvLog, extra: extra)
    _ = await a.firstPicture(); await a.settle()
    for ordinal in [29, 0, 12, 13, 22, 5, 28, 1, 14, 20, 24, 23, 25, 11] {
        if !(await a.seek(ordinal: ordinal)) { failures += 1; print("FAIL seeks-A #\(ordinal) never keyed") }
    }
    a.close()
    let b = Session(name: "seeks-B", fixture: fixtures["B"]!, recorder: recorder)
    try b.open(out: out, mpvLog: mpvLog, extra: extra)
    _ = await b.firstPicture(); await b.settle()
    for ordinal in [2, 0, 1, 2, 0, 1] {
        if !(await b.seek(ordinal: ordinal)) { failures += 1; print("FAIL seeks-B #\(ordinal) never keyed") }
    }
    b.close()
    // The app's own MKV open path before the player: FFmpeg probe (MKVBackend.openClip), then the
    // index scan the strip and keys need (MKVClip.frameIndex). Recorded beside the player's first picture.
    for id in ["A", "B"] {
        let t0 = now()
        let clip = try await MKVBackend().openClip(URL(fileURLWithPath: fixtures[id]!.path), generation: UUID())
        let t1 = now()
        _ = try await clip.frameIndex(progress: { _ in })
        let t2 = now()
        recorder.add("app-\(id)", "open", "app.backend-openClip", t1, t0)
        recorder.add("app-\(id)", "open", "app.frameIndex-built", t2, t0)
        clip.close()
    }
    return failures
}

@MainActor
func runPacing(fixtures: [String: Fixture], recorder: Recorder, out: URL, mpvLog: Bool, extra: [MKVPlaybackOptions.Option]) async throws -> Int {
    let env = ProcessInfo.processInfo.environment
    let reseek = env["SFV_LAT_RESEEK_ON_RATE"] == "1"
    let poll = env["SFV_LAT_POLL"] == "1"
    // B: audio, long holds. F28: silent, 1 s holds (separates "audio" from "speed change while paused").
    for (id, rate) in [("B", Float(1)), ("B", Float(0.5)), ("F28", Float(0.5)), ("F28", Float(1)), ("SILENT", Float(1)), ("A", Float(1))] {
        let s = Session(name: "pace-\(id)-\(rate)x", fixture: fixtures[id]!, recorder: recorder)
        try s.open(out: out, mpvLog: mpvLog, extra: extra)
        _ = await s.firstPicture(); await s.settle()
        _ = await s.seek(ordinal: 0)
        let span = min(Double(s.index.displayEnd - s.index.frames[0].pts) / 1000 / Double(rate), 4.5)
        await s.play(rate: rate, spanMs: Int(span * 1000) + 800, reseekAfterRate: reseek, poll: poll)
        s.close()
    }
    return 0
}

func cpuSeconds() -> Double {
    var usage = rusage()
    getrusage(RUSAGE_SELF, &usage)
    return Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec) + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1e6
}

/// The libmpv handle inside the controller (private `core.mpv`), read by reflection, for polling only.
@MainActor
func mpvHandle(of controller: MKVPlaybackController) -> OpaquePointer? {
    guard let core = Mirror(reflecting: controller).children.first(where: { $0.label == "core" })?.value else { return nil }
    return Mirror(reflecting: core).children.first(where: { $0.label == "mpv" })?.value as? OpaquePointer
}

/// Polls libmpv's audio and A-V properties every 5 ms on its own thread (trace runs only).
final class PropertyPoller: @unchecked Sendable {
    private let handle: OpaquePointer?
    private let stopFlag = Atomic<Bool>(false)
    private let storage = Mutex<[(UInt64, String)]>([])
    private let done = DispatchSemaphore(value: 0)
    init(handle: OpaquePointer?, session: String, op: String, t0: UInt64) { self.handle = handle }

    func start() {
        guard let handle else { done.signal(); return }
        let box = UncheckedHandle(pointer: handle)
        Thread.detachNewThread { [self] in
            let names = ["time-pos", "audio-pts", "avsync", "total-avsync-change", "speed", "audio-speed-correction"]
            while !stopFlag.load(ordering: .acquiring) {
                var parts: [String] = []
                for name in names {
                    var value = 0.0
                    let rc = mpv_get_property(box.pointer, name, MPV_FORMAT_DOUBLE, &value)
                    parts.append("\(name)=\(rc >= 0 ? String(format: "%.4f", value) : "na")")
                }
                let line = parts.joined(separator: " ")
                storage.withLock { $0.append((now(), line)) }
                usleep(5000)
            }
            done.signal()
        }
    }

    func stop() { stopFlag.store(true, ordering: .releasing); done.wait() }
    func rows() -> [(UInt64, String)] { storage.withLock { $0 } }

    private struct UncheckedHandle: @unchecked Sendable { let pointer: OpaquePointer }
}

/// Larger clips (env SFV_LAT_CLIPS, colon-separated absolute paths) opened through the app's backend:
/// first picture, then exact seeks to the picture just before each of the first two keyframes after the
/// first (the longest decode run from a keyframe), to the picture just after a keyframe, and back to 0.
@MainActor
func runClips(recorder: Recorder, out: URL, mpvLog: Bool, extra: [MKVPlaybackOptions.Option]) async throws -> Int {
    let paths = (ProcessInfo.processInfo.environment["SFV_LAT_CLIPS"] ?? "").split(separator: ":").map(String.init)
    var failures = 0
    for path in paths {
        let name = "clip-" + URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
        let t0 = now()
        let clip = try await MKVBackend().openClip(URL(fileURLWithPath: path), generation: UUID())
        let t1 = now()
        let built = try await clip.frameIndex(progress: { _ in })
        let t2 = now()
        recorder.add(name, "app-open", "app.backend-openClip", t1, t0)
        recorder.add(name, "app-open", "app.frameIndex-built", t2, t0, "pictures=\(built.count)")
        let s = Session(name: name, clip: clip, index: built, recorder: recorder)
        try s.open(out: out, mpvLog: mpvLog, extra: extra)
        if !(await s.firstPicture()) { failures += 1 }
        await s.settle()
        let count = built.count
        // Keyframes are not in the index; the clips are authored with a fixed GOP named in the file name
        // (gop2s = 60 pictures, gop20s = 600), so the targets are computed from that.
        let gop = name.contains("gop20s") ? 600 : 60
        var targets: [Int] = []
        for t in [gop - 1, gop + 1, 2 * gop - 1, count / 2, 0, count - 1] where t >= 0 && t < count && targets.last != t {
            targets.append(t)
        }
        for ordinal in targets {
            if !(await s.seek(ordinal: ordinal)) { failures += 1; print("FAIL \(name) #\(ordinal)") }
        }
        // Playback cost: 3 s at 1x from picture 0; process CPU time (user + system) and pictures shown.
        _ = await s.seek(ordinal: 0)
        let shownBefore = s.presentations.count
        let cpu0 = cpuSeconds()
        await s.play(rate: 1, spanMs: 3000)
        let cpu1 = cpuSeconds()
        let distinct = Set(s.presentations[shownBefore...].filter { !$0.info.paused && $0.info.hasPicture }.map(\.info.frameID)).count
        recorder.add(name, "play1.0x", "cost.cpu-seconds", now(), now(), String(format: "%.3f pictures=%d", cpu1 - cpu0, distinct))
        s.close()
        clip.close()
    }
    return failures
}

// MARK: - Entry

@main
struct MKVLatencyProbe {
    @MainActor
    static func main() async {
        let args = CommandLine.arguments
        guard args.count >= 5 else { print("usage: MKVLatencyProbe FIXTURES_RUN OUT_DIR latency|pacing LABEL"); exit(2) }
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)
        let run = URL(fileURLWithPath: args[1]), out = URL(fileURLWithPath: args[2])
        let env = ProcessInfo.processInfo.environment
        let variant = env["SFV_LAT_VARIANT"] ?? "baseline"
        let mpvLog = env["SFV_LAT_MPVLOG"] == "1"
        do {
            try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
            let fixtures = try loadFixtures(run)
            let recorder = Recorder(label: args[4], variant: variant, out: out)
            let extra = parseExtraOptions()
            print("variant \(variant) extra options: \(extra.map { "\($0.name)=\($0.value)" }.joined(separator: " ")) mpvlog=\(mpvLog)")
            let failures: Int
            switch args[3] {
            case "latency": failures = try await runLatency(fixtures: fixtures, recorder: recorder, out: out, mpvLog: mpvLog, extra: extra)
            case "clips": failures = try await runClips(recorder: recorder, out: out, mpvLog: mpvLog, extra: extra)
            case "pacing": failures = try await runPacing(fixtures: fixtures, recorder: recorder, out: out, mpvLog: mpvLog, extra: extra)
            default: print("unknown mode \(args[3])"); exit(2)
            }
            try? await Task.sleep(for: .milliseconds(200))
            try recorder.write()
            print(failures == 0 ? "OK \(args[3]) \(args[4])" : "FAIL \(failures)")
            exit(failures == 0 ? 0 : 1)
        } catch {
            print("FAIL \(error)")
            exit(1)
        }
    }
}
