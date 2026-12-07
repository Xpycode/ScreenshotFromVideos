//
//  MKVPlaybackTests.swift — headless checks of the MKV player (direct-MKV plan, task 2.2).
//
//  Repeats the experiment's audit in-app: the real MKVPlaybackController renders into its
//  IOSurfaces (offscreen OpenGL, no window), and EVERY presentation — paused, during held seeks
//  and while playing — is saved as a PNG next to the key the controller reported for it. The
//  independent marker verifier (scripts/tests/mkv-fixtures, bin/marker-verifier) then reads the
//  picture, and the fixture manifest says which stream and PTS that marker belongs to. A key that
//  disagrees is a wrong key. The controller never sees markers or the manifest's expectations;
//  the test only builds the reader-shaped inputs (MediaMetadata, MediaFrameIndex) from it.
//
//  Also: direct-file evidence (fd sampler + FIFO sidecar detector, with positive controls on a raw
//  libmpv), lifecycle (idempotent close, nothing published after close, stale generation ignored),
//  latency (first picture, seek), and orientation (Matroska Projection rotation).
//
//  Run through scripts/tests/run-mkv-playback-tests.sh FIXTURES_RUN [EVIDENCE_DIR].
//

import AppKit
import CoreMedia
import CryptoKit
import Darwin
import Foundation
import ImageIO
import IOSurface
import MediaStackC
import Synchronization
import UniformTypeIdentifiers

// MARK: - Manifest

struct FixtureTrack {
    let index: Int
    let timeBase: MediaTimeBase
    let pts: [Int64]
    let displayEnd: Int64
    let marker: Int
    let displayWidth: Int
    let displayHeight: Int
    let codec: String
    /// Position among the file's moving-picture tracks (manifest order) and the coded size.
    let position: Int
    let codedWidth: Int
    let codedHeight: Int
}

struct Fixture {
    let id: String
    let path: String
    let sha256: String
    let selected: Int?
    let tracks: [Int: FixtureTrack]
    let hasAudio: Bool
    let durationSeconds: Double?

    var track: FixtureTrack { tracks[selected!]! }

    func metadata() -> MediaMetadata {
        let t = track
        return MediaMetadata(codecName: t.codec, streamIndex: t.index, timeBase: t.timeBase, displayWidth: t.displayWidth,
                             displayHeight: t.displayHeight,
                             duration: durationSeconds.map { CMTime(value: Int64(($0 * 1000).rounded()), timescale: 1000) },
                             nominalFrameRate: nil, hasAudio: hasAudio,
                             videoPosition: t.position, codedWidth: t.codedWidth, codedHeight: t.codedHeight)
    }

    func index(generation: UUID) -> MediaFrameIndex {
        let t = track
        return MediaFrameIndex(generation: generation, streamIndex: t.index, timeBase: t.timeBase,
                               presentationTimestamps: t.pts, displayEnd: t.displayEnd)!
    }
}

struct Manifest {
    let fixtures: [String: Fixture]
    /// Marker track → (fixture id, FFmpeg stream index).
    let markerOwner: [Int: (fixture: String, stream: Int)]

    init(run: URL) throws {
        let data = try Data(contentsOf: run.appendingPathComponent("manifest.json"))
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let list = root["fixtures"] as? [[String: Any]] else { throw Failure("manifest.json: no fixtures") }
        var fixtures: [String: Fixture] = [:]
        var owners: [Int: (String, Int)] = [:]
        for entry in list {
            guard let id = entry["id"] as? String, let containers = entry["containers"] as? [String: Any],
                  let mkv = containers["mkv"] as? [String: Any], let path = mkv["absolute_path"] as? String else { continue }
            var tracks: [Int: FixtureTrack] = [:]
            for (position, raw) in ((mkv["video_tracks"] as? [[String: Any]]) ?? []).enumerated() {
                guard let index = raw["index"] as? Int, let coded = raw["coded_size"] as? [Int], coded.count == 2, let tb = raw["time_base"] as? String,
                      let pts = raw["pts"] as? [Int], let end = raw["display_end_pts"] as? Int,
                      let marker = raw["marker_track"] as? Int, let size = raw["display_size"] as? [Int],
                      let codec = raw["codec"] as? String else { continue }
                let parts = tb.split(separator: "/").compactMap { Int32($0) }
                guard parts.count == 2, let timeBase = MediaTimeBase(numerator: parts[0], denominator: parts[1]) else { continue }
                tracks[index] = FixtureTrack(index: index, timeBase: timeBase, pts: pts.map(Int64.init),
                                             displayEnd: Int64(end), marker: marker, displayWidth: size[0],
                                             displayHeight: size[1], codec: codec, position: position,
                                             codedWidth: coded[0], codedHeight: coded[1])
                owners[marker] = (id, index)
            }
            if let cover = mkv["cover_art"] as? [String: Any], let marker = (entry["intended"] as? [String: Any])
                .flatMap({ $0["cover_art"] as? [String: Any] })?["marker_track"] as? Int {
                owners[marker] = (id, (cover["index"] as? Int) ?? -1)
            }
            let duration = (mkv["format_duration_s"] as? String).flatMap(Double.init)
                ?? (mkv["format_duration_s"] as? Double)
            fixtures[id] = Fixture(id: id, path: path, sha256: (mkv["sha256"] as? String) ?? "",
                                   selected: mkv["selected_video_index"] as? Int, tracks: tracks,
                                   hasAudio: mkv["audio"] is [String: Any], durationSeconds: duration)
        }
        self.fixtures = fixtures
        markerOwner = owners
    }
}

struct Failure: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

// MARK: - Evidence rows

struct PresentationRow {
    let caseName: String
    let fixture: String
    let generation: UUID
    let action: String
    let sequence: UInt64
    let key: MediaFrame?
    let reason: String?
    let flags: String
    let hasPicture: Bool
    let frameID: UInt64
    let tagPTS: Double
    let paused: Bool
    let png: String
    let publishedAt: UInt64
}

struct ShotRow {
    let caseName: String
    let fixture: String
    let generation: UUID
    let id: String
    let presentation: UInt64
    let key: MediaFrame?
    let reason: String?
    let want: Int?
    let wantPending: Bool
    let expectNoPicture: Bool
    let clockKey: MediaFrame?
    let seeking: Bool
    let png: String
}

final class PNGWriter: @unchecked Sendable {
    private let queue = DispatchQueue(label: "png-writer")
    private let group = DispatchGroup()

    func write(_ image: CGImage, to url: URL) {
        let box = UncheckedImage(image: image)
        queue.async(group: group) {
            guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)
            else { return }
            CGImageDestinationAddImage(destination, box.image, nil)
            CGImageDestinationFinalize(destination)
        }
    }

    func drain() { group.wait() }

    private struct UncheckedImage: @unchecked Sendable { let image: CGImage }
}

/// Copies the surface's BGRA pixels into an sRGB CGImage (top-down rows, as Core Animation shows it).
func image(of surface: IOSurfaceRef) -> CGImage? {
    IOSurfaceLock(surface, .readOnly, nil)
    defer { IOSurfaceUnlock(surface, .readOnly, nil) }
    let width = IOSurfaceGetWidth(surface), height = IOSurfaceGetHeight(surface)
    let rowBytes = IOSurfaceGetBytesPerRow(surface)
    let data = Data(bytes: IOSurfaceGetBaseAddress(surface), count: rowBytes * height)
    guard let provider = CGDataProvider(data: data as CFData) else { return nil }
    return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: rowBytes,
                   space: CGColorSpace(name: CGColorSpace.sRGB)!,
                   bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue
                                            | CGBitmapInfo.byteOrder32Little.rawValue),
                   provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
}

func now() -> UInt64 { DispatchTime.now().uptimeNanoseconds }
func ms(_ nanoseconds: UInt64) -> Double { Double(nanoseconds) / 1_000_000 }

// MARK: - Session (one controller generation)

