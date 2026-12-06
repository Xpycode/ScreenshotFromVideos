import Foundation
import AVFoundation
import CoreGraphics

// Controlled I/O enters the production run method, including request generation,
// preflight and destination construction. Real AVFoundation recovery/performance
// and visual burn-in are external acceptance; this suite does not claim those.
enum WebPEncoder {
    static func encode(_ image: CGImage, to url: URL, quality: Double, lossless: Bool) throws {
        fatalError("WebP must not run in this harness")
    }
}
enum ProbeError: Error { case decode, write }

// Handshake for cancellation while the decoder is actually suspended. No sleeps
// or timing assumptions: the test cancels only after image(at:) enters the gate.
final class DecodeGate: @unchecked Sendable {
    private let lock = NSLock()
    private var started = false
    private var observer: CheckedContinuation<Void, Never>?
    private var decoder: CheckedContinuation<Void, Never>?
    func waitUntilStarted() async {
        await withCheckedContinuation { continuation in
            let ready = lock.withLock {
                if started { return true }
                observer = continuation
                return false
            }
            if ready { continuation.resume() }
        }
    }
    func suspend() async {
        await withCheckedContinuation { continuation in
            let ready = lock.withLock {
                started = true
                decoder = continuation
                let ready = observer
                observer = nil
                return ready
            }
            ready?.resume()
        }
    }
    func release() {
        let waiting = lock.withLock {
            let waiting = decoder
            decoder = nil
            return waiting
        }
        waiting?.resume()
    }
}

final class Probe: @unchecked Sendable {
    var factories = 0
    var calls: [(Int, Double)] = []
    var writes: [String] = []
    var labels: [String] = []
    var expansions: [String] = []
    var configs: [CMTime] = []
    var progress: [ExtractionPipeline.Progress] = []
    let gate = DecodeGate()
    var shouldSuspend: (Int, Double) -> Bool = { _, _ in false }
    var onDecode: (Int, Double) throws -> Void = { _, _ in }
    var onFactory: (Int) -> Void = { _ in }
    var onWrite: (String) throws -> Void = { _ in }
    var onOverlay: () -> Void = {}
    var onProgress: () -> Void = {}
    var expand: ((Int) -> String)?
    private let lock = NSLock()
    private var cancelledIDs: [Int] = []
    var cancellations: [Int] { lock.withLock { cancelledIDs } }
    func cancelled(_ id: Int) { lock.withLock { cancelledIDs.append(id) } }
    let image: CGImage = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8,
                                  bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!.makeImage()!

    final class Decoder: ExtractionPipeline.Decoder, @unchecked Sendable {
        let probe: Probe
        let id: Int
        init(_ probe: Probe, _ id: Int) { self.probe = probe; self.id = id }
        func image(at time: CMTime) async throws -> CGImage {
            let seconds = CMTimeGetSeconds(time)
            probe.calls.append((id, seconds))
            try probe.onDecode(id, seconds)
            if probe.shouldSuspend(id, seconds) { await probe.gate.suspend() }
            // Every request intentionally resolves to the very same image/sample.
            return probe.image
        }
        func cancel() { probe.cancelled(id); probe.gate.release() }
    }

    func dependencies() -> ExtractionPipeline.Dependencies {
        var deps = ExtractionPipeline.Dependencies()
        deps.loadMetadata = { _ in VideoMetadata(duration: 10, width: 1, height: 1, nominalFrameRate: 30, minimumFrameDuration: nil, lastNominalFrame: nil) }
        deps.makeDecoder = { request in
            let id = self.factories
            self.factories += 1
            self.configs.append(request.tolerance)
            self.onFactory(id)
            return Decoder(self, id)
        }
        let productionExpand = deps.expandName
        deps.expandName = { request, ordinal, time, fps in
            let name = self.expand?(ordinal) ?? productionExpand(request, ordinal, time, fps)
            self.expansions.append(name)
            return name
        }
        deps.overlay = { image, text, _ in
            self.labels.append(text)
            self.onOverlay()
            return image
        }
        deps.write = { _, url, _ in
            try self.onWrite(url.lastPathComponent)
            self.writes.append(url.lastPathComponent)
        }
        return deps
    }
}

