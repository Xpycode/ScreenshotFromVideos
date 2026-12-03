import AVFoundation
import ImageIO
import Observation

@MainActor
@main struct RangeViewModelTests {
    static func main() async {
        do { try await run() }
        catch {
            FileHandle.standardError.write(Data("FAIL \(error.localizedDescription)\n".utf8))
            exit(1)
        }
    }

    static func run() async throws {
        let domain = Bundle.main.bundleIdentifier ?? ProcessInfo.processInfo.processName
        let prefix = "RangeViewModelTests-"
        guard domain.hasPrefix(prefix), UUID(uuidString: String(domain.dropFirst(prefix.count))) != nil,
              CommandLine.arguments.count == 2 else {
            throw ExportCheckError("Use run-range-view-model-tests.sh to allocate a private defaults domain and output folder")
        }
        defer { UserDefaults.standard.removePersistentDomain(forName: domain) }
        let folder = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        guard let fixture = NumberedMovieFixture.all.first(where: { $0.name == "variable" }) else {
            throw ExportCheckError("Missing numbered variable-rate movie")
        }
        let url = try await fixture.write(in: folder)
        let vm = ExtractionViewModel()
        vm.setOutputFolder(folder)
        vm.tab = .interval
        await vm.load(url)
        try await checkLegacyModes(vm, fixture: fixture, folder: folder)
        try await checkRanges(vm)
        try await checkReplacement(vm, url: url, frameCount: fixture.times.count)
        try await checkSceneWorkflow(in: folder)
        try await checkDrainingWriter(vm, url: url, time: fixture.times[12])
        vm.clear()
        try checkExport(vm.player == nil && vm.sourceFrameIndex == nil, "Clear retained clip")
    }