@MainActor
final class Session {
    let harness: Harness
    let caseName: String
    let fixture: Fixture
    let generation = UUID()
    let controller: MKVPlaybackController
    let index: MediaFrameIndex
    let openedAt: UInt64
    var action = "open"
    var lastSequence: UInt64 = 0
    var lastPNG = ""
    var lastPublished: UInt64 = 0
    var firstPictureAt: UInt64?
    var presentations = 0
    var waiters: [(MKVPresentationInfo) -> Void] = []
    var logLines: [String] = []

    init(harness: Harness, caseName: String, fixture: Fixture, audio: Bool, withIndex: Bool) throws {
        self.harness = harness
        self.caseName = caseName
        self.fixture = fixture
        index = fixture.index(generation: generation)
        let logBox = LogBox()
        var configuration = MKVPlaybackConfiguration.standard
        configuration.audioOutput = "null"
        configuration.log = { line in logBox.append(line) }
        _ = audio
        openedAt = now()
        controller = try MKVPlaybackController(url: URL(fileURLWithPath: fixture.path), generation: generation,
                                               metadata: fixture.metadata(), configuration: configuration)
        self.logBox = logBox
        let directory = harness.evidence.appendingPathComponent("cases/\(caseName)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        controller.presentationObserver = { [unowned self] info in self.record(info) }
        if withIndex { controller.setFrameIndex(index) }
    }

    let logBox: LogBox

    private func record(_ info: MKVPresentationInfo) {
        presentations += 1
        lastSequence = info.sequence
        lastPublished = info.publishedAt
        if info.hasPicture, firstPictureAt == nil { firstPictureAt = info.publishedAt }
        let png = "cases/\(caseName)/p\(String(format: "%05d", info.sequence)).png"
        lastPNG = png
        if let cgImage = image(of: info.surface) {
            harness.writer.write(cgImage, to: harness.evidence.appendingPathComponent(png))
        }
        harness.presentations.append(PresentationRow(
            caseName: caseName, fixture: fixture.id, generation: generation, action: action, sequence: info.sequence,
            key: info.key, reason: info.unresolvedReason, flags: info.flagsDescription, hasPicture: info.hasPicture,
            frameID: info.frameID, tagPTS: info.tagPTS, paused: info.paused, png: png,
            publishedAt: info.publishedAt))
        let current = waiters
        waiters = []
        for waiter in current { waiter(info) }
    }

    func sleep(_ milliseconds: Int) async {
        try? await Task.sleep(for: .milliseconds(milliseconds))
    }

    /// Waits until no seek is pending and nothing was presented for `quiet` ms.
    func settle(quiet: Int = 250, timeout: Int = 6000) async {
        let start = now()
        while ms(now() - start) < Double(timeout) {
            await sleep(10)
            let idle = !controller.isSeeking && controller.status != .loading
                && ms(now() - max(lastPublished, start)) >= Double(quiet)
            if idle { return }
        }
        harness.note("\(caseName)/\(action): settle timed out after \(timeout) ms")
    }

    func waitUntil(timeout: Int = 5000, _ condition: () -> Bool) async -> Bool {
        let start = now()
        while ms(now() - start) < Double(timeout) {
            if condition() { return true }
            await sleep(5)
        }
        return condition()
    }

    func shot(_ id: String, want: Int? = nil, wantPending: Bool = false, expectNoPicture: Bool = false) {
        harness.shots.append(ShotRow(
            caseName: caseName, fixture: fixture.id, generation: generation, id: id, presentation: lastSequence,
            key: controller.presentedFrame, reason: controller.unresolvedReason, want: want, wantPending: wantPending,
            expectNoPicture: expectNoPicture, clockKey: controller.clockKeyForComparison, seeking: controller.isSeeking,
            png: lastPNG))
    }

    func frame(_ ordinal: Int) -> MediaFrame { index.frames[ordinal] }

    func seek(ms value: Int64) {
        action = "seek \(value) ms"
        controller.seek(to: CMTime(value: value, timescale: 1000))
    }

    func seek(ordinal: Int) {
        action = "seek #\(ordinal)"
        controller.seek(to: frame(ordinal))
    }

    func step(_ delta: Int) {
        action = "step \(delta)"
        controller.step(by: delta)
    }

    func hold(_ held: Bool) {
        action = held ? "hold" : "release"
        controller.setPresentationHold(held)
    }

    func play(rate: Float = 1) {
        action = "play \(rate)x"
        if rate == 1 { controller.play() } else { _ = controller.setRate(rate) }
    }

    func pause() {
        action = "pause"
        controller.pause()
    }

    /// Time from `start` until a presentation keyed `ordinal` is published (nil on timeout).
    func latency(toOrdinal ordinal: Int, from start: UInt64, timeout: Int = 4000) async -> Double? {
        let reached = await waitUntil(timeout: timeout) { controller.presentedFrame?.ordinal == ordinal }
        return reached ? ms(lastPublished - start) : nil
    }

    func close() {
        action = "close"
        controller.close()
        harness.logs.append(contentsOf: logBox.lines.map { "[\(caseName)] \($0)" })
    }
}

final class LogBox: @unchecked Sendable {
    private let storage = Mutex<[String]>([])
    func append(_ line: String) { storage.withLock { $0.append(line) } }
    var lines: [String] { storage.withLock { $0 } }
}

// MARK: - Direct-file evidence

/// Samples this process's open file descriptors (proc_pidinfo), as the experiment's hx_trace did.
final class FDSampler: @unchecked Sendable {
    struct Row: Hashable { let kind: String; let path: String }
    private let rows = Mutex<[Row: Int]>([:])
    private let running = Atomic<Bool>(false)
    private var thread: Thread?

    func start(periodMicroseconds: UInt32 = 500) {
        running.store(true, ordering: .releasing)
        let thread = Thread { [self] in
            while running.load(ordering: .acquiring) {
                pass()
                usleep(periodMicroseconds)
            }
        }
        thread.start()
        self.thread = thread
    }

    func stop() -> [Row: Int] {
        running.store(false, ordering: .releasing)
        usleep(5000)
        pass()
        return rows.withLock { $0 }
    }

    private func pass() {
        let pid = getpid()
        let size = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
        guard size > 0 else { return }
        let capacity = Int(size) / MemoryLayout<proc_fdinfo>.stride + 64
        var fds = [proc_fdinfo](repeating: proc_fdinfo(), count: capacity)
        let got = fds.withUnsafeMutableBytes {
            proc_pidinfo(pid, PROC_PIDLISTFDS, 0, $0.baseAddress, Int32($0.count))
        }
        let count = Int(got) / MemoryLayout<proc_fdinfo>.stride
        var seen: [Row] = []
        for fd in fds.prefix(count) {
            if fd.proc_fdtype == UInt32(PROX_FDTYPE_VNODE) {
                var info = vnode_fdinfowithpath()
                let n = proc_pidfdinfo(pid, fd.proc_fd, PROC_PIDFDVNODEPATHINFO, &info,
                                       Int32(MemoryLayout<vnode_fdinfowithpath>.size))
                if n == Int32(MemoryLayout<vnode_fdinfowithpath>.size) {
                    let path = withUnsafeBytes(of: info.pvip.vip_path) { raw in
                        String(decoding: raw.prefix(while: { $0 != 0 }), as: UTF8.self)
                    }
                    seen.append(Row(kind: "vnode", path: path))
                }
            } else if fd.proc_fdtype == UInt32(PROX_FDTYPE_SOCKET) {
                var info = socket_fdinfo()
                let n = proc_pidfdinfo(pid, fd.proc_fd, PROC_PIDFDSOCKETINFO, &info, Int32(MemoryLayout<socket_fdinfo>.size))
                let family = n == Int32(MemoryLayout<socket_fdinfo>.size) ? Int(info.psi.soi_family) : -1
                seen.append(Row(kind: "socket", path: "family=\(family)"))
            }
        }
        rows.withLock { table in for row in seen { table[row, default: 0] += 1 } }
    }
}

/// Sidecars placed as named pipes: any open-for-read of one is caught (a non-blocking write-end
/// open only succeeds while a reader holds it), as the experiment's hx_fifo_watch did.
final class FIFOWatcher: @unchecked Sendable {
    private let paths: [String]
    private let hits = Mutex<[String]>([])
    private let running = Atomic<Bool>(false)

