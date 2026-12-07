//
//  IndexedClipViewModelTests.swift
//  Direct-MKV task 3.1, headless. The production view model, strip model, exact thumbnail
//  provider and file-type rules, driven by in-memory fakes of the MKV clip, player and reader
//  (no media stack, no window, no app startup). Copy goes to a private named pasteboard that
//  is released at the end, never the general one.
//
//  Covers: backend choice, open errors naming the file, rejected drops, first picture before the
//  index then exact ordinals, Q and Copy from the presented key (including during a pending
//  seek), Command-click keys, pending keys resolved by the index, truncation notice, player
//  failures, exact strip cells and every generation guard (open, index, progress, Copy, player
//  events) when another clip replaces this one.
//

import AppKit
import CoreMedia
import Foundation
import UniformTypeIdentifiers

// MARK: - Fakes

private let timeBase = MediaTimeBase(numerator: 1, denominator: 1000)!

/// Fixture A's picture times (ms): VFR, a 2 s hold on ordinal 12, ending at 2940.
private let fixtureAPTS: [Int64] = [0, 33, 67, 100, 117, 133, 167, 217, 267, 300, 333, 367, 400, 2400, 2433, 2467,
                                    2483, 2500, 2533, 2583, 2633, 2667, 2700, 2733, 2767, 2800, 2817, 2833, 2867, 2900]

/// A gate a fake awaits until the test opens it.
@MainActor
final class Gate {
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private(set) var isOpen = false

    func wait() async {
        if isOpen { return }
        await withCheckedContinuation { waiters.append($0) }
    }

    func open() {
        isOpen = true
        for waiter in waiters { waiter.resume() }
        waiters = []
    }
}