    static func waitWhile(_ description: String, _ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(15))
        while condition() {
            try checkExport(ContinuousClock.now < deadline, "Timed out waiting for \(description)")
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    static func mark(_ endpoint: RangeEndpoint, at ordinal: Int, in vm: ExtractionViewModel) throws {
        guard let index = vm.sourceFrameIndex, index.frames.indices.contains(ordinal), let player = vm.player else {
            throw ExportCheckError(vm.indexError ?? "No indexed frame \(ordinal)")
        }
        vm.seekCoalescer.request(index.frames[ordinal].presentationTime, on: player)
        vm.markEndpoint(endpoint)
    }

    static func checkLegacyModes(_ vm: ExtractionViewModel, fixture: NumberedMovieFixture, folder: URL) async throws {
        try checkExport(vm.sourceFrameIndex == nil && !vm.isIndexing, "Interval eagerly indexed clip")
        vm.intervalUnit = .frames
        vm.intervalFrames = 5
        try checkExport(vm.canExport && vm.previewFrameCount > 0, "Legacy interval unavailable")
        vm.tab = .manual
        try checkExport(!vm.canExport, "Empty manual mode enabled")
        vm.captureFrame(at: fixture.times[12])
        try checkExport(vm.canExport && vm.previewFrameCount == 1, "Manual capture unreachable")
        vm.startExtraction()
        try await waitWhile("Manual export") { vm.isRunning }
        try checkExport(vm.lastExportedURLs.count == 1 &&
            vm.lastExportedURLs.first?.deletingLastPathComponent().standardizedFileURL == folder.standardizedFileURL,
            "Manual export failed: " + vm.statusMessage)
        print("PASS Interval count and Manual export through the view model")
    }

    static func checkRanges(_ vm: ExtractionViewModel) async throws {
        vm.tab = .ranges
        vm.rangeIntervalText = "4"
        try await waitWhile("source frame index") { vm.isIndexing }
        try checkExport(!vm.canExport, "Empty range selection could export")
        try mark(.first, at: 0, in: vm)
        vm.setEndpoint(.first, to: 12)
        vm.setEndpoint(.last, to: 20)
        try checkExport(vm.endpointFrame(.first)?.ordinal == 12 && vm.endpointFrame(.last) == nil,
                        "Editing a draft created a last boundary")
        try mark(.last, at: 22, in: vm)
        vm.setEndpoint(.first, to: .max)
        try checkExport(vm.markedRanges.first?.bounds == 22...22, "First crossed the last boundary")
        vm.setEndpoint(.first, to: .min)
        vm.setEndpoint(.last, to: .min)
        try checkExport(vm.markedRanges.first?.bounds == 0...0, "Boundary crossed the clip start")
        vm.setEndpoint(.last, to: .max)
        try checkExport(vm.endpointFrame(.last)?.ordinal == vm.sourceFrameIndex?.frames.last?.ordinal,
                        "Last boundary passed the end of the clip")
        vm.setEndpoint(.first, to: 12)
        vm.setEndpoint(.last, to: 22)
        try checkExport(vm.previewFrameCount == 3 && vm.canExport, "Incorrect initial range")
        try checkExport(vm.markedRanges.first?.bounds == 12...22, "Wrong marked frames")
        vm.stepEndpoint(.first, by: -1)
        try checkExport(vm.endpointFrame(.first)?.ordinal == 11, "First endpoint did not step")
        vm.stepEndpoint(.first, by: 1)
        vm.stepEndpoint(.last, by: 1)
        try checkExport(vm.endpointFrame(.last)?.ordinal == 23, "Last endpoint did not step")
        vm.stepEndpoint(.last, by: -1)
        for (endpoint, ordinal) in [(RangeEndpoint.first, 12), (.last, 22)] {
            guard let frame = vm.endpointFrame(endpoint) else { throw ExportCheckError("Missing endpoint") }
            let image = try await vm.previewImage(for: frame, generation: vm.clipGeneration)
            try checkExport(try exportedFrameID(image) == ordinal, "Preview shows wrong source frame for \(ordinal)")
        }
        for text in ["", "0", "-1", "3.5", "bad"] {
            vm.rangeIntervalText = text
            try checkExport(!vm.canExport && vm.previewFrameCount == 0, "Invalid interval enabled export: \(text)")
        }
        vm.rangeIntervalText = "4"
        vm.startExtraction()
        try await waitWhile("three-file range export") { vm.isRunning }
        try checkExport(vm.lastExportedURLs.count == 3 && vm.hasExportToReveal, vm.statusMessage)
        for (file, id) in zip(vm.lastExportedURLs, [12, 16, 20]) {
            guard let source = CGImageSourceCreateWithURL(file as CFURL, nil),
                  let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
                throw ExportCheckError("Unreadable PNG at \(file.path)")
            }
            try checkExport(try exportedFrameID(image) == id, "Wrong exported pixels for frame \(id)")
        }
        print("PASS exact endpoint previews, stepping, invalid intervals and exported frames 12, 16, 20")

        try mark(.first, at: 0, in: vm)
        try mark(.last, at: 8, in: vm)
        try mark(.first, at: 4, in: vm)
        try mark(.last, at: 12, in: vm)
        vm.selectedRangeIDs = Set(vm.markedRanges.suffix(2).map(\.id))
        try checkExport(vm.previewFrameCount == 6, "Overlap did not count shared files separately")
        vm.startExtraction()
        vm.cancel()
        try await waitWhile("cancelled overlapping export") { vm.isRunning }
        try checkExport(vm.statusMessage.contains("Cancelled") &&
            vm.statusMessage.contains("0 written, 0 failed of 6 planned"), vm.statusMessage)
        print("PASS overlapping ranges and cancellation totals")
    }