    init(paths: [String]) { self.paths = paths }

    func start() {
        running.store(true, ordering: .releasing)
        Thread { [self] in
            var done = Set<String>()
            while running.load(ordering: .acquiring) {
                for path in paths where !done.contains(path) {
                    let fd = open(path, O_WRONLY | O_NONBLOCK)
                    if fd >= 0 {
                        done.insert(path)
                        hits.withLock { $0.append(path) }
                        close(fd)
                    }
                }
                usleep(200)
            }
        }.start()
    }

    func stop() -> [String] {
        running.store(false, ordering: .releasing)
        usleep(2000)
        return hits.withLock { $0 }
    }
}

func sha256(_ path: String) -> String {
    guard let data = FileManager.default.contents(atPath: path) else { return "unreadable" }
    return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
}

// MARK: - Harness

@MainActor
final class Harness {
    let manifest: Manifest
    let run: URL
    let evidence: URL
    let verifier: String
    let writer = PNGWriter()
    var presentations: [PresentationRow] = []
    var shots: [ShotRow] = []
    var failures: [String] = []
    var notes: [String] = []
    var logs: [String] = []
    var latency: [String] = ["case\tmeasure\ttarget\tms"]
    var findings: [String] = []

    init(run: URL, evidence: URL) throws {
        self.run = run
        self.evidence = evidence
        manifest = try Manifest(run: run)
        verifier = run.appendingPathComponent("bin/marker-verifier").path
    }

    func fail(_ message: String) {
        failures.append(message)
        print("FAIL \(message)")
    }

    func check(_ condition: Bool, _ message: @autoclosure () -> String) {
        if !condition { fail(message()) }
    }

    func note(_ message: String) {
        notes.append(message)
        print("NOTE \(message)")
    }

    func fixture(_ id: String) -> Fixture { manifest.fixtures[id]! }

    func open(_ caseName: String, _ fixtureID: String, audio: Bool = false, withIndex: Bool = true) async throws -> Session {
        let session = try Session(harness: self, caseName: caseName, fixture: fixture(fixtureID), audio: audio,
                                  withIndex: withIndex)
        let ready = await session.waitUntil(timeout: 6000) { session.firstPictureAt != nil }
        if ready, let first = session.firstPictureAt {
            latency.append("\(caseName)\tfirst-picture\topen\t\(String(format: "%.1f", ms(first - session.openedAt)))")
        } else {
            fail("\(caseName): no first picture within 6 s (status \(session.controller.status))")
        }
        await session.settle()
        return session
    }

    // MARK: Cases

    func caseFixtureAPaused() async throws {
        let s = try await open("A-paused", "A")
        s.shot("A01-first-picture", want: 0)
        s.seek(ms: 400); await s.settle(); s.shot("A02-held-entry", want: 12)
        s.seek(ordinal: 12); await s.settle(); s.shot("A02b-same-picture-new-seek", want: 12)
        // seek(to: time) shows the picture HELD at that time (the index decides), not libmpv's
        // "first picture at or after": 2399 ms is still inside ordinal 12's hold.
        s.seek(ms: 2399); await s.settle(); s.shot("A03-seek-inside-hold", want: 12)
        s.seek(ms: 2400); await s.settle(); s.shot("A03b-hold-end", want: 13)
        s.step(1); await s.settle(); s.shot("A04-step-forward", want: 14)
        s.step(-1); await s.settle(); s.shot("A05-step-back", want: 13)
        s.step(-1); await s.settle(); s.shot("A06-step-back-into-hold", want: 12)
        s.action = "redraw"; s.controller.requestRedraw(); await s.settle(); s.shot("A07-redraw", want: 12)
        // Held seek A→B: the old picture stays on the surface and stays the reported key.
        s.hold(true); s.seek(ms: 2400)
        // Task 3.1: relative input anchors on the pending target (#13), never on the presented key (#12).
        check(s.controller.pendingSeekTime == s.frame(13).presentationTime && s.controller.presentedFrame == s.frame(12),
              "pendingSeekTime: held seek to 2400 ms gives \(String(describing: s.controller.pendingSeekTime)) with key \(String(describing: s.controller.presentedFrame))")
        await s.sleep(150); s.shot("A08-held-A-to-B-150ms", want: 12)
        await s.sleep(500); s.shot("A09-held-A-to-B-650ms", want: 12)
        s.hold(false); await s.settle(); s.shot("A10-released-B", want: 13)
        s.hold(true); s.seek(ms: 400); await s.sleep(500); s.shot("A11-held-B-to-A", want: 13)
        s.hold(false); await s.settle(); s.shot("A12-released-A", want: 12)
        s.hold(true); s.seek(ms: 0); await s.sleep(1500); s.shot("A13-long-hold", want: 12)
        s.hold(false); await s.settle(); s.shot("A14-after-long-hold", want: 0)
        s.seek(ms: 2900); await s.settle(); s.shot("A15-final-picture", want: 29)
        s.step(1); await s.settle(); s.shot("A16-step-past-end", want: 29)
        s.seek(ms: 2940); await s.settle(); s.shot("A16b-seek-endpoint", want: 29)
        s.seek(ms: 0); await s.settle()
        // Overlapping requests under a hold: the last one wins; the first is never shown.
        s.hold(true); s.seek(ms: 400); await s.sleep(300); s.seek(ordinal: 14); await s.sleep(50)
        s.shot("A17-overlap-held", want: 0)
        s.hold(false); await s.settle(); s.shot("A18-overlap-released", want: 14)
        // Rapid requests without waiting (coalesced), then settle on the last.
        var rng = SystemRandomNumberGenerator()
        var last = 0
        for _ in 0..<25 {
            last = Int.random(in: 0..<30, using: &rng)
            s.seek(ordinal: last)
            await s.sleep(Int.random(in: 0..<25, using: &rng))
        }
        await s.settle(); s.shot("A19-rapid-seeks-last-wins", want: last)
        // Every picture by key (VFR, B-frames, the hold): exact seek lands on the requested picture.
        for ordinal in 0..<30 {
            s.seek(ordinal: ordinal); await s.settle(quiet: 120)
            s.shot("A20-seek-#\(ordinal)", want: ordinal)
        }
        // Repeated steps during a seek accumulate from the latest target.
        s.seek(ordinal: 5); s.step(1); s.step(1); s.step(1)
        check(s.controller.pendingSeekTime == s.frame(8).presentationTime,
              "pendingSeekTime: steps during a seek anchor on #8, got \(String(describing: s.controller.pendingSeekTime))")
        await s.settle(); s.shot("A21-steps-accumulate", want: 8)
        check(s.controller.pendingSeekTime == nil, "pendingSeekTime: nil once the seek settled")
        s.close()
    }