@main
struct ExtractionPipelineTests {
    static func check(_ value: Bool, _ message: String) {
        guard value else { print("FAIL: \(message)"); exit(1) }
    }
    static func cancelSelf() { withUnsafeCurrentTask { $0!.cancel() } }
    static func run(_ probe: Probe, _ request: ExtractionRequest) async throws -> ExtractionPipeline.Outcome {
        try await ExtractionPipeline.run(request, dependencies: probe.dependencies()) {
            probe.progress.append($0)
            probe.onProgress()
        }
    }
    static func expectCancellation(_ probe: Probe, _ request: ExtractionRequest, _ label: String) async {
        let task = Task { try await run(probe, request) }
        do { _ = try await task.value; check(false, "\(label) returned success") }
        catch is CancellationError { }
        catch { check(false, "\(label) swallowed cancellation: \(error)") }
    }
    static func main() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("pipeline-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        var request = ExtractionRequest(sourceURL: root.appendingPathComponent("clip.mov"), outputFolder: root,
                                        mode: .timestamps([2, 0, 1].map { CMTime(seconds: $0, preferredTimescale: 600) }),
                                        overlay: OverlaySettings(enabled: true), numbering: NumberingSettings())
        request.numbering.templater.pattern = "{counter}_{seconds}_{timecode}"
        request.tolerance = CMTime(value: 1, timescale: 600)
        let recovery = Probe()
        recovery.onDecode = { id, time in if id == 0 && time == 1 { throw ProbeError.decode } }
        let recovered = try await run(recovery, request)
        check(recovered.written.count == 3 && recovered.failedCount == 0, "recoverable decode must retry and export all requests")
        check(recovery.factories == 2, "exactly one fresh retry generator")
        check(recovery.calls.map { $0.0 } == [0, 0, 1, 0], "normal generator reused only within job; retry generator isolated")
        check(recovery.calls.map { $0.1 } == [0, 1, 1, 2], "serial requested chronology across retry")
        check(recovery.configs.allSatisfy { $0 == request.tolerance }, "retry copied exact tolerance")
        check(recovery.writes == ["0001_00-00-000_00-00-00-00.png", "0002_00-01-000_00-00-01-00.png", "0003_00-02-000_00-00-02-00.png"], "ordinal names and milliseconds")
        check(recovery.labels == ["00:00:00:00", "00:00:01:00", "00:00:02:00"], "same actual sample retains all requested labels")
        check(recovery.progress.map(\.completed) == [1, 2, 3] && recovery.progress.allSatisfy { $0.total == 3 }, "exactly once terminal progress")
        check(recovered.total == recovered.written.count + recovered.failedCount && recovered.firstFailure == nil, "recovered totals")
        print("PASS: serial recovery, same sample, request labels/names, exact tolerance, progress")

        let permanent = Probe()
        permanent.onDecode = { _, time in if time == 1 { throw ProbeError.decode } }
        let partial = try await run(permanent, request)
        check(permanent.calls.count == 4 && permanent.factories == 2, "bounded permanent retry")
        check(partial.written.count == 2 && partial.failedCount == 1 && partial.total == 3 && partial.firstFailure != nil, "honest permanent failure totals")
        check(permanent.writes.last!.hasPrefix("0003_"), "failure leaves ordinal gap")
        check(permanent.progress.map(\.completed) == [1, 2, 3], "failed request counted once")
        let writeFailure = Probe()
        writeFailure.onWrite = { name in if name.hasPrefix("0002_") { throw ProbeError.write } }
        let writeOutcome = try await run(writeFailure, request)
        check(writeFailure.factories == 1 && writeFailure.calls.count == 3, "write failure never retried")
        check(writeOutcome.failedCount == 1 && writeOutcome.written.count == 2 && writeOutcome.total == 3, "write totals")
        check(writeFailure.progress.map(\.completed) == [1, 2, 3], "write failure progress once")
        print("PASS: permanent decode and write failures, bounded retries, ordinal gaps")

