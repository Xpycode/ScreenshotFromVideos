//
//  ExtractionViewModel.swift
//  ScreenshotFromVideos
//
//  Main-actor state for one clip, its marked ranges and the current export.
//

import Foundation
import AVFoundation
import CoreMedia
import Observation
import AppKit

/// Top-level mode picker on the right pane.
enum ExtractionTab: String, CaseIterable, Identifiable {
    case interval
    case manual
    case ranges
    var id: String { rawValue }
}

/// Sub-picker for the Interval tab.
enum IntervalUnit: String, CaseIterable, Identifiable {
    case seconds
    case frames
    var id: String { rawValue }
}

enum RangeEndpoint {
    case first, last
}

struct MarkedRange: Equatable, Identifiable {
    let id = UUID()
    var bounds: ClosedRange<Int>
    /// Original suggestion, retained when the user corrects either endpoint.
    let detectedBounds: ClosedRange<Int>?

    init(bounds: ClosedRange<Int>, detectedBounds: ClosedRange<Int>? = nil) {
        self.bounds = bounds
        self.detectedBounds = detectedBounds
    }
}

@MainActor
@Observable
final class ExtractionViewModel {

    // MARK: Source (per-clip, not persisted)
    var sourceURL: URL?
    /// The loaded clip's player (created by `load`, closed by `clear`). Transport, seeks and
    /// the strip go through it; Copy and Q read its `presentedFrame`.
    private(set) var playback: (any PlaybackController)?
    var metadata: VideoMetadata?
    private(set) var clipGeneration = UUID()

    @ObservationIgnored private var loadJob: Task<VideoMetadata, Error>?
    @ObservationIgnored private var indexJob: Task<Void, Never>?
    @ObservationIgnored private var clipboardJob: Task<Void, Never>?
    @ObservationIgnored private var scanJob: (id: UUID, task: Task<Void, Never>)?
    private let sceneScanner: @Sendable (SourceFrameIndex, SceneScan.ProgressHandler) async -> SceneScan

    // MARK: Output (persisted)
    var outputFolder: URL? {
        didSet { Preferences.setOutputFolder(outputFolder) }
    }

    // MARK: Mode & parameters (persisted, except manualTimes which is per-clip)
    var tab: ExtractionTab {
        didSet {
            Preferences.setTab(tab)
            if tab == .ranges {
                prepareRangeIndex()
            } else {
                cancelIndexing()
            }
        }
    }
    var intervalUnit: IntervalUnit {
        didSet { Preferences.setIntervalUnit(intervalUnit) }
    }
    var intervalSeconds: Double {
        didSet { Preferences.setIntervalSeconds(intervalSeconds) }
    }
    var intervalFrames: Int {
        didSet { Preferences.setIntervalFrames(intervalFrames) }
    }
    var manualTimes: [CMTime] = []

    // MARK: Range selection
    var rangeIntervalText: String {
        didSet {
            if let rangeInterval { Preferences.setRangeInterval(rangeInterval) }
        }
    }
    private var rangeInterval: Int? {
        guard let value = Int(rangeIntervalText.trimmingCharacters(in: .whitespacesAndNewlines)),
              value > 0 else { return nil }
        return value
    }
    var rangeIntervalIsValid: Bool { rangeInterval != nil }

    private(set) var sourceFrameIndex: SourceFrameIndex?
    private(set) var isIndexing = false
    private(set) var indexError: String?
    private(set) var rangeMessage: String?
    private(set) var isScanning = false
    private(set) var scannedFrameCount = 0
    private(set) var scanMessage: String?

    struct RangeNavigation: Equatable {
        let id = UUID()
        let time: CMTime
    }
    private(set) var rangeNavigation: RangeNavigation?
    private(set) var markedRanges: [MarkedRange] = []
    private var draftFirst: Int?
    var selectedRangeIDs: Set<UUID> = [] {
        didSet {
            if selectedRangeIDs != oldValue {
                draftFirst = nil
                rangeMessage = nil
            }
        }
    }