    func casePlayback() async throws {
        let s = try await open("A-playback", "A")
        s.play(); await s.sleep(3300); s.shot("P01-played-to-end", want: 29)
        s.pause(); await s.settle(); s.shot("P02-paused-at-end", want: 29)
        s.seek(ms: 0); await s.settle()
        s.play(rate: 0.5); await s.sleep(1000)
        s.seek(ms: 2400); await s.sleep(600); s.shot("P03-seek-while-playing")
        s.pause(); await s.settle(); s.shot("P04-paused-after-seek")
        s.step(1); await s.settle(); s.shot("P05-step-after-play")
        s.seek(ms: 0); await s.settle()
        s.play(rate: 2); await s.sleep(2000); s.pause(); await s.settle(); s.shot("P06-after-2x")
        // Barrier held while playing: libmpv drops or promotes frames; the key follows the drawn tag.
        s.seek(ms: 2400); await s.settle(); s.play(rate: 0.25)
        await s.sleep(300); s.hold(true); await s.sleep(400); s.shot("P07-held-while-playing")
        s.hold(false); await s.sleep(300); s.shot("P08-released-while-playing")
        s.pause(); await s.settle(); s.shot("P09-paused")
        let ok = s.controller.setRate(-1)
        check(!ok, "A-playback: setRate(-1) must be refused (reverse playback is not offered)")
        s.close()

        let silent = try await open("SILENT-playback", "SILENT")
        silent.play(); await silent.sleep(2400); silent.shot("S01-end", want: 49)
        silent.seek(ordinal: 20); await silent.settle(); silent.shot("S02-seek-20", want: 20)
        silent.play(rate: 0.5); await silent.sleep(800); silent.pause(); await silent.settle(); silent.shot("S03-paused")
        silent.close()

        let f28 = try await open("F28-playback", "F28")
        f28.shot("F01-first", want: 0)
        for (ordinal, msValue) in [(10, Int64(10_000)), (20, 20_000), (27, 27_999), (27, 28_000), (0, 999)] {
            f28.seek(ms: msValue); await f28.settle(); f28.shot("F02-seek-\(msValue)ms", want: ordinal)
        }
        f28.seek(ms: 0); await f28.settle()
        f28.play(rate: 8); await f28.sleep(4800); f28.pause(); await f28.settle(); f28.shot("F03-after-8x", want: 27)
        f28.close()

        let cut = try await open("CUT20-playback", "CUT20")
        cut.play(); await cut.sleep(1100); cut.shot("C01-end", want: 19)
        cut.seek(ordinal: 10); await cut.settle(); cut.shot("C02-cut", want: 10)
        cut.step(-1); await cut.settle(); cut.shot("C03-before-cut", want: 9)
        cut.close()
    }

    /// Track mapping between the reader and libmpv (pure function; authoring files with a leading
    /// unknown-type TrackEntry is impractical, so synthetic libmpv track lists stand in).
    func caseTrackMatch() async throws {
        func track(_ id: Int, _ codec: String = "h264", _ w: Int? = 320, _ h: Int? = 240, picture: Bool = false) -> MKVPlayerVideoTrack {
            MKVPlayerVideoTrack(id: id, codec: codec, width: w, height: h, isPicture: picture)
        }
        func id(_ r: Result<Int, MKVTrackMatch.Failure>) -> Int? { if case .success(let v) = r { return v } else { return nil } }
        func select(_ tracks: [MKVPlayerVideoTrack], _ position: Int?, _ codec: String = "h264",
                    _ w: Int? = 320, _ h: Int? = 240) -> Result<Int, MKVTrackMatch.Failure> {
            MKVTrackMatch.select(from: tracks, position: position, codecName: codec, codedWidth: w, codedHeight: h)
        }
        // [buttons, V1 h264, V2 h264 default]: the reader numbers V1=0, V2=1 and picks V2 (position 1);
        // libmpv lists only the video tracks, V1 then V2. The old ff-index match chose V1.
        check(id(select([track(1), track(2)], 1)) == 2, "trackmatch: review case picks V2")
        check(id(select([track(1), track(2)], 0)) == 1, "trackmatch: position 0 picks V1")
        // Cover art is skipped on both sides, wherever it sits in libmpv's list.
        check(id(select([track(1, "mjpeg", 600, 600, picture: true), track(2), track(3)], 1)) == 3, "trackmatch: cover art first")
        check(id(select([track(1), track(2, "png", 64, 64, picture: true), track(3)], 1)) == 3, "trackmatch: cover art between")
        check(id(select([track(7)], 0)) == 7, "trackmatch: single track, non-trivial id")
        // Refusals: nothing is guessed.
        check(id(select([track(1)], 1)) == nil, "trackmatch: position past the end refused")
        check(id(select([track(1, "mjpeg", 600, 600, picture: true)], 0)) == nil, "trackmatch: only cover art refused")
        check(id(select([track(1, "hevc")], 0)) == nil, "trackmatch: codec mismatch refused")
        check(id(select([track(1, "h264", 640, 480)], 0)) == 1, "trackmatch: single track, size not used")
        check(id(select([track(1, "h264", nil, nil)], 0)) == 1, "trackmatch: single track, unknown libmpv size accepted")
        check(id(select([track(1), track(2, "h264", 640, 480)], 0)) == 1, "trackmatch: several tracks, size picks")
        check(id(select([track(1), track(2, "h264", 640, 480)], 0, "h264", 640, 480)) == nil, "trackmatch: several tracks, size mismatch refused")
        check(id(select([track(1), track(2, "h264", nil, nil)], 1)) == nil, "trackmatch: several tracks, unknown libmpv size refused")
        check(id(select([track(1)], nil)) == nil, "trackmatch: no reader position refused")
        check(id(select([track(1), track(2)], 1, "h264", nil, nil)) == nil, "trackmatch: no reader size refused")
        check(id(select([track(1), track(2, "h264", 640, 480)], 1)) == nil, "trackmatch: the other track's size does not rescue")
        findings.append("trackmatch: 16 synthetic track-list checks")
    }

    func caseFixtureB() async throws {
        let s = try await open("B-audio", "B", audio: true)
        check(s.controller.diagnostics.mpvTrackID != nil, "B: no libmpv track chosen")
        findings.append("B track selection: verified FFmpeg stream 1 → libmpv vid \(s.controller.diagnostics.mpvTrackID.map(String.init) ?? "?"); libmpv video tracks: \(s.controller.diagnostics.videoTracks.joined(separator: " ; "))")
        s.shot("B01-first-picture-at-500ms", want: 0)
        s.seek(ms: 0); await s.settle(); s.shot("B02-clip-zero-in-gap", want: 0)
        s.seek(ms: 499); await s.settle(); s.shot("B03-gap-end", want: 0)
        s.seek(ms: 1000); await s.settle(); s.shot("B04-second", want: 1)
        s.seek(ms: 2000); await s.settle(); s.shot("B05-held-at-2s", want: 1)
        s.seek(ms: 2999); await s.settle(); s.shot("B06-held-at-2999", want: 1)
        s.seek(ms: 3000); await s.settle(); s.shot("B07-third", want: 2)
        s.seek(ms: 3999); await s.settle(); s.shot("B08-last-held", want: 2)
        s.seek(ms: 4000); await s.settle(); s.shot("B09-endpoint", want: 2)
        s.seek(ordinal: 1); await s.settle()
        s.hold(true); s.seek(ordinal: 2); await s.sleep(500); s.shot("B10-held", want: 1)
        s.hold(false); await s.settle(); s.shot("B11-released", want: 2)
        s.hold(true); s.seek(ms: 0); await s.sleep(500); s.shot("B12-held-reverse", want: 2)
        s.hold(false); await s.settle(); s.shot("B13-released-reverse", want: 0)
        s.seek(ordinal: 0); await s.settle(); s.play(rate: 2); await s.sleep(2200)
        s.shot("B14-played-to-end-with-audio", want: 2)
        s.pause(); await s.settle(); s.shot("B15-final", want: 2)
        s.close()

        // The index arrives after the first picture (the reader is still indexing).
        let late = try await open("B-index-late", "B", withIndex: false)
        late.shot("L01-first-picture-pending", wantPending: true)
        check(late.controller.presentedFrame?.ordinal == nil && late.controller.presentedFrame?.pts == 500,
              "B-index-late: before the index the key must be pending with pts 500, got \(String(describing: late.controller.presentedFrame))")
        late.seek(ms: 1000); await late.settle(); late.shot("L02-seek-before-index", wantPending: true)
        late.step(1); await late.settle(); late.shot("L03-step-before-index", wantPending: true)
        late.action = "index"
        late.controller.setFrameIndex(late.index)
        late.shot("L04-index-arrived")
        check(late.controller.presentedFrame?.ordinal != nil, "B-index-late: the index did not resolve the presented key")
        late.seek(ms: 2000); await late.settle(); late.shot("L05-after-index", want: 1)
        late.close()
    }

