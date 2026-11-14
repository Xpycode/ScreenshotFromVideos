//
//  ExtractionViewModel.swift
//  ScreenshotFromVideos
//
//  Single @MainActor view-model owning the full UI state for one extraction
//  job. Concurrency shape mirrors CropBatch/Models/AppState.swift: one
//  Task<Void, Never>, cancelled before any new launch; progress hops back
//  to the main actor via the @MainActor callback that ExtractionPipeline
//  invokes per frame.
//
//  Stores the discrete UI fields (tab + interval unit + per-unit values +
//  manual list) and resolves them into a locked ExtractionRequest at the
//  moment Export is pressed. This avoids the redundancy of also keeping a
//  separate `mode: ExtractionMode` in sync.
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
    var id: String { rawValue }
}

/// Sub-picker for the Interval tab.
enum IntervalUnit: String, CaseIterable, Identifiable {
    case seconds
    case frames
    var id: String { rawValue }
}

@MainActor
@Observable
final class ExtractionViewModel {

    // MARK: Source (per-clip, not persisted)
    var sourceURL: URL?
    var player: AVPlayer?
    var metadata: VideoMetadata?

    // MARK: Output (persisted)
    var outputFolder: URL? {
        didSet { Preferences.setOutputFolder(outputFolder) }
    }

