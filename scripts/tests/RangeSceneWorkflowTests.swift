import AVFoundation
import ImageIO

extension RangeViewModelTests {
    static func checkSceneWorkflow(in folder: URL) async throws {
        guard let cut = NumberedMovieFixture.all.first(where: { $0.name == "cut" }),
              let uninterrupted = NumberedMovieFixture.all.first(where: { $0.name == "control" }) else {
            throw ExportCheckError("Missing paired scene fixtures")
        }
        let cutURL = try await cut.write(in: folder)
        let uninterruptedURL = try await uninterrupted.write(in: folder)
        let vm = ExtractionViewModel()
        vm.tab = .ranges
        vm.setOutputFolder(folder)
        vm.rangeIntervalText = "4"
        vm.exportFormat = .png
        vm.numbering.templater.pattern = "{counter}"
        await vm.load(cutURL)
        try await waitWhile("known cut index") { vm.isIndexing }
        try await detect(vm)
        try checkExport(vm.markedRanges.map(\.bounds) == [0...9, 10...19] &&
            vm.markedRanges.allSatisfy { $0.detectedBounds == $0.bounds }, "Incorrect detected scenes")
        try checkExport(vm.selectedRangeIDs.isEmpty && !vm.canExport, "New suggestions started selected")
        let second = vm.markedRanges[1].id
        vm.selectedRangeIDs = Set(vm.markedRanges.map(\.id))
        vm.showSelectedRange()
        try checkExport(vm.rangeNavigation == nil, "Multi-selection moved the playhead")
        try await expectExport(vm, groups: [[0, 4, 8], [10, 14, 18]])
        vm.selectedRangeIDs = [second]
        vm.showSelectedRange()
        try checkExport(vm.rangeNavigation?.time == vm.sourceFrameIndex?.frames[10].presentationTime,
                        "Scene selection did not navigate to the first indexed frame")
        try await expectExport(vm, groups: [[10, 14, 18]])
        vm.stepEndpoint(.first, by: 1)
        guard let first = vm.endpointFrame(.first), let last = vm.endpointFrame(.last),
              let index = vm.sourceFrameIndex else { throw ExportCheckError("Missing corrected endpoints") }
        try checkExport(first.ordinal == 11 && last.ordinal == 19 &&
            vm.rangeHighlightTimes == index.displaySpans(for: 11...19), "Incorrect corrected strip highlight")
        for frame in [first, last] {
            let image = try await vm.previewImage(for: frame, generation: vm.clipGeneration)
            try checkExport(try exportedFrameID(image) == frame.ordinal, "Preview shows wrong source pixels")
        }
        try await expectExport(vm, groups: [[11, 15, 19]])
        let corrected = vm.markedRanges
        try await detect(vm)
        try checkExport(vm.markedRanges == corrected && vm.selectedRangeIDs == [second],
                        "Rescan lost the selection, changed its corrected bounds, or duplicated a row")

        try mark(.first, at: 2, in: vm)
        try mark(.last, at: 7, in: vm)
        let withManual = vm.markedRanges
        try mark(.first, at: 5, in: vm)
        try await detect(vm)
        try checkExport(vm.markedRanges == withManual && vm.endpointFrame(.first)?.ordinal == 5 &&
            vm.endpointFrame(.last) == nil, "Rescan lost a manual mark or its unfinished successor")
        try mark(.last, at: 9, in: vm)
        try checkExport(vm.markedRanges.last?.bounds == 5...9 && vm.markedRanges.last?.detectedBounds == nil &&
            vm.canExport, "Unfinished manual mark could not be completed after detection")

        let metadata = vm.metadata
        await vm.load(uninterruptedURL)
        try await waitWhile("uninterrupted clip index") { vm.isIndexing }
        try checkExport(metadata != nil && vm.metadata == metadata, "Replacement fixture metadata differs")
        try await detect(vm)
        try checkExport(vm.markedRanges.map(\.bounds) == [0...19] && vm.selectedRangeIDs.isEmpty,
                        "Uninterrupted clip should offer one unselected whole-clip range")
        vm.selectedRangeIDs = [vm.markedRanges[0].id]
        try checkExport(vm.canExport && vm.previewFrameCount == 5, "Whole-clip range is unavailable for export")
        vm.stepEndpoint(.first, by: 1)
        try await detect(vm)
        try checkExport(vm.markedRanges.map(\.bounds) == [1...19] && vm.scanMessage == "No cuts detected.",
                        "Uninterrupted rescan lost the correction or misreported the available range")
        print("PASS detected cut, grouped PNG pixels 0/4/8 and 10/14/18, corrected preview and 11/15/19, manual edits, rescan, and uninterrupted clip")

        try await checkScanLifecycle(cut: cutURL, replacement: uninterruptedURL, folder: folder)
    }