    func caseOrientationAndTies() async throws {
        let o = try await open("ORIENTED", "ORIENTED")
        o.shot("O01-first", want: 0)
        let d = o.controller.diagnostics
        findings.append("ORIENTED: libmpv video-params/rotate=\(d.rotate.map(String.init) ?? "?") display \(d.displayWidth.map(String.init) ?? "?")x\(d.displayHeight.map(String.init) ?? "?") (coded 240x320, manifest rotation 90° CCW, display 320x240); hwdec-current=\(d.hardwareDecoder ?? "?")")
        // video-out-params/dw,dh are before rotation; libmpv's renderer applies `rotate` (clockwise).
        let turned = (d.rotate ?? 0) % 180 == 90
        let shown = turned ? (d.displayHeight, d.displayWidth) : (d.displayWidth, d.displayHeight)
        check(shown.0 == 320 && shown.1 == 240 && d.rotate == 270,
              "ORIENTED: libmpv shows \(String(describing: shown.0))x\(String(describing: shown.1)) rotate \(String(describing: d.rotate)); want 320x240 with rotate 270 (= 90° counterclockwise)")
        o.seek(ordinal: 5); await o.settle(); o.shot("O02-#5", want: 5)
        o.close()

        let e = try await open("EQPTS", "EQPTS")
        for ordinal in 0..<8 {
            e.seek(ordinal: ordinal); await e.settle(quiet: 150); e.shot("E-seek-#\(ordinal)")
        }
        e.seek(ms: 0); await e.settle()
        e.play(rate: 0.25); await e.sleep(1400); e.pause(); await e.settle(); e.shot("E-after-play")
        e.close()
    }

    /// Pacing while playing: the time between two new pictures on screen against their PTS distance.
    func caseTiming() async throws {
        for (fixtureID, audio, rate) in [("B", true, Float(1)), ("A", false, Float(1)), ("SILENT", false, Float(1)), ("B", true, Float(0.5)), ("A", false, Float(0.5)), ("SILENT", false, Float(2))] {
            let name = "timing-\(fixtureID)-\(rate)x"
            let s = try await open(name, fixtureID, audio: audio)
            s.seek(ordinal: 0); await s.settle()
            let start = presentations.count
            let playStart = now()
            s.play(rate: rate)
            let span = Double(s.index.displayEnd - s.index.frames[0].pts) / 1000 / Double(rate)
            await s.sleep(Int(span * 1000) + 600)
            s.pause(); await s.settle()
            // The first transition is timed from the play() call (it includes the start-up delay).
            var previous: (pts: Int64, at: UInt64) = (s.index.frames[0].pts, playStart)
            var worst = 0.0
            var transitions = 0
            var lines: [String] = []
            var intoLast: String?
            let lastPTS = s.index.frames.last!.pts
            for row in presentations[start...] where row.caseName == name && row.hasPicture && !row.paused {
                guard let b = row.key?.pts, b != previous.pts else { continue }
                let a = previous.pts
                let expected = Double(b - a) / 1000 / Double(rate) * 1000
                let actual = ms(row.publishedAt - previous.at)
                let text = "\(a)->\(b): \(String(format: "%.0f", actual)) ms (pts distance \(String(format: "%.0f", expected)) ms)"
                if b == lastPTS && audio {
                    // With audio, libmpv shows the final picture early after a long hold (open issue).
                    // Recorded, not gated: the reported key is still the drawn picture's.
                    intoLast = text
                } else {
                    worst = max(worst, abs(actual - expected))
                    transitions += 1
                    lines.append(text)
                }
                previous = (b, row.publishedAt)
            }
            latency.append("\(name)\tpacing-worst-error\tplaying\t\(String(format: "%.1f", worst))")
            if let intoLast { latency.append("\(name)\tinto-final-picture-with-audio\tplaying\t\(intoLast)") }
            findings.append("\(name) pacing: \(transitions) transitions, worst |actual - pts distance| \(String(format: "%.0f", worst)) ms"
                            + (intoLast.map { "; into the final picture with audio (not gated): \($0)" } ?? "")
                            + "; " + lines.prefix(4).joined(separator: "; "))
            // Gated without audio only. With audio (ao=null here) libmpv paces video by the audio clock;
            // B at 0.5x showed its second picture at 1x timing. Measured and reported as an open issue for 3.2.
            if audio {
                if worst >= 120 { note("\(name): pacing with audio off by \(String(format: "%.0f", worst)) ms (not gated; open issue)") }
            } else {
                check(worst < 120, "\(name): playback pacing off by \(String(format: "%.0f", worst)) ms (want < 120)")
            }
            s.close()
        }
    }

    /// Pacing gates (task 4.2). Each plays from picture 0 and compares the time between two pictures'
    /// presentations with their PTS distance at that rate. They fail on the pre-4.2 options: B at 1x
    /// showed picture 2 (3.0 s) ~455 ms after picture 1 (1.0 s) because the audio clock started at the
    /// seek target, and the first interval after a rate change to 0.5x ran at the old pace (about half).
    /// The first interval is timed from the play (or rate change) call.
    func casePacing() async throws {
        // (fixture, rate, from ordinal, to ordinal); from == nil times from the play call.
        let runs: [(String, Float, Int?, Int)] = [("B", 1, 1, 2), ("B", 0.5, nil, 1), ("F28", 0.5, nil, 1)]
        for (fixtureID, rate, from, to) in runs {
            let name = "pacing-\(fixtureID)-\(from.map { "\($0)to" } ?? "0to")\(to)-\(rate)x"
            let s = try await open(name, fixtureID, audio: fixtureID == "B")
            s.seek(ordinal: 0); await s.settle()
            let start = now()
            s.play(rate: rate)
            var begin = start
            if let from {
                _ = await s.latency(toOrdinal: from, from: start, timeout: 6000)
                begin = s.lastPublished
            }
            let distance = Double(s.index.frames[to].pts - s.index.frames[from ?? 0].pts)
            let expected = distance / Double(rate)
            let actual = await s.latency(toOrdinal: to, from: begin, timeout: Int(expected) + 3000)
            s.pause(); await s.settle()
            let text = actual.map { String(format: "%.0f", $0) } ?? "never"
            latency.append("\(name)\tinterval\t\(rate)x\t\(text) (want \(String(format: "%.0f", expected)))")
            findings.append("\(name): picture #\(from ?? 0) -> #\(to) after \(text) ms (pts distance \(String(format: "%.0f", distance)) ms at \(rate)x, want \(String(format: "%.0f", expected)) ms +-200)")
            check(actual.map { abs($0 - expected) <= 200 } ?? false,
                  "\(name): interval \(text) ms, want \(String(format: "%.0f", expected)) ms +-200")
            s.close()
        }
    }

    func caseLatency() async throws {
        let s = try await open("A-latency", "A")
        for ordinal in [29, 0, 12, 13, 22, 5, 28, 1, 14, 20] {
            let start = now()
            s.seek(ordinal: ordinal)
            if let value = await s.latency(toOrdinal: ordinal, from: start) {
                latency.append("A-latency\tseek\t#\(ordinal)\t\(String(format: "%.1f", value))")
            } else {
                fail("A-latency: seek to #\(ordinal) never presented")
            }
            await s.settle(quiet: 100)
        }
        s.close()
        let b = try await open("B-latency", "B", audio: true)
        for ordinal in [2, 0, 1, 2, 0] {
            let start = now()
            b.seek(ordinal: ordinal)
            if let value = await b.latency(toOrdinal: ordinal, from: start) {
                latency.append("B-latency\tseek\t#\(ordinal)\t\(String(format: "%.1f", value))")
            } else {
                fail("B-latency: seek to #\(ordinal) never presented")
            }
            await b.settle(quiet: 100)
        }
        b.close()
    }