        let invalid = Probe()
        invalid.expand = { $0 == 2 ? "../bad" : "safe\($0)" }
        do { _ = try await run(invalid, request); check(false, "late invalid preflight accepted") }
        catch is FilenameValidationError { }
        check(invalid.factories == 0 && invalid.calls.isEmpty && invalid.writes.isEmpty, "late invalid name must precede all decoder/writer calls")
        let frozen = Probe()
        // Controlled calendar rollover without sleeps. The expansion seam yields
        // date/time tokens from preflight; decoding then changes the clock value.
        frozen.expand = { "2026-11-14_23-59-59_\($0)" }
        frozen.onDecode = { _, _ in frozen.expand = { "2026-11-15_00-00-00_\($0)" } }
        _ = try await run(frozen, request)
        check(frozen.expansions.count == 3 && frozen.writes == frozen.expansions.map { $0 + ".png" }, "preflight date/time expansions must be retained unchanged")
        check(frozen.writes.allSatisfy { $0.hasPrefix("2026-11-14_23-59-59_") }, "date rollover cannot rename requests")
        print("PASS: integrated late-invalid preflight and frozen date/time names")

        for retry in [false, true] {
            let during = Probe()
            during.onDecode = { id, time in
                if time == 1 {
                    if retry && id == 0 { throw ProbeError.decode }
                    cancelSelf()
                    throw ProbeError.decode // cancellation wins even over framework error
                }
            }
            await expectCancellation(during, request, retry ? "retry decode" : "normal decode")
            check(during.cancellations.contains(retry ? 1 : 0), "active generator cancellation delivered")
            check(during.writes.count == 1 && during.progress.count == 1, "already-written file retained; cancelled request uncounted")
            check(during.factories == (retry ? 2 : 1), "cancellation never retries")
        }
        for retry in [false, true] {
            let race = Probe()
            race.onDecode = { _, _ in throw ProbeError.decode }
            race.onFactory = { id in if id == (retry ? 1 : 0) { cancelSelf() } }
            await expectCancellation(race, request, "factory-registration race")
            check(race.cancellations.contains(retry ? 1 : 0), "already cancelled factory registers cancellation")
            check(race.calls.count == (retry ? 1 : 0) && race.writes.isEmpty, "cancelled created generator cannot decode")
        }
        for retry in [false, true] {
            let suspended = Probe()
            suspended.onDecode = { id, time in
                if retry && id == 0 && time == 1 { throw ProbeError.decode }
            }
            suspended.shouldSuspend = { id, time in time == 1 && id == (retry ? 1 : 0) }
            let task = Task { try await run(suspended, request) }
            await suspended.gate.waitUntilStarted()
            task.cancel()
            do { _ = try await task.value; check(false, "suspended decode returned success") }
            catch is CancellationError { }
            catch { check(false, "suspended decode wrong error") }
            check(suspended.cancellations == [retry ? 1 : 0], "suspended active decoder cancelled once")
            check(suspended.writes.count == 1 && suspended.progress.count == 1, "suspended cancellation retains earlier writes")
        }
        let finalDecode = Probe()
        finalDecode.onDecode = { _, time in if time == 2 { cancelSelf() } }
        await expectCancellation(finalDecode, request, "after final decode")
        check(finalDecode.writes.count == 2 && finalDecode.progress.count == 2, "cancel after final decode precedes write/progress")
        let beforeWrite = Probe()
        beforeWrite.onOverlay = { cancelSelf() }
        await expectCancellation(beforeWrite, request, "before write")
        check(beforeWrite.writes.isEmpty, "cancellation checked immediately before write")
        let finalProgress = Probe()
        finalProgress.onProgress = { if finalProgress.progress.count == 3 { cancelSelf() } }
        await expectCancellation(finalProgress, request, "final success boundary")
        check(finalProgress.writes.count == 3, "cancellation retains all completed writes")
        let explicit = Probe()
        explicit.onDecode = { _, _ in throw CancellationError() }
        await expectCancellation(explicit, request, "decoder CancellationError")
        check(explicit.factories == 1, "CancellationError cannot retry")
        let frameworkCancel = Probe()
        frameworkCancel.onDecode = { _, _ in throw NSError(domain: AVFoundationErrorDomain, code: AVError.operationCancelled.rawValue) }
        await expectCancellation(frameworkCancel, request, "framework cancellation")
        check(frameworkCancel.factories == 1, "AVFoundation cancellation cannot retry")
        print("PASS: normal/retry cancellation, registration races, final decode/write/success boundaries")
        print("PASS: ExtractionPipeline production loop suite")
    }
}