    static func checkReplacement(_ vm: ExtractionViewModel, url: URL, frameCount: Int) async throws {
        let generation = vm.clipGeneration
        vm.startExtraction()
        await vm.load(url)
        try await waitWhile("reloaded index") { vm.isIndexing }
        try checkExport(generation != vm.clipGeneration && vm.markedRanges.isEmpty && !vm.canExport &&
            !vm.hasExportToReveal && vm.statusMessage.isEmpty, "Same-URL reload kept earlier clip results")

        // Observe entry into the older load before submitting its successor. A scheduler yield
        // alone could allow the missing-file operation to start after the successful one.
        let missing = url.deletingLastPathComponent().appendingPathComponent("missing.mov")
        let olderGeneration = vm.clipGeneration
        let (events, signal) = AsyncStream<Void>.makeStream()
        withObservationTracking {
            _ = vm.clipGeneration
        } onChange: {
            signal.yield()
            signal.finish()
        }
        let older = Task {
            defer { signal.finish() }
            await vm.load(missing)
        }
        for await _ in events { break }
        try checkExport(olderGeneration != vm.clipGeneration, "The older load did not begin")
        await vm.load(url)
        await older.value
        try await waitWhile("replacement index") { vm.isIndexing }
        try checkExport(vm.sourceURL == url && vm.lastError == nil && vm.sourceFrameIndex != nil,
                        "Earlier load error replaced the current clip")

        vm.tab = .interval
        await vm.load(url)
        vm.tab = .ranges
        vm.tab = .manual
        vm.tab = .ranges
        try await waitWhile("restarted index") { vm.isIndexing }
        try checkExport(vm.sourceFrameIndex?.frames.count == frameCount && vm.indexError == nil,
                        "Cancelled indexing overwrote replacement task")
        print("PASS same-URL reload, ordered failed/successful loads and cancelled index on tab reentry")
    }

    static func checkDrainingWriter(_ vm: ExtractionViewModel, url: URL, time: CMTime) async throws {
        vm.tab = .manual
        vm.exportFormat = .webp
        vm.captureFrame(at: time)
        vm.startExtraction()
        let encoder = WebPEncoder.probe
        defer { encoder.release() }
        try await waitWhile("first legacy encoder write") { encoder.entered.isEmpty }

        // Hold the original write across multiple clip loads and replacement export requests.
        for _ in 0..<2 {
            await vm.load(url)
            vm.captureFrame(at: time)
            vm.startExtraction()
            try await Task.sleep(for: .milliseconds(50))
            try checkExport(encoder.entered.count == 1, "Replacement raced an unfinished legacy file")
        }
        vm.clear()
        await vm.load(url)
        vm.tab = .ranges
        try await waitWhile("replacement range index") { vm.isIndexing }
        try mark(.first, at: 12, in: vm)
        try mark(.last, at: 12, in: vm)
        vm.startExtraction()
        vm.cancel()
        try await Task.sleep(for: .milliseconds(50))
        try checkExport(vm.isRunning && encoder.entered.count == 1, "Cancelled job lost the write barrier")
        encoder.release()
        try await waitWhile("cancelled queued export") { vm.isRunning }
        try checkExport(vm.statusMessage.contains("Cancelled") &&
            vm.statusMessage.contains("0 written, 0 failed of 1 planned"), vm.statusMessage)

        vm.tab = .manual
        vm.captureFrame(at: time)
        vm.startExtraction()
        try await waitWhile("final legacy export") { vm.isRunning }
        let paths = encoder.entered
        try checkExport(paths.count == 2 && Set(paths).count == 2 &&
            paths.allSatisfy { FileManager.default.fileExists(atPath: $0.path) },
            "Legacy path collision or cancelled replacement wrote a file")
        print("PASS queued cancellation and unique destinations while draining a legacy writer across repeated reloads")
    }
}

// The command-line target links this in place of the app's package-backed encoder. Actual
// pixels are checked through production PNG encoding above. Here only file admission matters.
enum WebPEncoder {
    final class Probe: @unchecked Sendable {
        private let lock = NSLock()
        private let gate = DispatchSemaphore(value: 0)
        private var paths: [URL] = []
        var entered: [URL] { lock.withLock { paths } }

        func enter(_ url: URL) throws {
            let count = lock.withLock {
                paths.append(url)
                return paths.count
            }
            if count == 1, gate.wait(timeout: .now() + 15) == .timedOut {
                throw ExportCheckError("First encoder write timed out")
            }
        }

        func release() { gate.signal() }
    }

    static let probe = Probe()

    static func encode(_ image: CGImage, to url: URL, quality: Double, lossless: Bool) throws {
        try probe.enter(url)
        try Data("fixture still".utf8).write(to: url)
    }
}