    func caseLifecycle() async throws {
        let s = try await open("lifecycle-close", "A")
        var events: [(UInt64, PlaybackEvent)] = []
        var finishedAt: UInt64?
        let stream = s.controller.events()
        let consumer = Task { @MainActor in
            for await event in stream { events.append((now(), event)) }
            finishedAt = now()
        }
        s.hold(true)
        s.seek(ordinal: 29)
        await s.sleep(300)                 // picture 29 decoded and queued behind the barrier
        let presentedBefore = s.presentations
        let closedAt = now()
        s.close()
        s.controller.close()               // idempotent
        s.controller.setPresentationHold(false)
        s.controller.seek(ordinal: 3, in: s.index)
        s.controller.play()
        s.controller.requestRedraw()
        await s.sleep(800)
        _ = await consumer.value
        check(s.controller.status == .closed, "lifecycle: status after close is \(s.controller.status)")
        check(s.presentations == presentedBefore, "lifecycle: \(s.presentations - presentedBefore) presentation(s) published after close")
        check(finishedAt != nil, "lifecycle: the event stream did not finish at close")
        let late = events.filter { $0.0 > closedAt && $0.1 != .status(.closed) }
        check(late.isEmpty, "lifecycle: events after close: \(late.map { "\($0.1)" })")
        let afterStream = s.controller.events()
        var count = 0
        for await _ in afterStream { count += 1 }
        check(count == 5, "lifecycle: a stream made after close must replay the state and finish (\(count) events)")

        // Stale generation: an index or key of another generation is ignored by a new player.
        let b = try await open("lifecycle-stale", "B")
        let stale = s.index
        b.controller.setFrameIndex(stale)
        check(b.controller.frameIndex?.generation == b.generation, "stale: an index of another generation was accepted")
        let before = b.controller.presentedFrame
        b.controller.seek(to: stale.frames[1])
        check(!b.controller.isSeeking, "stale: a key of another generation started a seek")
        await b.sleep(300)
        check(b.controller.presentedFrame == before, "stale: a key of another generation moved the picture")
        b.close()

        // Close while playing and right after opening (before the file has loaded).
        let p = try await open("lifecycle-close-playing", "SILENT")
        p.play(); await p.sleep(300); p.close()
        let quick = try Session(harness: self, caseName: "lifecycle-close-immediately", fixture: fixture("A"), audio: false,
                                withIndex: true)
        quick.close()
        await quick.sleep(500)
        check(quick.presentations == 0, "lifecycle: a player closed while loading published \(quick.presentations) presentation(s)")

        // Files the player cannot show: no matching video track, or a corrupt container.
        for (id, label) in [("AUDIO_ONLY", "audio-only"), ("CORRUPT_HEADER", "corrupt-header")] {
            let f = fixture(id)
            let metadata = MediaMetadata(codecName: "h264", streamIndex: 0, timeBase: MediaTimeBase(numerator: 1, denominator: 1000)!,
                                         displayWidth: 320, displayHeight: 240, duration: nil, nominalFrameRate: nil, hasAudio: true)
            var configuration = MKVPlaybackConfiguration.standard
            configuration.audioOutput = "null"
            do {
                let player = try MKVPlaybackController(url: URL(fileURLWithPath: f.path), generation: UUID(), metadata: metadata,
                                                       configuration: configuration)
                var failed = false
                for _ in 0..<300 {
                    if case .failed = player.status { failed = true; break }
                    try? await Task.sleep(for: .milliseconds(10))
                }
                check(failed && player.presentedFrame == nil,
                      "\(label): status \(player.status), presented \(String(describing: player.presentedFrame)); want failed and no key")
                findings.append("\(label): player status \(player.status)")
                player.close()
            } catch {
                findings.append("\(label): open threw \(error.localizedDescription)")
            }
        }
    }

    func caseIsolation() async throws {
        let fm = FileManager.default
        let media = evidence.appendingPathComponent("isolation/media")
        try? fm.removeItem(at: media)
        let fifoDir = media.appendingPathComponent("Prüfung fifo")
        let regularDir = media.appendingPathComponent("Prüfung sidecars")
        let pcSrt = media.appendingPathComponent("pc-srt"), pcMka = media.appendingPathComponent("pc-mka")
        let pcRegular = media.appendingPathComponent("pc-regular")
        let base = "Fixture A – VFR hold"
        let clipA = fixture("A").path, clipB = fixture("B").path
        for dir in [fifoDir, regularDir, pcSrt, pcMka, pcRegular] {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            try fm.copyItem(atPath: clipA, toPath: dir.appendingPathComponent("\(base).mkv").path)
        }
        let fifos = ["srt", "ass", "mka", "m3u"].map { fifoDir.appendingPathComponent("\(base).\($0)").path }
            + [pcSrt.appendingPathComponent("\(base).srt").path, pcMka.appendingPathComponent("\(base).mka").path]
        for path in fifos { check(mkfifo(path, 0o644) == 0, "isolation: mkfifo \(path) failed") }
        try "1\n00:00:00,000 --> 00:00:02,000\nsidecar detection control\n"
            .write(to: regularDir.appendingPathComponent("\(base).srt"), atomically: true, encoding: .utf8)
        try "[Script Info]\nScriptType: v4.00+\n\n[Events]\nFormat: Layer, Start, End, Style, Text\nDialogue: 0,0:00:00.00,0:00:02.00,Default,control\n"
            .write(to: regularDir.appendingPathComponent("\(base).ass"), atomically: true, encoding: .utf8)
        try fm.copyItem(atPath: clipB, toPath: regularDir.appendingPathComponent("\(base).mka").path)
        try "#EXTM3U\n\(base).mkv\n\(base).mka\n".write(to: regularDir.appendingPathComponent("\(base).m3u"), atomically: true, encoding: .utf8)
        try fm.copyItem(atPath: clipB, toPath: pcRegular.appendingPathComponent("\(base).mka").path)
        let hashed = try fm.contentsOfDirectory(atPath: regularDir.path).map { regularDir.appendingPathComponent($0).path }
            + [fifoDir.appendingPathComponent("\(base).mkv").path]
        let hashesBefore = hashed.sorted().map { "\(sha256($0))  \($0)" }
        let listingBefore = try fm.contentsOfDirectory(atPath: regularDir.path).sorted() + fm.contentsOfDirectory(atPath: fifoDir.path).sorted()

        // The player in both folders, with the sampler and the FIFO detector running.
        let sampler = FDSampler()
        let watcher = FIFOWatcher(paths: Array(fifos.prefix(4)))
        sampler.start()
        watcher.start()
        var fx = fixture("A")
        fx = Fixture(id: fx.id, path: fifoDir.appendingPathComponent("\(base).mkv").path, sha256: fx.sha256,
                     selected: fx.selected, tracks: fx.tracks, hasAudio: fx.hasAudio, durationSeconds: fx.durationSeconds)
        let first = try Session(harness: self, caseName: "isolation-fifo-dir", fixture: fx, audio: false, withIndex: true)
        _ = await first.waitUntil(timeout: 6000) { first.firstPictureAt != nil }
        await first.settle(); first.shot("I01-fifo-dir-first", want: 0)
        first.seek(ordinal: 29); await first.settle(); first.shot("I02-fifo-dir-final", want: 29)
        first.seek(ordinal: 0); await first.settle(); first.play(); await first.sleep(400); first.pause()
        await first.settle(); first.shot("I03-fifo-dir-after-play")
        first.close()
        fx = Fixture(id: fx.id, path: regularDir.appendingPathComponent("\(base).mkv").path, sha256: fx.sha256,
                     selected: fx.selected, tracks: fx.tracks, hasAudio: fx.hasAudio, durationSeconds: fx.durationSeconds)
        let second = try Session(harness: self, caseName: "isolation-sidecar-dir", fixture: fx, audio: true, withIndex: false)
        _ = await second.waitUntil(timeout: 6000) { second.firstPictureAt != nil }
        await second.settle(); second.shot("I04-sidecar-dir-first", wantPending: true)
        second.play(); await second.sleep(600); second.pause(); await second.settle(); second.shot("I05-sidecar-dir-after-play")
        second.close()
        await first.sleep(500)   // libmpv cores are destroyed off the main thread
        let hits = watcher.stop()
        let trace = sampler.stop()

        var traceLines = ["kind\tpath\tsamples"]
        let clips = Set([fifoDir, regularDir].map { $0.appendingPathComponent("\(base).mkv").path })
        var sawClip = Set<String>()
        for (row, samples) in trace.sorted(by: { $0.key.path < $1.key.path }) {
            traceLines.append("\(row.kind)\t\(row.path)\t\(samples)")
            if row.kind == "socket" {
                check(row.path == "family=1", "isolation: socket other than AF_UNIX open: \(row.path)")
                continue
            }
            if clips.contains(row.path) { sawClip.insert(row.path); continue }
            if row.path.hasPrefix(media.path) { fail("isolation: the player opened \(row.path)") }
            let lower = row.path.lowercased()
            if [".srt", ".ass", ".mka", ".m3u"].contains(where: { lower.hasSuffix($0) }) {
                fail("isolation: a sidecar-like file was open: \(row.path)")
            }
        }
        try traceLines.joined(separator: "\n").write(to: evidence.appendingPathComponent("isolation/trace.tsv"), atomically: true, encoding: .utf8)
        check(sawClip == clips, "isolation: the sampler did not see both clips open (saw \(sawClip.count))")
        check(hits.isEmpty, "isolation: sidecar FIFO opened by the player: \(hits)")
        let hashesAfter = hashed.sorted().map { "\(sha256($0))  \($0)" }
        check(hashesBefore == hashesAfter, "isolation: a clip or sidecar changed")
        let listingAfter = try fm.contentsOfDirectory(atPath: regularDir.path).sorted() + fm.contentsOfDirectory(atPath: fifoDir.path).sorted()
        check(listingBefore == listingAfter, "isolation: the folder listing changed: \(listingAfter)")

        // Positive controls: a raw libmpv with discovery ON must trip both detectors, proving they can.
        let srtHits = await positiveControl(clip: pcSrt.appendingPathComponent("\(base).mkv").path,
                                            watch: [pcSrt.appendingPathComponent("\(base).srt").path])
        let mkaHits = await positiveControl(clip: pcMka.appendingPathComponent("\(base).mkv").path,
                                            watch: [pcMka.appendingPathComponent("\(base).mka").path])
        let controlSampler = FDSampler()
        controlSampler.start()
        _ = await positiveControl(clip: pcRegular.appendingPathComponent("\(base).mkv").path, watch: [])
        let controlTrace = controlSampler.stop()
        let sawMka = controlTrace.keys.contains { $0.path == pcRegular.appendingPathComponent("\(base).mka").path }
        check(!srtHits.isEmpty, "isolation positive control: libmpv with sub-auto=fuzzy did not open the .srt FIFO (detector blind?)")
        check(!mkaHits.isEmpty, "isolation positive control: libmpv with audio-file-auto=fuzzy did not open the .mka FIFO")
        check(sawMka, "isolation positive control: the fd sampler did not see the sidecar .mka that libmpv loaded")
        let summary = [
            "player FIFO hits: \(hits.count) (watched: \(fifos.prefix(4).map { ($0 as NSString).lastPathComponent }.joined(separator: ", ")))",
            "player vnodes: \(trace.keys.filter { $0.kind == "vnode" }.count) distinct paths; clips seen: \(sawClip.count)/2; sockets: \(Set(trace.keys.filter { $0.kind == "socket" }.map(\.path)).sorted())",
            "positive control .srt FIFO hits: \(srtHits.count); .mka FIFO hits: \(mkaHits.count); fd sampler saw sidecar .mka: \(sawMka)",
            "hashes unchanged: \(hashesBefore == hashesAfter); folder listing unchanged: \(listingBefore == listingAfter)",
        ]
        findings.append(contentsOf: summary.map { "isolation: \($0)" })
        try (summary + ["", "hashes:"] + hashesAfter).joined(separator: "\n")
            .write(to: evidence.appendingPathComponent("isolation/summary.txt"), atomically: true, encoding: .utf8)
    }