    // MARK: Options (persisted)
    var overlay: OverlaySettings {
        didSet { Preferences.setOverlay(overlay) }
    }
    var numbering: NumberingSettings {
        didSet { Preferences.setNumbering(numbering) }
    }
    var exportFormat: ExportFormat {
        didSet { Preferences.setExportFormat(exportFormat) }
    }
    var exportQuality: Double {
        didSet { Preferences.setExportQuality(exportQuality) }
    }
    var exportLossless: Bool {
        didSet { Preferences.setExportLossless(exportLossless) }
    }
    /// WebP-lossless encoding effort. Separate from exportQuality because the
    /// slider means a different thing in lossless mode (effort, not quality);
    /// JPG/HEIC/WebP-lossy keep sharing exportQuality.
    var exportEffort: Double {
        didSet { Preferences.setExportEffort(exportEffort) }
    }

    // MARK: Status (transient)
    var progress: ExtractionPipeline.Progress?
    var statusMessage: String = ""
    var isRunning: Bool = false
    var lastError: String?
    /// Files written by the most recent successful export. Drives the
    /// "Show in Finder" affordance; cleared when a new job starts.
    private(set) var lastExportedURLs: [URL] = []

    private var lastGroupedFolder: URL?
    var hasExportToReveal: Bool { lastGroupedFolder != nil || !lastExportedURLs.isEmpty }

    @ObservationIgnored
    private var job: (generation: UUID, task: Task<Void, Never>)?

    // MARK: - Init

    init(sceneScanner: @escaping @Sendable (SourceFrameIndex, SceneScan.ProgressHandler) async -> SceneScan = SceneScan.scan(index:progress:)) {
        self.sceneScanner = sceneScanner
        // Read persisted settings from UserDefaults. Properties have no
        // default values, so these assignments are first-time inits and
        // do NOT trigger didSet — no redundant write-back on launch.
        self.outputFolder    = Preferences.outputFolder()
        self.tab             = Preferences.tab()
        self.intervalUnit    = Preferences.intervalUnit()
        self.intervalSeconds = Preferences.intervalSeconds()
        self.intervalFrames  = Preferences.intervalFrames()
        self.rangeIntervalText = String(Preferences.rangeInterval())
        self.overlay         = Preferences.overlay()
        self.numbering       = Preferences.numbering()
        self.exportFormat    = Preferences.exportFormat()
        self.exportQuality   = Preferences.exportQuality()
        self.exportLossless  = Preferences.exportLossless()
        self.exportEffort    = Preferences.exportEffort()
    }

    // MARK: - Computed

    var canExport: Bool {
        guard !isRunning, sourceURL != nil, outputFolder != nil else { return false }
        switch tab {
        case .interval:
            return intervalUnit == .seconds ? intervalSeconds > 0 : intervalFrames > 0
        case .manual:
            return !manualTimes.isEmpty
        case .ranges:
            return rangeIntervalIsValid && sourceFrameIndex != nil && !selectedBounds.isEmpty
        }
    }

    var progressFraction: Double {
        guard let p = progress, p.total > 0 else { return 0 }
        return Double(p.completed) / Double(p.total)
    }

    var capturedCount: Int { manualTimes.count }

    /// Resolves the discrete UI fields (tab/intervalUnit/...) into the locked
    /// ExtractionMode used by both the export request and the frame-count
    /// preview. Returns nil when the current selection wouldn't produce any
    /// frames (zero interval, empty manual list, etc.).
    var currentMode: ExtractionMode? {
        switch tab {
        case .interval:
            switch intervalUnit {
            case .seconds:
                return intervalSeconds > 0 ? .interval(seconds: intervalSeconds) : nil
            case .frames:
                return intervalFrames > 0 ? .intervalFrames(count: intervalFrames) : nil
            }
        case .manual:
            return manualTimes.isEmpty ? nil : .timestamps(manualTimes)
        case .ranges:
            return nil
        }
    }

    /// Number of frames the current settings would export. 0 when no clip is
    /// loaded or the mode is incomplete.
    var previewFrameCount: Int {
        if tab == .ranges {
            guard let step = rangeInterval else { return 0 }
            return selectedBounds.reduce(0) { count, bounds in
                count + (bounds.upperBound - bounds.lowerBound) / step + 1
            }
        }
        guard let metadata, let mode = currentMode else { return 0 }
        return TimeListGenerator.count(for: mode, duration: metadata.duration, fps: metadata.nominalFrameRate)
    }

    // MARK: - Source loading