    // MARK: Mode & parameters (persisted, except manualTimes which is per-clip)
    var tab: ExtractionTab {
        didSet { Preferences.setTab(tab) }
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

    @ObservationIgnored
    // Read-only internally so headless lifecycle tests can await the exact task.
    // Only this view model may replace or clear the cancellation handle.
    private(set) var job: Task<Void, Never>?

    @ObservationIgnored
    private var jobID: UUID?

    // Observed because canExport depends on loading even while the old source
    // remains available. Only the latest load may publish its result.
    private var loadID: UUID?

    // MARK: - Init

    init() {
        // Read persisted settings from UserDefaults. Properties have no
        // default values, so these assignments are first-time inits and
        // do NOT trigger didSet — no redundant write-back on launch.
        self.outputFolder    = Preferences.outputFolder()
        self.tab             = Preferences.tab()
        self.intervalUnit    = Preferences.intervalUnit()
        self.intervalSeconds = Preferences.intervalSeconds()
        self.intervalFrames  = Preferences.intervalFrames()
        self.overlay         = Preferences.overlay()
        self.numbering       = Preferences.numbering()
        self.exportFormat    = Preferences.exportFormat()
        self.exportQuality   = Preferences.exportQuality()
        self.exportLossless  = Preferences.exportLossless()
        self.exportEffort    = Preferences.exportEffort()
    }

    // MARK: - Computed

    var canExport: Bool {
        guard loadID == nil, !isRunning, sourceURL != nil, outputFolder != nil else { return false }
        switch tab {
        case .interval:
            return intervalUnit == .seconds ? intervalSeconds > 0 : intervalFrames > 0
        case .manual:
            return !manualTimes.isEmpty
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
        }
    }

    /// Number of frames the current settings would export. 0 when no clip is
    /// loaded or the mode is incomplete.
    var previewFrameCount: Int {
        guard let metadata, let mode = currentMode else { return 0 }
        return TimeListGenerator.count(for: mode, duration: metadata.duration, fps: metadata.nominalFrameRate)
    }

    // MARK: - Source loading

    func load(_ url: URL) async {
        let id = UUID()
        loadID = id
        defer {
            if loadID == id { loadID = nil }
        }
        invalidateJob()
        isRunning = false
        progress = nil
        lastExportedURLs = []
        statusMessage = "Loading…"
        lastError = nil
        do {
            let meta = try await VideoMetadataLoader.load(url)
            guard loadID == id else { return }
            sourceURL = url
            metadata = meta
            player = AVPlayer(url: url)
            // New source → drop the previous manual-capture list; those
            // timestamps no longer make sense.
            manualTimes = []
            progress = nil
            statusMessage = ""
        } catch {
            guard loadID == id else { return }
            lastError = error.localizedDescription
            statusMessage = "Failed to load: \(error.localizedDescription)"
        }
    }

    func setOutputFolder(_ url: URL) {
        outputFolder = url
    }

    /// Unload the current video. Cancels any in-flight extraction first so
    /// the user can drop a new clip without leaving a zombie task running.
    /// Output folder + options are intentionally preserved across clears.
    func clear() {
        loadID = nil
        invalidateJob()
        lastExportedURLs = []
        player?.pause()
        sourceURL = nil
        player = nil
        metadata = nil
        manualTimes = []
        progress = nil
        statusMessage = ""
        lastError = nil
        isRunning = false
    }

    // MARK: - Manual capture

    func captureCurrentFrame() {
        guard let player else { return }
        insertManualTime(player.currentTime())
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

    /// Renders the current playhead frame at full resolution and puts it on the
    /// general pasteboard (⌘C). The Task inherits this @MainActor context and
    /// the generator decodes off-thread internally, so no Sendable boundary is
    /// crossed in our code. Tolerance is .zero so the copied pixels match the
    /// frame the playhead is on — same contract as the export path.
    func copyCurrentFrameToClipboard() {
        guard let player, let url = sourceURL else { return }
        let time = player.currentTime()
        Task {
            let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
            generator.appliesPreferredTrackTransform = true
            generator.requestedTimeToleranceBefore = .zero
            generator.requestedTimeToleranceAfter = .zero
            guard let result = try? await generator.image(at: time) else { return }
            let image = NSImage(cgImage: result.image, size: .zero)
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            pasteboard.writeObjects([image])
        }
    }

    // MARK: - Extraction lifecycle

    func startExtraction() {
        guard loadID == nil, !isRunning, let request = buildRequest() else { return }

        invalidateJob()
        let id = UUID()
        jobID = id

        progress = nil
        lastError = nil
        lastExportedURLs = []
        statusMessage = "Extracting…"
        isRunning = true

        job = Task { @MainActor [weak self] in
            guard let self, self.jobID == id else { return }
            do {
                let outcome = try await ExtractionPipeline.run(request) { update in
                    guard self.jobID == id, self.job?.isCancelled == false else { return }
                    self.progress = update
                }
                guard self.jobID == id else { return }
                // Cancellation can arrive after the pipeline's final check.
                try Task.checkCancellation()
                self.lastExportedURLs = outcome.written
                self.reportOutcome(outcome, format: request.format.rawValue)
            } catch is CancellationError {
                guard self.jobID == id else { return }
                self.statusMessage = "Cancelled — partial frames remain on disk"
            } catch {
                guard self.jobID == id else { return }
                self.lastError = error.localizedDescription
                self.statusMessage = "Failed: \(error.localizedDescription)"
            }
            guard self.jobID == id else { return }
            self.isRunning = false
            self.job = nil
            self.jobID = nil
        }
    }

    /// Detach identity before cancellation: suspended callbacks must no longer
    /// own any UI state, including a successor's task handle.
    private func invalidateJob() {
        jobID = nil
        job?.cancel()
        job = nil
    }

    func cancel() {
        job?.cancel()
    }

    /// Status line for a finished run. Never says "Done" when frames were
    /// lost: partial failure names the shortfall, total failure is an error.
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
        if !lastExportedURLs.isEmpty {
            NSWorkspace.shared.activateFileViewerSelecting(lastExportedURLs)
        } else if let outputFolder {
            NSWorkspace.shared.activateFileViewerSelecting([outputFolder])
        }
    }

    // MARK: - Request builder

    private func buildRequest() -> ExtractionRequest? {
        guard let sourceURL, let outputFolder, let mode = currentMode else { return nil }
        // libwebp reuses the quality param as effort when lossless, so feed it
        // the effort value in that mode; everything else uses exportQuality.
        let isWebPLossless = exportFormat == .webp && exportLossless
        return ExtractionRequest(
            sourceURL: sourceURL,
            outputFolder: outputFolder,
            mode: mode,
            overlay: overlay,
            numbering: numbering,
            format: exportFormat,
            quality: isWebPLossless ? exportEffort : exportQuality,
            lossless: exportLossless
        )
    }
}