    /// A raw libmpv (not the app's player) with sidecar discovery deliberately ON.
    func positiveControl(clip: String, watch: [String]) async -> [String] {
        let watcher = FIFOWatcher(paths: watch)
        if !watch.isEmpty { watcher.start() }
        guard let mpv = mpv_create() else { return [] }
        for (name, value) in [("config", "no"), ("vo", "null"), ("ao", "null"), ("pause", "yes"), ("idle", "yes"),
                              ("sub-auto", "fuzzy"), ("audio-file-auto", "fuzzy"), ("autoload-files", "yes"),
                              ("terminal", "no")] {
            mpv_set_option_string(mpv, name, value)
        }
        mpv_initialize(mpv)
        var args: [UnsafeMutablePointer<CChar>?] = ["loadfile", clip].map { strdup($0) } + [nil]
        _ = args.withUnsafeMutableBufferPointer { buffer in
            buffer.baseAddress!.withMemoryRebound(to: UnsafePointer<CChar>?.self, capacity: buffer.count) { mpv_command(mpv, $0) }
        }
        args.forEach { free($0) }
        try? await Task.sleep(for: .milliseconds(1500))
        let hits = watch.isEmpty ? [] : watcher.stop()
        let handle = Handle(mpv: mpv)
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            DispatchQueue.global().async { mpv_terminate_destroy(handle.mpv); done.resume() }
        }
        return hits
    }

    struct Handle: @unchecked Sendable { let mpv: OpaquePointer }

    // MARK: Judge

    func judge() throws {
        writer.drain()
        let pngs = Array(Set(presentations.map(\.png) + shots.map(\.png).filter { !$0.isEmpty })).sorted()
        var markers: [String: (track: Int, ordinal: Int)] = [:]
        var verifierLog: [String] = []
        for chunk in stride(from: 0, to: pngs.count, by: 200).map({ Array(pngs[$0..<min($0 + 200, pngs.count)]) }) {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: verifier)
            process.arguments = ["read"] + chunk.map { evidence.appendingPathComponent($0).path }
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = pipe
            try process.run()
            let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            process.waitUntilExit()
            for line in output.split(separator: "\n") {
                verifierLog.append(String(line))
                let fields = line.split(separator: "\t").map(String.init)
                guard fields.count >= 5, let track = fields[3].split(separator: "=").last.flatMap({ Int($0) }),
                      let ordinal = fields[4].split(separator: "=").last.flatMap({ Int($0) }) else { continue }
                let relative = fields[0].replacingOccurrences(of: evidence.path + "/", with: "")
                markers[relative] = (track, ordinal)
            }
        }
        try verifierLog.joined(separator: "\n").write(to: evidence.appendingPathComponent("verifier.txt"), atomically: true, encoding: .utf8)

        var audited = 0, keyed = 0, pendingKeyed = 0, keyedPlaying = 0, wrong = 0, noPicture = 0, tieRefusals = 0
        var playingOrdinals: [String: Set<Int>] = [:]
        var table = ["case\taction\tseq\treported key\tmarker\tframe_id\ttag\ttag_pts\tcore\tverdict"]
        for row in presentations {
            audited += 1
            let marker = markers[row.png]
            let fx = fixture(row.fixture)
            var verdict = "ok"
            if !row.hasPicture {
                noPicture += 1
                if marker != nil { verdict = "FAIL marker on a no-picture surface" }
            } else if let marker {
                let owner = manifest.markerOwner[marker.track]
                let track = fx.track
                if owner?.fixture != fx.id || owner?.stream != track.index {
                    verdict = "FAIL surface shows marker track \(marker.track) (not the verified stream)"
                } else if marker.ordinal >= track.pts.count {
                    verdict = "FAIL marker ordinal \(marker.ordinal) outside the manifest"
                } else if let key = row.key {
                    let expectedPTS = track.pts[marker.ordinal]
                    if key.generation != row.generation || key.streamIndex != track.index || key.timeBase != track.timeBase
                        || key.pts != expectedPTS || (key.ordinal != nil && key.ordinal != marker.ordinal) {
                        verdict = "FAIL wrong key"
                        wrong += 1
                    } else {
                        keyed += 1
                        if key.ordinal == nil { pendingKeyed += 1 }
                        if !row.paused {
                            keyedPlaying += 1
                            playingOrdinals[row.caseName, default: []].insert(marker.ordinal)
                        }
                    }
                } else if let reason = row.reason, reason.hasPrefix("equal-PTS tie"),
                          track.pts.filter({ $0 == track.pts[marker.ordinal] }).count > 1 {
                    tieRefusals += 1
                    verdict = "refused (equal-PTS tie, correct)"
                } else {
                    verdict = "FAIL unresolved: \(row.reason ?? "?")"
                }
            } else {
                verdict = "FAIL surface marker unreadable (wrong orientation, blank or torn picture)"
            }
            if verdict.hasPrefix("FAIL") { fail("\(row.caseName) #\(row.sequence) [\(row.action)]: \(verdict) — key \(row.key.map(\.description) ?? "nil")") }
            table.append([row.caseName, row.action, String(row.sequence), row.key.map(\.description) ?? "nil (\(row.reason ?? ""))",
                          marker.map { "track \($0.track) #\($0.ordinal)" } ?? "unreadable", String(row.frameID), row.flags,
                          String(format: "%.6f", row.tagPTS), row.paused ? "paused" : "PLAYING", verdict].joined(separator: "\t"))
        }
        try table.joined(separator: "\n").write(to: evidence.appendingPathComponent("presentations.tsv"), atomically: true, encoding: .utf8)