    func load(_ url: URL) async {
        clear()
        let generation = clipGeneration
        statusMessage = "Loading…"
        let task = Task { try await VideoMetadataLoader.load(url) }
        loadJob = task
        do {
            let meta = try await withTaskCancellationHandler {
                try await task.value
            } onCancel: { task.cancel() }
            guard clipGeneration == generation else { return }
            try Task.checkCancellation()
            sourceURL = url
            metadata = meta
            playback = AVPlaybackController(url: url, generation: generation,
                                            duration: CMTime(seconds: meta.duration, preferredTimescale: 600_000_000))
            statusMessage = ""
            prepareRangeIndex()
        } catch {
            guard clipGeneration == generation else { return }
            if Task.isCancelled || error is CancellationError {
                statusMessage = ""
            } else {
                lastError = error.localizedDescription
                statusMessage = "Failed to load: \(error.localizedDescription)"
            }
        }
        loadJob = nil
    }

    func setOutputFolder(_ url: URL) {
        outputFolder = url
    }

    /// Unload the current video. Cancels any in-flight extraction first so
    /// the user can drop a new clip without leaving a zombie task running.
    /// Output folder + options are intentionally preserved across clears.
    func clear() {
        clipGeneration = UUID()
        loadJob?.cancel()
        loadJob = nil
        // Keep the task until its final write drains, even when the new clip is already usable.
        job?.task.cancel()
        cancelIndexing()
        cancelSceneScan()
        scanMessage = nil
        scannedFrameCount = 0
        rangeNavigation = nil
        clipboardJob?.cancel()
        clipboardJob = nil
        // Drops queued seeks and pauses, as before; the closed player publishes nothing more.
        playback?.close()
        sourceFrameIndex = nil
        draftFirst = nil
        markedRanges = []
        selectedRangeIDs = []
        indexError = nil
        rangeMessage = nil
        lastExportedURLs = []
        lastGroupedFolder = nil
        sourceURL = nil
        playback = nil
        metadata = nil
        manualTimes = []
        progress = nil
        statusMessage = ""
        lastError = nil
        isRunning = false
    }

    // MARK: - Range selection

    private func prepareRangeIndex() {
        guard tab == .ranges, let url = sourceURL, sourceFrameIndex == nil, !isIndexing else { return }
        let generation = clipGeneration
        isIndexing = true
        indexError = nil
        indexJob = Task {
            do {
                let index = try await SourceFrameIndex.build(for: url)
                guard !Task.isCancelled, clipGeneration == generation else { return }
                sourceFrameIndex = index
            } catch {
                guard !Task.isCancelled, clipGeneration == generation else { return }
                indexError = error.localizedDescription
            }
            isIndexing = false
            indexJob = nil
        }
    }

    private func cancelIndexing() {
        indexJob?.cancel()
        indexJob = nil
        isIndexing = false
    }

    @discardableResult
    func detectScenes() -> Task<Void, Never>? {
        guard tab == .ranges, let index = sourceFrameIndex else { return nil }
        scanJob?.task.cancel()
        let generation = clipGeneration
        let id = UUID()
        scannedFrameCount = 0
        isScanning = true
        scanMessage = "Detecting scenes…"
        let task = Task {
            let result = await sceneScanner(index) { [weak self] count in
                guard let self, self.scanJob?.id == id else { return }
                self.scannedFrameCount = count
            }
            guard clipGeneration == generation, scanJob?.id == id else { return }
            switch Task.isCancelled ? .cancelled : result {
            case .completed(let scenes):
                mergeDetectedScenes(scenes)
                scanMessage = scenes.count == 1
                    ? "No cuts detected."
                    : "Detected \(scenes.count) scenes."
            case .cancelled:
                scanMessage = "Scene detection cancelled."
            case .failed(let reason):
                scanMessage = "Scene detection failed: \(reason)"
            }
            isScanning = false
            scanJob = nil
        }
        scanJob = (id, task)
        return task
    }

    func cancelSceneScan() {
        guard let scanJob else { return }
        scanJob.task.cancel()
        self.scanJob = nil
        isScanning = false
        scanMessage = "Scene detection cancelled."
    }