    private static func detect(_ vm: ExtractionViewModel) async throws {
        vm.detectScenes()
        try checkExport(vm.isScanning, "Detection did not start")
        try await waitWhile("scene detection") { vm.isScanning }
    }

    private static func expectExport(_ vm: ExtractionViewModel, groups: [[Int]]) async throws {
        let total = groups.reduce(0) { $0 + $1.count }
        try checkExport(vm.canExport && vm.previewFrameCount == total, "Scene file-count preview should be \(total)")
        vm.startExtraction()
        try await waitWhile("detected scene export") { vm.isRunning }
        let written = vm.lastExportedURLs
        try checkExport(written.count == total, vm.statusMessage)
        var offset = 0
        var folders = Set<URL>()
        for ids in groups {
            let folder = written[offset].deletingLastPathComponent()
            try checkExport(folders.insert(folder).inserted, "Selected scenes shared a folder")
            let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            try checkExport(files.count == ids.count, "Unexpected number of files in \(folder.path)")
            for (position, id) in ids.enumerated() {
                let name = String(format: "%04d.png", position + 1)
                let file = folder.appendingPathComponent(name)
                guard let source = CGImageSourceCreateWithURL(file as CFURL, nil),
                      let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
                    throw ExportCheckError("Could not read the exported \(file.path)")
                }
                try checkExport(try exportedFrameID(image) == id, "\(file.path) should show frame \(id)")
            }
            offset += ids.count
        }
    }

    private static func checkScanLifecycle(cut: URL, replacement: URL, folder: URL) async throws {
        let scanner = ControlledScanner()
        let vm = ExtractionViewModel { _, progress in
            await progress(3)
            let result = await scanner.scan()
            await progress(15)
            return result
        }
        vm.tab = .ranges
        vm.rangeIntervalText = "4"
        vm.setOutputFolder(folder)
        vm.exportFormat = .png
        vm.numbering.templater.pattern = "{counter}"
        await vm.load(cut)
        try await waitWhile("controlled clip index") { vm.isIndexing }
        try mark(.first, at: 2, in: vm)
        try mark(.last, at: 8, in: vm)
        let manualRows = vm.markedRanges
        let selection = vm.selectedRangeIDs

        let cancelled = try await scanner.begin(vm)
        try checkExport(vm.scannedFrameCount == 3, "Live scan did not publish its frame count")
        vm.cancelSceneScan()
        try checkExport(!vm.isScanning && vm.scanMessage?.localizedCaseInsensitiveContains("cancel") == true,
                        "Cancel did not report its outcome")
        let cancelledState = ScanState(vm)
        await cancelled.finish(.completed([0...19]))
        try checkExport(ScanState(vm) == cancelledState, "Cancelled completion changed rows, selection or status")

        let interrupted = try await scanner.begin(vm)
        await interrupted.finish(.cancelled)
        try checkExport(!vm.isScanning && vm.scanMessage?.localizedCaseInsensitiveContains("cancel") == true &&
            vm.markedRanges == manualRows && vm.selectedRangeIDs == selection && vm.canExport,
            "Decoder cancellation lost its status or the selected manual range")

        let cancelledTask = try await scanner.begin(vm)
        cancelledTask.task.cancel()
        await cancelledTask.finish(.completed([0...19]))
        try checkExport(ScanState(vm) == cancelledState,
                        "Cancelling the active task left detection running or accepted a late result")

        let older = try await scanner.begin(vm)
        let newer = try await scanner.begin(vm)
        let active = ScanState(vm)
        await older.finish(.completed([0...19]))
        try checkExport(vm.isScanning && ScanState(vm) == active, "Late completion replaced the newer scan")
        await newer.finish(.failed("injected scene decoder failure"))
        try checkExport(vm.scanMessage?.contains("injected scene decoder failure") == true &&
            !vm.isScanning && vm.markedRanges == manualRows && vm.selectedRangeIDs == selection &&
            vm.canExport, "Scan failure hid its cause or damaged manual work")
        vm.stepEndpoint(.first, by: 1)
        try await expectExport(vm, groups: [[3, 7]])

        for nextURL in [cut, replacement] {
            let stale = try await scanner.begin(vm)
            let generation = vm.clipGeneration
            await vm.load(nextURL)
            try await waitWhile("replacement clip index") { vm.isIndexing }
            try checkExport(vm.clipGeneration != generation && vm.sourceURL == nextURL &&
                vm.markedRanges.isEmpty && vm.selectedRangeIDs.isEmpty && vm.scanMessage == nil && !vm.isScanning,
                "Loading \(nextURL.lastPathComponent) did not reset scan state")
            let fresh = try await scanner.begin(vm)
            await fresh.finish(.completed([0...19]))
            try mark(.first, at: 4, in: vm)
            try mark(.last, at: 8, in: vm)
            let current = ScanState(vm)
            await stale.finish(.completed([0...9, 10...19]))
            try checkExport(ScanState(vm) == current, "A stale result crossed the reload of \(nextURL.lastPathComponent)")
        }
        let cleared = try await scanner.begin(vm)
        vm.clear()
        let empty = ScanState(vm)
        await cleared.finish(.completed([0...9, 10...19]))
        try checkExport(ScanState(vm) == empty && vm.markedRanges.isEmpty && vm.scanMessage == nil &&
            !vm.isScanning && vm.selectedRangeIDs.isEmpty, "A cleared clip regained scene state")
        print("PASS scan failure and cancellation, late results after clear, same-file reload, matching-metadata replacement, and an overlapping rescan")
    }
}