        var shotTable = ["case\tshot\tseq\treported key\tmarker\twant\tclock key (control)\tverdict"]
        var controls = 0, discriminating = 0
        for shot in shots {
            let marker = markers[shot.png]
            var verdict = "ok"
            if shot.expectNoPicture {
                if shot.key != nil || marker != nil { verdict = "FAIL expected no picture" }
            } else if let want = shot.want {
                if shot.key?.ordinal != want { verdict = "FAIL reported \(shot.key?.ordinal.map(String.init) ?? "nil"), want #\(want)" }
                else if marker?.ordinal != want { verdict = "FAIL surface shows \(marker.map { "#\($0.ordinal)" } ?? "unreadable"), want #\(want)" }
            } else if shot.wantPending {
                if shot.key == nil || shot.key?.ordinal != nil { verdict = "FAIL want a pending key, got \(shot.key.map(\.description) ?? "nil")" }
            }
            if let key = shot.key, let marker, key.ordinal != nil, key.ordinal != marker.ordinal {
                verdict = "FAIL key #\(key.ordinal!) vs surface #\(marker.ordinal)"
            }
            if let clock = shot.clockKey?.ordinal, let shown = shot.key?.ordinal {
                controls += 1
                if clock != shown { discriminating += 1 }
            }
            if verdict.hasPrefix("FAIL") { fail("\(shot.caseName)/\(shot.id): \(verdict)") }
            shotTable.append([shot.caseName, shot.id, String(shot.presentation), shot.key.map(\.description) ?? "nil (\(shot.reason ?? ""))",
                              marker.map { "track \($0.track) #\($0.ordinal)" } ?? "unreadable",
                              shot.want.map { "#\($0)" } ?? (shot.wantPending ? "pending" : "-"),
                              shot.clockKey.map(\.description) ?? "-", verdict].joined(separator: "\t"))
        }
        try shotTable.joined(separator: "\n").write(to: evidence.appendingPathComponent("shots.tsv"), atomically: true, encoding: .utf8)

        for name in ["A-playback", "SILENT-playback", "F28-playback"] where presentations.contains(where: { $0.caseName == name }) {
            let count = playingOrdinals[name]?.count ?? 0
            check(count >= 10, "\(name): only \(count) distinct ordinals audited while playing (want >= 10)")
        }

        // Colour patches of the oriented surface (informational unless orientation fails above).
        let oriented = shots.first { $0.caseName == "ORIENTED" && $0.id == "O01-first" }
        if let oriented {
            let source = try String(contentsOf: run.appendingPathComponent("verify/patches-expect.tsv"), encoding: .utf8)
            let rows = source.split(separator: "\n").filter { $0.contains("decoded/ORIENTED-mkv/stream0/0000.png") }
                .map { line -> String in
                    var fields = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
                    fields[0] = evidence.appendingPathComponent(oriented.png).path
                    fields[1] = "ORIENTED player surface #0"
                    return fields.joined(separator: "\t")
                }
            let tsv = evidence.appendingPathComponent("oriented-patches.tsv")
            try rows.joined(separator: "\n").write(to: tsv, atomically: true, encoding: .utf8)
            let process = Process()
            process.executableURL = URL(fileURLWithPath: verifier)
            process.arguments = ["patches-expect", tsv.path]
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = pipe
            try process.run()
            let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            process.waitUntilExit()
            try output.write(to: evidence.appendingPathComponent("oriented-patches.txt"), atomically: true, encoding: .utf8)
            findings.append("ORIENTED colour patches on the player surface: \(process.terminationStatus == 0 ? "all within tolerance" : "outside tolerance (informational; see oriented-patches.txt)")")
        }

        let summary = [
            "presentations audited: \(audited) (keyed \(keyed), of which pending-ordinal \(pendingKeyed); keyed while playing \(keyedPlaying); no picture \(noPicture); equal-PTS refusals \(tieRefusals))",
            "WRONG KEYS: \(wrong)",
            "shots judged: \(shots.count); clock-key controls: \(controls), differing from the drawn key: \(discriminating)",
            "distinct ordinals keyed while playing: " + playingOrdinals.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value.count)" }.joined(separator: ", "),
        ]
        for line in summary { print(line) }
        findings.insert(contentsOf: summary, at: 0)
    }

    func writeEvidence() throws {
        try latency.joined(separator: "\n").write(to: evidence.appendingPathComponent("latency.tsv"), atomically: true, encoding: .utf8)
        try logs.joined(separator: "\n").write(to: evidence.appendingPathComponent("player.log"), atomically: true, encoding: .utf8)
        let lines = findings + ["", "notes:"] + notes + ["", "failures: \(failures.count)"] + failures
        try lines.joined(separator: "\n").write(to: evidence.appendingPathComponent("summary.txt"), atomically: true, encoding: .utf8)
    }
}

extension MKVPlaybackController {
    /// Test helper: a key of this controller's own generation would be needed; this one is built
    /// from another index on purpose (stale key).
    func seek(ordinal: Int, in index: MediaFrameIndex) {
        seek(to: index.frames[ordinal])
    }
}

// MARK: - Entry

@main
struct MKVPlaybackTests {
    @MainActor
    static func main() async {
        let arguments = CommandLine.arguments
        guard arguments.count >= 3 else {
            print("usage: MKVPlaybackTests FIXTURES_RUN EVIDENCE_DIR")
            exit(2)
        }
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)
        let run = URL(fileURLWithPath: arguments[1])
        let evidence = URL(fileURLWithPath: arguments[2])
        do {
            try FileManager.default.createDirectory(at: evidence, withIntermediateDirectories: true)
            let harness = try Harness(run: run, evidence: evidence)
            let originals = harness.manifest.fixtures.values.map(\.path).sorted()
            let before = originals.map(sha256)
            let only = ProcessInfo.processInfo.environment["MKV_PLAYBACK_CASES"].map { Set($0.split(separator: ",").map(String.init)) }
            let cases: [(String, () async throws -> Void)] = [
                ("trackmatch", harness.caseTrackMatch), ("a", harness.caseFixtureAPaused), ("b", harness.caseFixtureB), ("playback", harness.casePlayback),
                ("orientation", harness.caseOrientationAndTies), ("latency", harness.caseLatency), ("timing", harness.caseTiming), ("pacing", harness.casePacing),
                ("lifecycle", harness.caseLifecycle), ("isolation", harness.caseIsolation),
            ]
            for (name, body) in cases where only?.contains(name) ?? true {
                print("== case \(name)")
                do { try await body() } catch { harness.fail("case \(name) threw: \(error)") }
            }
            try harness.judge()
            let after = originals.map(sha256)
            harness.check(before == after, "fixture originals changed during the run")
            harness.findings.append("fixture originals unchanged (SHA-256): \(before == after)")
            try harness.writeEvidence()
            print("evidence: \(evidence.path)")
            print(harness.failures.isEmpty ? "PASS mkv playback: 0 failures" : "FAIL mkv playback: \(harness.failures.count) failure(s)")
            exit(harness.failures.isEmpty ? 0 : 1)
        } catch {
            print("FAIL \(error)")
            exit(1)
        }
    }
}