    private func mergeDetectedScenes(_ scenes: [ClosedRange<Int>]) {
        let current = Set(scenes)
        // Keep manual work and selections even if a subsequent scan proposes different cuts.
        var rows = markedRanges.filter { row in
            guard let original = row.detectedBounds else { return true }
            return current.contains(original) || row.bounds != original || selectedRangeIDs.contains(row.id)
        }
        var existing = Set(rows.compactMap(\.detectedBounds))
        for bounds in scenes where existing.insert(bounds).inserted {
            rows.append(MarkedRange(bounds: bounds, detectedBounds: bounds))
        }
        markedRanges = rows
    }

    private var selectedBounds: [ClosedRange<Int>] {
        markedRanges.compactMap { selectedRangeIDs.contains($0.id) ? $0.bounds : nil }
    }

    private var singleSelection: Int? {
        guard selectedRangeIDs.count == 1, let id = selectedRangeIDs.first else { return nil }
        return markedRanges.firstIndex { $0.id == id }
    }

    func showSelectedRange() {
        guard tab == .ranges, let playback, let first = endpointFrame(.first),
              selectedRangeIDs.count == 1 else { return }
        playback.pause()
        playback.seek(to: first.presentationTime)
        rangeNavigation = RangeNavigation(time: first.presentationTime)
    }

    var rangeHighlightTimes: [CMTimeRange] {
        guard tab == .ranges, let index = sourceFrameIndex else { return [] }
        let ranges = draftFirst.map { [$0...$0] } ?? selectedBounds
        return ranges.flatMap(index.displaySpans(for:))
    }

    func endpointFrame(_ endpoint: RangeEndpoint) -> SourceFrameIndex.Frame? {
        guard let index = sourceFrameIndex else { return nil }
        if let draftFirst { return endpoint == .first ? index.frames[draftFirst] : nil }
        guard let selected = singleSelection else { return nil }
        let bounds = markedRanges[selected].bounds
        return index.frames[endpoint == .first ? bounds.lowerBound : bounds.upperBound]
    }

    func markEndpoint(_ endpoint: RangeEndpoint) {
        guard tab == .ranges, let playback, let index = sourceFrameIndex else { return }
        let playhead = playback.pendingSeekTime ?? playback.currentTime
        guard let frame = index.frame(at: playhead) else {
            rangeMessage = "There is no source frame at the playhead."
            return
        }
        rangeMessage = nil
        switch endpoint {
        case .first:
            selectedRangeIDs = []
            draftFirst = frame.ordinal
        case .last:
            guard let first = endpointFrame(.first)?.ordinal else {
                rangeMessage = "Mark the first frame of the range."
                return
            }
            guard frame.ordinal >= first else {
                rangeMessage = "The last frame must be at or after frame \(first)."
                return
            }
            let bounds = first...frame.ordinal
            if draftFirst != nil {
                let range = MarkedRange(bounds: bounds)
                markedRanges.append(range)
                selectedRangeIDs = [range.id]
            } else if let selected = singleSelection {
                markedRanges[selected].bounds = bounds
            }
        }
    }

    private func endpointLimits(_ endpoint: RangeEndpoint) -> ClosedRange<Int>? {
        guard let lastFrame = sourceFrameIndex?.frames.last?.ordinal else { return nil }
        if draftFirst != nil { return endpoint == .first ? 0...lastFrame : nil }
        guard let selected = singleSelection else { return nil }
        let bounds = markedRanges[selected].bounds
        return endpoint == .first ? 0...bounds.upperBound : bounds.lowerBound...lastFrame
    }

    func canStepEndpoint(_ endpoint: RangeEndpoint, by delta: Int) -> Bool {
        guard delta == -1 || delta == 1, let frame = endpointFrame(endpoint),
              let limits = endpointLimits(endpoint) else { return false }
        return limits.contains(frame.ordinal + delta)
    }

    func stepEndpoint(_ endpoint: RangeEndpoint, by delta: Int) {
        guard canStepEndpoint(endpoint, by: delta), let frame = endpointFrame(endpoint) else { return }
        setEndpoint(endpoint, to: frame.ordinal + delta)
    }