/// Encodes an ordinal in a 4x4 picture (red = ordinal, green = 200) so pasteboard pixels name it.
func markerImage(ordinal: Int) -> CGImage {
    let context = CGContext(data: nil, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 16,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.setFillColor(red: CGFloat(ordinal) / 255, green: 200 / 255, blue: 0, alpha: 1)
    context.fill(CGRect(x: 0, y: 0, width: 4, height: 4))
    return context.makeImage()!
}

/// Reads the marker back from an image (nil if it is not one).
func markerOrdinal(_ image: CGImage) -> Int? {
    var pixel = [UInt8](repeating: 0, count: 4)
    let context = CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
    guard abs(Int(pixel[1]) - 200) <= 2 else { return nil }
    return Int(pixel[0])
}

/// Reader fake: decodes the marker of the requested key's ordinal, optionally after a gate.
final class FakeFrameSource: FrameSource, @unchecked Sendable {
    let metadata: MediaMetadata
    let index: MediaFrameIndex
    nonisolated(unsafe) var decodeGate: Gate?
    nonisolated(unsafe) var decodes: [Int] = []
    nonisolated(unsafe) var closed = false
    /// Deliver results even after close, so only the view model's own guards stop them.
    nonisolated(unsafe) var ignoresClose = false

    init(metadata: MediaMetadata, index: MediaFrameIndex) {
        self.metadata = metadata
        self.index = index
    }

    func index(progress: @escaping @Sendable (Double) -> Void) async throws -> MediaFrameIndex { index }

    func image(for frame: MediaFrame, maxSize: CGSize?) async throws -> CGImage {
        if closed && !ignoresClose { throw MediaReadError.closed }
        guard frame.generation == index.generation else { throw MediaReadError.staleGeneration }
        guard let resolved = index.resolve(frame), let ordinal = resolved.ordinal else { throw MediaReadError.keyMismatch(frame) }
        if let gate = decodeGate { await gate.wait() }
        if closed && !ignoresClose { throw MediaReadError.closed }
        decodes.append(ordinal)
        return markerImage(ordinal: ordinal)
    }

    func images(for frames: [MediaFrame], maxSize: CGSize?) -> AsyncThrowingStream<DecodedMediaFrame, any Error> {
        AsyncThrowingStream { continuation in
            for frame in frames {
                guard let resolved = index.resolve(frame), let ordinal = resolved.ordinal else {
                    continuation.finish(throwing: MediaReadError.keyMismatch(frame))
                    return
                }
                decodes.append(ordinal)
                continuation.yield(DecodedMediaFrame(frame: resolved, image: markerImage(ordinal: ordinal)))
            }
            continuation.finish()
        }
    }

    func close() { closed = true }
}

@MainActor
final class FakePlayer: IndexedPlaybackController {
    let generation: UUID
    let view = NSView()
    var status: PlaybackStatus = .ready
    var presentedFrame: MediaFrame?
    var currentTime: CMTime = .zero
    var duration: CMTime = .zero
    var rate: Float = 0
    var isSeeking = false
    var pendingSeekTime: CMTime?
    private(set) var receivedIndex: MediaFrameIndex?
    private(set) var closed = false
    private var continuations: [AsyncStream<PlaybackEvent>.Continuation] = []

    init(generation: UUID) { self.generation = generation }

    func setFrameIndex(_ index: MediaFrameIndex) {
        guard !closed else { return }
        receivedIndex = index
    }
    func play() { rate = 1 }
    func pause() { rate = 0 }
    func setRate(_ rate: Float) -> Bool { self.rate = rate; return rate >= 0 }
    func seek(to time: CMTime) {}
    func seek(to frame: MediaFrame) {}
    func step(by delta: Int) {}

    func events() -> AsyncStream<PlaybackEvent> {
        let (stream, continuation) = AsyncStream<PlaybackEvent>.makeStream()
        continuation.yield(.status(status))
        continuation.yield(.presented(presentedFrame))
        if closed { continuation.finish() } else { continuations.append(continuation) }
        return stream
    }

    /// Publishes an event even after close (a misbehaving late callback), to prove the guard.
    func emit(_ event: PlaybackEvent) {
        for continuation in continuations { continuation.yield(event) }
    }

    func close() {
        closed = true
        // Deliberately keep the streams open: the view model must not rely on them ending.
    }
}

final class FakeClip: IndexedMediaClip, @unchecked Sendable {
    let url: URL
    let generation: UUID
    let metadata: MediaMetadata
    let index: MediaFrameIndex
    nonisolated(unsafe) var indexGate: Gate?
    nonisolated(unsafe) var progressValues: [Double] = [0.25, 0.5]
    nonisolated(unsafe) var truncation: String?
    nonisolated(unsafe) var indexed = false
    nonisolated(unsafe) var closed = false
    nonisolated(unsafe) var sources: [FakeFrameSource] = []
    nonisolated(unsafe) var player: FakePlayer?
    nonisolated(unsafe) var sourceGate: Gate?
    /// Handed to every reader made from now on (holds its decodes until opened).
    nonisolated(unsafe) var decodeGate: Gate?
    /// Late results: the index and readers keep answering after close (a misbehaving backend).
    nonisolated(unsafe) var ignoresClose = false

    init(url: URL, generation: UUID, pts: [Int64], end: Int64) {
        self.url = url
        self.generation = generation
        metadata = MediaMetadata(codecName: "h264", streamIndex: 0, timeBase: timeBase, displayWidth: 320,
                                 displayHeight: 240, duration: CMTime(value: end + 60, timescale: 1000),
                                 nominalFrameRate: 30, hasAudio: false)
        index = MediaFrameIndex(generation: generation, streamIndex: 0, timeBase: timeBase,
                                presentationTimestamps: pts, displayEnd: end)!
    }

    var truncationReason: String? { indexed ? truncation : nil }

    func frameIndex(progress: @escaping @Sendable (Double) -> Void) async throws -> MediaFrameIndex {
        for value in progressValues { progress(value) }
        if let gate = indexGate { await gate.wait() }
        if closed && !ignoresClose { throw MediaReadError.closed }
        indexed = true
        return index
    }

    func makeFrameSource() async throws -> any FrameSource {
        if let gate = sourceGate { await gate.wait() }
        if closed && !ignoresClose { throw MediaReadError.closed }
        let source = FakeFrameSource(metadata: metadata, index: index)
        source.decodeGate = decodeGate
        source.ignoresClose = ignoresClose
        sources.append(source)
        return source
    }

    @MainActor func makePlaybackController() throws -> any PlaybackController { try makeIndexedPlaybackController() }

    @MainActor func makeIndexedPlaybackController() throws -> any IndexedPlaybackController {
        let player = FakePlayer(generation: generation)
        self.player = player
        return player
    }

    func close() {
        closed = true
        for source in sources { source.close() }
    }
}

final class FakeBackend: MediaBackend, @unchecked Sendable {
    nonisolated(unsafe) var openGate: Gate?
    nonisolated(unsafe) var failure: (any Error)?
    nonisolated(unsafe) var clips: [FakeClip] = []
    nonisolated(unsafe) var pts: [Int64] = fixtureAPTS
    nonisolated(unsafe) var end: Int64 = 2940
    nonisolated(unsafe) var configure: ((FakeClip) -> Void)?

    func canOpen(_ url: URL) -> Bool { url.pathExtension.lowercased() == "mkv" }

    func open(_ url: URL, generation: UUID) async throws -> any MediaClip {
        if let gate = openGate { await gate.wait() }
        if let failure { throw failure }
        let clip = FakeClip(url: url, generation: generation, pts: pts, end: end)
        configure?(clip)
        clips.append(clip)
        return clip
    }
}

// MARK: - Harness

@MainActor
var failures = 0
@MainActor
var checks = 0

@MainActor
func expect(_ condition: Bool, _ label: String) {
    checks += 1
    if !condition {
        failures += 1
        print("FAIL \(label)")
    }
}

/// Lets main-actor tasks run until `condition` holds (or about 2 s pass).
@MainActor
func settle(_ label: String, until condition: () -> Bool) async {
    for _ in 0..<400 {
        if condition() { return }
        try? await Task.sleep(for: .milliseconds(5))
    }
    expect(condition(), "timed out: \(label)")
}

@MainActor
func drain() async {
    for _ in 0..<20 {
        await Task.yield()
        try? await Task.sleep(for: .milliseconds(2))
    }
}

@MainActor
func pasteboardOrdinal(_ pasteboard: NSPasteboard) -> Int? {
    guard let image = (pasteboard.readObjects(forClasses: [NSImage.self]) as? [NSImage])?.first,
          let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
    return markerOrdinal(cg)
}

@MainActor
@main struct IndexedClipViewModelTests {
    static func main() async {
        let domain = Bundle.main.bundleIdentifier ?? ProcessInfo.processInfo.processName
        guard domain.hasPrefix("IndexedClipViewModelTests-") else {
            print("FAIL use run-indexed-clip-view-model-tests.sh (private defaults domain)")
            exit(2)
        }
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("com.lucesumbrarum.sfv-tests.\(UUID().uuidString)"))
        defer {
            pasteboard.releaseGlobally()
            UserDefaults.standard.removePersistentDomain(forName: domain)
        }
        await backendChoiceAndErrors(pasteboard)
        await openPlayCopyAndQueue(pasteboard)
        await staleCallbacks(pasteboard)
        await truncationAndPlayerFailure(pasteboard)
        await stripCells()
        await thumbnailProvider()
        fileTypes()
        print("\(failures == 0 ? "PASS" : "FAIL") indexed clip view model: \(checks) checks, \(failures) failures")
        exit(failures == 0 ? 0 : 1)
    }

    static func url(_ name: String) -> URL {
        URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("Prüfung clips/\(name)")
    }

    // MARK: Backend choice and open errors

    static func backendChoiceAndErrors(_ pasteboard: NSPasteboard) async {
        let backend = FakeBackend()
        let vm = ExtractionViewModel(indexedBackend: backend, pasteboard: pasteboard)
        expect(vm.opensAsIndexedClip(url("a.mkv")) && !vm.opensAsIndexedClip(url("a.mp4")),
               "MKV goes to the indexed backend, MP4 does not")

        // MP4 stays native: the indexed backend is not asked, and AVFoundation reports its own failure.
        await vm.load(url("missing – native.mp4"))
        expect(backend.clips.isEmpty, "native file never reaches the MKV backend")
        expect(vm.statusMessage.hasPrefix("Failed to load"), "native load failure keeps its 1.1 message: \(vm.statusMessage)")

        let cases: [(MediaOpenError, String)] = [
            (.unsupportedCodec("hevc"), "Couldn’t open “HEVC – unsupported.mkv”: Video encoded as hevc isn't supported yet."),
            (.audioOnly, "Couldn’t open “HEVC – unsupported.mkv”: The file contains only audio."),
            (.noVideoTrack, "Couldn’t open “HEVC – unsupported.mkv”: The file has no video track."),
            (.unreadable("the header is damaged"),
             "Couldn’t open “HEVC – unsupported.mkv”: The file can't be read: the header is damaged"),
        ]
        for (error, message) in cases {
            backend.failure = error
            await vm.load(url("HEVC – unsupported.mkv"))
            expect(vm.statusMessage == message && vm.lastError == message, "open error names file and reason: \(vm.statusMessage)")
            expect(vm.playback == nil && vm.indexedClip == nil && vm.sourceURL == nil, "failed open leaves nothing loaded")
        }

        // A good clip opens after a failure.
        backend.failure = nil
        await vm.load(url("Fixture A – VFR hold.mkv"))
        expect(vm.playback != nil && vm.indexedClip != nil && vm.statusMessage.isEmpty, "next clip opens after a failure")

        // Rejected drop: message names the file; the loaded clip stays.
        vm.reportUnsupportedFiles([url("notes.txt"), url("song.mp3")])
        expect(vm.statusMessage == "“notes.txt” (and 1 more) isn’t a video file Stills From Video can open.",
               "rejected drop is reported: \(vm.statusMessage)")
        expect(vm.playback != nil, "rejected drop keeps the loaded clip")
        vm.clear()
        expect(backend.clips.last?.closed == true, "clear closes the clip")
    }

    // MARK: Open, play, Q, Command-click, Copy

    static func openPlayCopyAndQueue(_ pasteboard: NSPasteboard) async {
        let backend = FakeBackend()
        let gate = Gate()
        backend.configure = { clip in clip.indexGate = gate }
        let vm = ExtractionViewModel(indexedBackend: backend, pasteboard: pasteboard)
        vm.tab = .manual
        await vm.load(url("Fixture A – VFR hold.mkv"))
        guard let clip = backend.clips.last, let player = clip.player else {
            expect(false, "clip and player made")
            return
        }
        let generation = vm.clipGeneration
        expect(vm.playback === player, "the view model hosts the clip's player")
        expect(vm.metadata?.width == 320 && vm.metadata?.height == 240, "display size from the clip")
        await settle("progress published") { vm.indexedScanProgress == 0.5 }
        expect(vm.indexedFrameIndex == nil && player.receivedIndex == nil, "first picture shows before the index finishes")

        // Before the index: Q queues the pending key the player shows.
        player.presentedFrame = MediaFrame(generation: generation, streamIndex: 0, ordinal: nil, pts: 2433, timeBase: timeBase)
        vm.captureCurrentFrame()
        expect(vm.manualCaptures.count == 1 && vm.manualCaptures[0].frame?.ordinal == nil,
               "Q before the index queues the pending presented key")

        gate.open()
        await settle("index delivered") { vm.indexedFrameIndex != nil }
        expect(player.receivedIndex?.count == 30, "the player gets the one scanned index")
        expect(vm.indexedScanProgress == nil, "progress clears when the index arrives")
        expect(vm.metadata?.duration == 2.94, "duration becomes the index's display end")
        expect(vm.manualCaptures.first?.frame?.ordinal == 14, "the pending capture resolves to its ordinal (14)")
        guard let index = vm.indexedFrameIndex else { return }

        // Q uses the presented key, not the clock or a pending seek target.
        player.presentedFrame = index.frames[12]
        player.currentTime = CMTime(value: 2399, timescale: 1000)
        player.pendingSeekTime = index.frames[20].presentationTime
        player.isSeeking = true
        vm.captureCurrentFrame()
        expect(vm.manualCaptures.contains { $0.frame == index.frames[12] && $0.time == index.frames[12].presentationTime },
               "Q queues the presented picture (#12) during a pending seek")
        vm.captureCurrentFrame()
        expect(vm.manualCaptures.count == 2, "Q on the same picture does not queue it twice")

        // Command-click queues the cell's own key; stale keys are ignored.
        vm.captureFrame(index.frames[3])
        vm.captureFrame(index.frames[4])
        expect(vm.manualCaptures.map { $0.frame?.ordinal } == [3, 4, 12, 14], "Command-click keys queue in order: \(vm.manualCaptures.map { $0.frame?.ordinal })")
        let stale = MediaFrame(generation: UUID(), streamIndex: 0, ordinal: 5, pts: 133, timeBase: timeBase)!
        vm.captureFrame(stale)
        expect(vm.manualCaptures.count == 4, "a key from another clip is ignored")
        expect(vm.manualTimes == [3, 4, 12, 14].map { index.frames[$0].presentationTime },
               "export still reads the exact times of the queued keys")

        // Copy: the presented key's pixels, while a seek to #20 is pending.
        pasteboard.clearContents()
        vm.copyCurrentFrameToClipboard()
        await settle("copy written") { pasteboardOrdinal(pasteboard) != nil }
        expect(pasteboardOrdinal(pasteboard) == 12, "Copy during a pending seek writes the presented picture #12")
        expect(clip.sources.count == 1 && clip.sources[0].decodes == [12], "Copy reads exactly one key with its own reader")

        player.presentedFrame = index.frames[29]
        player.isSeeking = false
        player.pendingSeekTime = nil
        vm.copyCurrentFrameToClipboard()
        await settle("copy last") { pasteboardOrdinal(pasteboard) == 29 }
        expect(clip.sources.count == 1, "Copy reuses the clip's Copy reader")

        // Ranges for MKV reuse the clip's index (no AVFoundation attempt): one source frame per picture.
        vm.tab = .ranges
        expect(vm.indexError == nil && !vm.isIndexing, "ranges for MKV report no error once the index exists")
        expect(vm.sourceFrameIndex?.frames.map(\.ordinal) == Array(0..<index.count)
               && vm.sourceFrameIndex?.frames.map(\.presentationTime) == index.frames.map(\.presentationTime),
               "ranges for MKV list the clip's pictures by ordinal and exact time")
        vm.clear()
    }

    // MARK: Generation guards

    static func staleCallbacks(_ pasteboard: NSPasteboard) async {
        let backend = FakeBackend()
        let vm = ExtractionViewModel(indexedBackend: backend, pasteboard: pasteboard)

        // 1. An open that finishes after the user moved on is closed and never adopted.
        let openGate = Gate()
        backend.openGate = openGate
        let slow = Task { await vm.load(url("slow.mkv")) }
        await drain()
        vm.clear()
        backend.openGate = nil
        let staleGate = Gate()
        backend.configure = { clip in clip.indexGate = staleGate }
        openGate.open()
        await slow.value
        expect(vm.playback == nil && vm.indexedClip == nil, "a late open does not load into the cleared app")
        expect(backend.clips.allSatisfy { $0.closed }, "a late open is closed")

        // 2. Clip A's index, progress, player events and Copy finish after clip B loaded.
        backend.clips = []
        let gateA = Gate()
        backend.configure = { clip in
            clip.indexGate = gateA
            clip.progressValues = []
            clip.ignoresClose = true
        }
        await vm.load(url("A.mkv"))
        guard let clipA = backend.clips.last, let playerA = clipA.player else { return expect(false, "clip A") }
        playerA.presentedFrame = MediaFrame(generation: clipA.generation, streamIndex: 0, ordinal: nil, pts: 0, timeBase: timeBase)
        let decodeGate = Gate()
        clipA.decodeGate = decodeGate
        pasteboard.clearContents()
        pasteboard.setString("untouched", forType: .string)
        // Copy waits for A's index; open it after B loads so A's decode can run late.
        vm.copyCurrentFrameToClipboard()
        await drain()

        let gateB = Gate()
        backend.configure = { clip in
            clip.indexGate = gateB
            clip.progressValues = [0.3]
        }
        await vm.load(url("B.mkv"))
        guard let clipB = backend.clips.last, let playerB = clipB.player, clipB !== clipA else { return expect(false, "clip B") }
        await settle("B progress") { vm.indexedScanProgress == 0.3 }
        expect(playerA.closed && clipA.closed, "loading B closes A's player and clip")

        // A's late results.
        gateA.open()
        decodeGate.open()
        playerA.emit(.status(.failed("late failure from A")))
        await drain()
        expect(playerA.receivedIndex == nil, "A's late index never reaches A's closed player")
        expect(vm.indexedFrameIndex == nil && vm.indexedScanProgress == 0.3, "A's late index and progress leave B's state alone")
        expect(pasteboard.string(forType: .string) == "untouched" && pasteboardOrdinal(pasteboard) == nil,
               "A's late Copy never writes the clipboard")
        expect(!vm.statusMessage.contains("late failure"), "A's late player failure is ignored: \(vm.statusMessage)")
        expect(vm.playback === playerB, "B stays loaded")

        // A stale strip key cannot be queued into B.
        let keyA = clipA.index.frames[3]
        vm.tab = .manual
        vm.captureFrame(keyA)
        expect(vm.manualCaptures.isEmpty, "A's thumbnail key is refused by B")

        gateB.open()
        await settle("B index") { vm.indexedFrameIndex != nil }
        expect(vm.indexedFrameIndex?.generation == clipB.generation && playerB.receivedIndex != nil, "B's own index lands")

        // 3. Alternate to a native clip while B's Copy is pending: B's Copy is dropped.
        guard let indexB = vm.indexedFrameIndex else { return }
        playerB.presentedFrame = indexB.frames[7]
        let copyGate = Gate()
        clipB.decodeGate = copyGate
        clipB.ignoresClose = true
        vm.copyCurrentFrameToClipboard()
        await settle("B copy reader") { !clipB.sources.isEmpty }
        await drain()
        pasteboard.clearContents()
        pasteboard.setString("native", forType: .string)
        await vm.load(url("missing – alternate.mp4"))
        copyGate.open()
        await drain()
        expect(pasteboard.string(forType: .string) == "native", "B's pending Copy does not land after switching to MP4")
        expect(vm.indexedClip == nil && clipB.closed, "switching to MP4 closes the MKV clip")
        vm.clear()
    }

    // MARK: Truncation and player failure

    static func truncationAndPlayerFailure(_ pasteboard: NSPasteboard) async {
        let backend = FakeBackend()
        backend.pts = Array(0..<21).map { Int64($0) * 40 }
        backend.end = 840
        backend.configure = { clip in clip.truncation = "the file's data ends at 0.840 s, before its declared end at 2.000 s" }
        let vm = ExtractionViewModel(indexedBackend: backend, pasteboard: pasteboard)
        await vm.load(url("Corrupt – truncated mid-stream.mkv"))
        await settle("truncated index") { vm.indexedFrameIndex != nil }
        expect(vm.clipNotice == "Cut short: the file's data ends at 0.840 s, before its declared end at 2.000 s. Showing the 21 readable pictures.",
               "truncation is shown: \(vm.clipNotice ?? "nil")")
        expect(vm.metadata?.duration == 0.84, "a cut-short clip ends at its last readable picture")

        guard let player = backend.clips.last?.player else { return }
        player.emit(.status(.failed("Playback failed: invalid data")))
        await settle("failure shown") { !vm.statusMessage.isEmpty }
        expect(vm.statusMessage == "“Corrupt – truncated mid-stream.mkv”: Playback failed: invalid data",
               "player failure names the file: \(vm.statusMessage)")
        vm.clear()
        expect(vm.clipNotice == nil, "unload clears the notice")
    }

    // MARK: Strip

    static func stripCells() async {
        let generation = UUID()
        let index = MediaFrameIndex(generation: generation, streamIndex: 0, timeBase: timeBase,
                                    presentationTimestamps: fixtureAPTS, displayEnd: 2940)!
        let rate = StripModel.averagePictureRate(of: index)
        expect(rate.map { abs($0 - Float(30.0 / 2.94)) < 0.001 } == true, "average picture rate")
        let provider = ExactThumbnailProvider { throw MediaReadError.closed }
        let model = StripModel(duration: index.clipEnd.seconds, nominalFPS: rate ?? 30,
                               cache: ThumbnailCache(totalCostLimit: 1 << 20), provider: provider,
                               frameIndex: index, followsPresentedFrame: true)
        model.setZoom(12)
        expect(model.framesPerThumbnail == 1 && model.thumbnailCount == 30, "max zoom: one cell per picture (30)")
        let times = model.allTimes
        var exact = true
        for i in 0..<30 {
            let request = model.thumbnailRequest(atCell: i, time: times[i])
            exact = exact && request.frame == index.frames[i] && request.time == index.frames[i].presentationTime
            exact = exact && model.activeCell(for: index.frames[i]) == i
            exact = exact && request.key(widthBucket: 60) == ThumbKey(frame: index.frames[i], widthBucket: 60)
        }
        expect(exact, "every cell is keyed by its picture's ordinal and the outline finds it")
        expect(model.activeThumbnail(at: CMTime(value: 1400, timescale: 1000)) == 12, "the hold maps to #12's cell")
        expect(model.thumbnailRequests(in: 0...model.duration).count == 30, "render demand covers every picture")
        expect(model.frameNumber(for: index.frames[17]) == 17, "frame counter shows the ordinal")
        let pending = MediaFrame(generation: generation, streamIndex: 0, ordinal: nil, pts: 2500, timeBase: timeBase)
        expect(model.frameNumber(for: pending) == 17, "a pending key resolves for the counter")
        expect(model.frameNumber(for: nil) == nil, "no key, no number")
        expect(model.playheadTimecode(at: index.frames[13].presentationTime) == "00:02.400", "exact source time readout")
        let foreign = MediaFrame(generation: UUID(), streamIndex: 0, ordinal: 2, pts: 67, timeBase: timeBase)!
        expect(model.activeCell(for: foreign) == nil, "a key from another clip has no cell")

        model.setZoom(1)
        expect(model.framesPerThumbnail > 1, "coarse zoom samples time")
        let coarse = model.thumbnailRequest(for: CMTime(value: 2, timescale: 3))
        expect(coarse.frame == index.frames[12], "a coarse cell names the picture held at its time")

        // Equal PTS: two pictures at 160 ms keep separate cells and keys.
        let eq = MediaFrameIndex(generation: generation, streamIndex: 0, timeBase: timeBase,
                                 presentationTimestamps: [0, 40, 80, 120, 160, 160, 200, 240], displayEnd: 280)!
        let eqModel = StripModel(duration: eq.clipEnd.seconds, nominalFPS: StripModel.averagePictureRate(of: eq) ?? 30,
                                 cache: ThumbnailCache(totalCostLimit: 1 << 20), provider: provider, frameIndex: eq)
        eqModel.setZoom(12)
        let eqTimes = eqModel.allTimes
        expect(eqModel.thumbnailRequest(atCell: 4, time: eqTimes[4]).frame?.ordinal == 4
               && eqModel.thumbnailRequest(atCell: 5, time: eqTimes[5]).frame?.ordinal == 5,
               "equal-PTS pictures keep their own cells (4 and 5)")

        // Before the index: no keys, no decodes.
        let early = StripModel(duration: 2.94, nominalFPS: 30, cache: ThumbnailCache(totalCostLimit: 1 << 20),
                               provider: provider, followsPresentedFrame: true)
        expect(early.thumbnailRequests(in: 0...2.94).allSatisfy { $0.frame == nil }, "cells have no key before the index")
        expect(early.playheadTimecode(at: CMTime(value: 2433, timescale: 1000)) == "00:02.433", "MKV time readout before the index")
    }

    static func thumbnailProvider() async {
        let generation = UUID()
        let index = MediaFrameIndex(generation: generation, streamIndex: 0, timeBase: timeBase,
                                    presentationTimestamps: fixtureAPTS, displayEnd: 2940)!
        let meta = MediaMetadata(codecName: "h264", streamIndex: 0, timeBase: timeBase, displayWidth: 320, displayHeight: 240,
                                 duration: nil, nominalFrameRate: nil, hasAudio: false)
        let source = FakeFrameSource(metadata: meta, index: index)
        let provider = ExactThumbnailProvider { source }
        let requests = [
            ThumbnailRequest(time: CMTime(value: 1000, timescale: 1000), frame: index.frames[12]),
            ThumbnailRequest(time: CMTime(value: 2000, timescale: 1000), frame: index.frames[12]),
            ThumbnailRequest(time: index.frames[2].presentationTime, frame: index.frames[2]),
            ThumbnailRequest(time: CMTime(value: 5, timescale: 1000)),
        ]
        var answered: [(ThumbnailRequest, Int?)] = []
        for await (request, image) in provider.thumbnails(for: requests, targetWidth: 60, tolerance: .zero) {
            answered.append((request, markerOrdinal(image)))
        }
        expect(source.decodes == [2, 12], "one in-order decode per picture: \(source.decodes)")
        expect(answered.count == 3 && answered.allSatisfy { $0.0.frame?.ordinal == $0.1 },
               "each cell gets its own picture; the keyless cell is skipped")
    }

    // MARK: File types

    static func fileTypes() {
        expect(VideoFileTypes.matroska.identifier == "org.matroska.mkv" && VideoFileTypes.matroska.conforms(to: .movie),
               "the app's Matroska type is a movie")
        expect(VideoFileTypes.isOpenable(url("Fixture A – VFR hold.MKV"), contentType: nil), "MKV by extension, any case")
        expect(VideoFileTypes.isOpenable(url("clip.mp4"), contentType: .mpeg4Movie), "MP4 by type")
        expect(!VideoFileTypes.isOpenable(url("notes.txt"), contentType: .plainText), "text is rejected")
        expect(!VideoFileTypes.isOpenable(url("song.mp3"), contentType: .mp3), "audio files are rejected")
        expect(VideoFileTypes.pickable.contains(VideoFileTypes.matroska) && VideoFileTypes.pickable.contains(.movie),
               "the picker offers movies and MKV")
    }
}