// The injected decoder ignores cancellation and can finish requests in any order. The real
// decoder and output pixels are covered above; these cases exercise view-model task ownership.
@MainActor private final class ControlledScanner {
    private var waiting: [CheckedContinuation<SceneScan, Never>] = []

    func scan() async -> SceneScan {
        await withCheckedContinuation { waiting.append($0) }
    }

    func begin(_ vm: ExtractionViewModel) async throws -> Request {
        guard let task = vm.detectScenes() else { throw ExportCheckError("View model refused to start a scan") }
        try await RangeViewModelTests.waitWhile("injected scanner to start") { waiting.isEmpty }
        return Request(reply: waiting.removeFirst(), task: task)
    }

    struct Request {
        let reply: CheckedContinuation<SceneScan, Never>
        let task: Task<Void, Never>

        func finish(_ result: SceneScan) async {
            reply.resume(returning: result)
            await task.value
        }
    }
}

private struct ScanState: Equatable {
    let rows: [MarkedRange]
    let selection: Set<UUID>
    let scanning: Bool
    let progress: Int?
    let message: String?

    @MainActor init(_ vm: ExtractionViewModel) {
        rows = vm.markedRanges
        selection = vm.selectedRangeIDs
        scanning = vm.isScanning
        progress = vm.isScanning ? vm.scannedFrameCount : nil
        message = vm.scanMessage
    }
}