    func setEndpoint(_ endpoint: RangeEndpoint, to ordinal: Int) {
        guard tab == .ranges, let limits = endpointLimits(endpoint),
              let playback, let index = sourceFrameIndex else { return }
        let target = min(max(ordinal, limits.lowerBound), limits.upperBound)
        guard target != endpointFrame(endpoint)?.ordinal else { return }
        if draftFirst != nil {
            draftFirst = target
        } else if let selected = singleSelection {
            let bounds = markedRanges[selected].bounds
            markedRanges[selected].bounds = endpoint == .first ? target...bounds.upperBound : bounds.lowerBound...target
        }
        rangeMessage = nil
        playback.pause()
        playback.seek(to: index.frames[target].presentationTime)
    }

    /// Check the timestamp returned by AVFoundation so a neighboring frame is never labeled as this endpoint.
    func previewImage(for frame: SourceFrameIndex.Frame, generation: UUID) async throws -> CGImage {
        guard clipGeneration == generation, let url = sourceURL else { throw CancellationError() }
        let generator = FrameExtractor.makeGenerator(for: AVURLAsset(url: url))
        generator.maximumSize = CGSize(width: 384, height: 216)
        let result = try await generator.image(at: frame.presentationTime)
        try Task.checkCancellation()
        guard clipGeneration == generation else { throw CancellationError() }
        guard result.actualTime == frame.presentationTime else { throw SourceFrameIndex.ReadError.incomplete }
        return result.image
    }

    // MARK: - Manual capture

    /// Q: queues the presented picture. Native keys carry the player clock exactly as before.
    func captureCurrentFrame() {
        guard let frame = playback?.presentedFrame else { return }
        insertManualTime(frame.presentationTime)
    }

    func captureFrame(at time: CMTime) {
        insertManualTime(time)
    }

    // Sorted insert: the right-pane list is a destination preview, so its
    // row order must match what export writes to disk (which sorts ascending
    // in TimeListGenerator before ordered decoding).
    private func insertManualTime(_ time: CMTime) {
        guard let metadata,
              TimeListGenerator.convertedManualTime(time, duration: metadata.duration) != nil else {
            statusMessage = "Cannot capture here — choose a time before the end of the video"
            return
        }
        if manualTimes.contains(time) { return }
        let i = manualTimes.firstIndex {
            CMTimeGetSeconds($0) > CMTimeGetSeconds(time)
        } ?? manualTimes.count
        manualTimes.insert(time, at: i)
    }

    func removeManualTime(at index: Int) {
        guard manualTimes.indices.contains(index) else { return }
        manualTimes.remove(at: index)
    }

    // MARK: - Clipboard

    /// Renders the presented frame at full resolution and puts it on the
    /// general pasteboard (⌘C). The Task inherits this @MainActor context and
    /// the generator decodes off-thread internally, so no Sendable boundary is
    /// crossed in our code. Tolerance is .zero so the copied pixels match the
    /// frame the playhead is on — same contract as the export path.
    func copyCurrentFrameToClipboard() {
        guard let frame = playback?.presentedFrame, let url = sourceURL else { return }
        let time = frame.presentationTime
        let generation = clipGeneration
        clipboardJob?.cancel()
        clipboardJob = Task {
            let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
            generator.appliesPreferredTrackTransform = true
            generator.requestedTimeToleranceBefore = .zero
            generator.requestedTimeToleranceAfter = .zero
            guard let result = try? await generator.image(at: time),
                  !Task.isCancelled, clipGeneration == generation else { return }
            let image = NSImage(cgImage: result.image, size: .zero)
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            pasteboard.writeObjects([image])
        }
    }

    // MARK: - Extraction lifecycle

    func startExtraction() {
        guard canExport, let outputFolder, let sourceURL else { return }
        let request: ExportJob
        if tab == .ranges {
            guard let index = sourceFrameIndex else { return }
            do {
                let plan = try RangeExportPlan(index: index, selectedRanges: selectedBounds, interval: rangeIntervalText)
                request = .grouped(GroupedExtractionRequest(
                    plan: plan, outputFolder: outputFolder, overlay: overlay,
                    numbering: numbering, format: exportFormat, quality: encodingQuality, lossless: exportLossless
                ))
            } catch {
                lastError = error.localizedDescription
                statusMessage = error.localizedDescription
                return
            }
        } else {
            guard let mode = currentMode else { return }
            request = .standard(ExtractionRequest(
                sourceURL: sourceURL, outputFolder: outputFolder, mode: mode, overlay: overlay,
                numbering: numbering, format: exportFormat, quality: encodingQuality, lossless: exportLossless
            ))
        }

        let generation = clipGeneration
        let format = exportFormat.rawValue
        progress = nil
        lastError = nil
        lastExportedURLs = []
        lastGroupedFolder = nil
        statusMessage = "Extracting…"
        isRunning = true

        let predecessor = job?.task
        let task = Task {
            defer {
                if job?.generation == generation { job = nil }
            }
            // An encoder already inside a synchronous write cannot stop midway. Keep every
            // replacement behind its predecessor, including jobs cancelled while waiting.
            await predecessor?.value
            guard clipGeneration == generation else { return }

            let onProgress: @MainActor (ExtractionPipeline.Progress) -> Void = { [weak self] update in
                guard let self, self.clipGeneration == generation else { return }
                self.progress = update
            }
            do {
                try Task.checkCancellation()
                let outcome: ExtractionPipeline.Outcome
                switch request {
                case .standard(let standard):
                    outcome = try await ExtractionPipeline.run(standard, onProgress: onProgress)
                case .grouped(let grouped):
                    outcome = try await ExtractionPipeline.run(grouped, onProgress: onProgress)
                }
                guard clipGeneration == generation else { return }
                lastExportedURLs = outcome.written
                if case .grouped = request {
                    lastGroupedFolder = outputFolder
                    reportGroupedOutcome(outcome)
                } else {
                    reportOutcome(outcome, format: format)
                }
            } catch {
                guard clipGeneration == generation else { return }
                if case .grouped(let grouped) = request {
                    // Preflight failed before the pipeline could write any images.
                    let cancelled = error is CancellationError
                    reportGroupedOutcome(.init(written: [], total: grouped.plan.fileCount,
                        failedCount: cancelled ? 0 : grouped.plan.fileCount,
                        firstFailure: cancelled ? nil : error.localizedDescription, wasCancelled: cancelled))
                } else if error is CancellationError {
                    statusMessage = "Cancelled — partial frames remain on disk"
                } else {
                    lastError = error.localizedDescription
                    statusMessage = "Failed: \(error.localizedDescription)"
                }
            }
            isRunning = false
        }
        job = (generation, task)
    }

    private enum ExportJob {
        case standard(ExtractionRequest)
        case grouped(GroupedExtractionRequest)
    }

    private var encodingQuality: Double {
        exportFormat == .webp && exportLossless ? exportEffort : exportQuality
    }

    func cancel() {
        job?.task.cancel()
    }

    private func reportGroupedOutcome(_ outcome: ExtractionPipeline.Outcome) {
        let written = outcome.written.count
        let counts = "\(written) written, \(outcome.failedCount) failed of \(outcome.total) planned"
        let reason = outcome.firstFailure.map { " (\($0))" } ?? ""
        if outcome.wasCancelled {
            statusMessage = "Cancelled — \(counts)\(reason)"
        } else if written == 0 && outcome.failedCount > 0 {
            statusMessage = "Failed — \(counts)\(reason)"
            lastError = statusMessage
        } else {
            statusMessage = "Done — \(counts)\(reason)"
        }
    }

    private func reportOutcome(_ outcome: ExtractionPipeline.Outcome, format: String) {
        let n = outcome.written.count
        let noun = "\(format)\(n == 1 ? "" : "s")"
        let reason = outcome.firstFailure.map { " (\($0))" } ?? ""
        if outcome.failedCount == 0 {
            statusMessage = "Done — wrote \(n) \(noun)"
        } else if n == 0 {
            let message = "No frames written — all \(outcome.failedCount) failed\(reason)"
            lastError = message
            statusMessage = "Failed: \(message)"
        } else {
            statusMessage = "Done — wrote \(n) of \(outcome.total) \(noun), \(outcome.failedCount) failed\(reason)"
        }
    }

    /// Reveal the most recent export in Finder, selecting the written files.
    /// Falls back to opening the output folder if the file list is empty.
    func revealInFinder() {
        if let lastGroupedFolder {
            NSWorkspace.shared.open(lastGroupedFolder)
        } else if !lastExportedURLs.isEmpty {
            NSWorkspace.shared.activateFileViewerSelecting(lastExportedURLs)
        } else if let outputFolder {
            NSWorkspace.shared.activateFileViewerSelecting([outputFolder])
        }
    }
}
