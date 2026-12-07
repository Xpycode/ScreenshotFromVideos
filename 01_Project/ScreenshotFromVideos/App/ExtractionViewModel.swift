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
import Synchronization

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

/// One queued Manual capture. `frame` is the exact key of an indexed (MKV) clip's picture;
/// native captures keep only their time, as in 1.1.
struct ManualCapture: Equatable {
    let time: CMTime
    let frame: MediaFrame?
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

    // MARK: Indexed (MKV) clip
    /// Opens files the native AVFoundation path does not handle (MKV); nil keeps native only.
    @ObservationIgnored private let indexedBackend: (any MediaBackend)?
    /// The open indexed clip; nil for native clips.
    private(set) var indexedClip: (any IndexedMediaClip)?
    /// The indexed clip's frame index once its scan finished (drives the strip's exact cells).
    private(set) var indexedFrameIndex: MediaFrameIndex?
    /// 0...1 while the indexed clip's index is being scanned; nil otherwise.
    private(set) var indexedScanProgress: Double?
    /// A standing fact about the loaded clip, e.g. a cut-short recording (shown in the right pane).
    private(set) var clipNotice: String?
    /// Strip thumbnails for the indexed clip, read by their own reader.
    @ObservationIgnored private(set) var indexedThumbnailSource: (@Sendable () async throws -> any FrameSource)?
    @ObservationIgnored private var indexedOpenJob: Task<any MediaClip, Error>?
    @ObservationIgnored private var indexedScanJob: Task<Void, Never>?
    @ObservationIgnored private var playerEventsJob: Task<Void, Never>?
    @ObservationIgnored private var clipboardReader: Task<any FrameSource, Error>?
    /// The range endpoint previews' own reader (closed with the clip).
    @ObservationIgnored private var rangePreviewReader: Task<any FrameSource, Error>?
    @ObservationIgnored private let pasteboard: NSPasteboard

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
    /// The Manual queue in export order. Indexed clips carry each picture's exact key.
    private(set) var manualCaptures: [ManualCapture] = []
    /// The queued times (what export reads today). Setting it replaces the queue with time-only captures.
    var manualTimes: [CMTime] {
        get { manualCaptures.map(\.time) }
        set { manualCaptures = newValue.map { ManualCapture(time: $0, frame: nil) } }
    }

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

    /// `indexedBackend` opens the files it claims (the app passes the MKV backend); `pasteboard`
    /// receives Copy (tests pass a private named pasteboard, never the user's general one).
    init(sceneScanner: @escaping @Sendable (SourceFrameIndex, SceneScan.ProgressHandler) async -> SceneScan = SceneScan.scan(index:progress:),
         indexedBackend: (any MediaBackend)? = nil, pasteboard: NSPasteboard = .general) {
        self.sceneScanner = sceneScanner
        self.indexedBackend = indexedBackend
        self.pasteboard = pasteboard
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
            guard intervalUnit == .seconds ? intervalSeconds > 0 : intervalFrames > 0 else { return false }
            // An indexed clip needs its index, and a selection that yields at least one picture.
            return indexedClip == nil || previewFrameCount > 0
        case .manual:
            return !manualTimes.isEmpty && (indexedClip == nil || previewFrameCount > 0)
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
        if indexedClip != nil {
            // Exact ordinals: the count is the number of files export writes.
            guard let index = indexedFrameIndex, let mode = currentMode else { return 0 }
            return TimeListGenerator.count(for: mode, in: index, manual: manualCaptures.compactMap(\.frame))
        }
        guard let metadata, let mode = currentMode else { return 0 }
        return TimeListGenerator.count(for: mode, duration: metadata.duration, fps: metadata.nominalFrameRate)
    }

    // MARK: - Source loading

    /// True when `load` would open this file through the indexed (MKV) backend.
    func opensAsIndexedClip(_ url: URL) -> Bool {
        indexedBackend?.canOpen(url) ?? false
    }

    func load(_ url: URL) async {
        clear()
        let generation = clipGeneration
        statusMessage = "Loading…"
        if let indexedBackend, indexedBackend.canOpen(url) {
            await loadIndexed(url, backend: indexedBackend, generation: generation)
            return
        }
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

    /// Opens an indexed (MKV) clip: the first picture shows while the index scan runs, then the
    /// player, strip and queue get exact ordinals. Every callback checks the generation it was
    /// started for, so a late result from an earlier clip never touches this one.
    private func loadIndexed(_ url: URL, backend: any MediaBackend, generation: UUID) async {
        let task = Task { try await backend.open(url, generation: generation) }
        indexedOpenJob = task
        do {
            let opened = try await withTaskCancellationHandler {
                try await task.value
            } onCancel: { task.cancel() }
            guard clipGeneration == generation, !Task.isCancelled else {
                opened.close()
                return
            }
            indexedOpenJob = nil
            guard let clip = opened as? any IndexedMediaClip else {
                opened.close()
                throw MediaOpenError.unreadable("this file type has no frame index")
            }
            let player: any IndexedPlaybackController
            do {
                player = try clip.makeIndexedPlaybackController()
            } catch {
                clip.close()
                throw error
            }
            indexedClip = clip
            sourceURL = url
            metadata = VideoMetadata(indexed: clip.metadata)
            indexedThumbnailSource = { try await clip.makeFrameSource() }
            playback = player
            statusMessage = ""
            observePlayer(player, url: url, generation: generation)
            scanIndex(of: clip, player: player, url: url, generation: generation)
            prepareRangeIndex()
        } catch {
            guard clipGeneration == generation else { return }
            indexedOpenJob = nil
            if Task.isCancelled || error is CancellationError {
                statusMessage = ""
            } else {
                reportOpenFailure(url, error)
            }
        }
    }

    /// Message for a file that could not be opened, naming the file and the reason.
    static func openFailureMessage(_ url: URL, _ error: any Error) -> String {
        "Couldn’t open “\(url.lastPathComponent)”: \(error.localizedDescription)"
    }

    private func reportOpenFailure(_ url: URL, _ error: any Error) {
        let message = Self.openFailureMessage(url, error)
        lastError = message
        statusMessage = message
    }

    /// Files dropped or picked that no backend can open. The loaded clip stays as it is.
    func reportUnsupportedFiles(_ urls: [URL]) {
        guard let first = urls.first else { return }
        let others = urls.count > 1 ? " (and \(urls.count - 1) more)" : ""
        let message = "“\(first.lastPathComponent)”\(others) isn’t a video file Stills From Video can open."
        lastError = message
        statusMessage = message
    }

    private func scanIndex(of clip: any IndexedMediaClip, player: any IndexedPlaybackController,
                           url: URL, generation: UUID) {
        indexedScanProgress = 0
        let percent = ScanPercent()
        let publish: @MainActor @Sendable (Double) -> Void = { [weak self] value in
            guard let self, self.clipGeneration == generation, self.indexedFrameIndex == nil else { return }
            self.indexedScanProgress = value
        }
        indexedScanJob = Task { [weak self] in
            do {
                let index = try await clip.frameIndex { fraction in
                    // Reader thread: publish whole percents only, on the main actor, for this clip only.
                    guard let value = percent.advance(to: fraction) else { return }
                    Task { @MainActor in publish(value) }
                }
                guard let self, !Task.isCancelled, self.clipGeneration == generation else { return }
                player.setFrameIndex(index)
                self.indexedFrameIndex = index
                self.indexedScanProgress = nil
                if let metadata = self.metadata {
                    // The clip clock ends where the last readable picture ends.
                    self.metadata = metadata.withDuration(index.clipEnd.seconds)
                }
                self.manualCaptures = self.manualCaptures.map { capture in
                    guard let frame = capture.frame, frame.ordinal == nil,
                          let resolved = index.resolve(frame) else { return capture }
                    return ManualCapture(time: resolved.presentationTime, frame: resolved)
                }
                self.prepareRangeIndex()
                if let reason = clip.truncationReason {
                    self.clipNotice = "Cut short: \(reason). Showing the \(index.count) readable "
                        + "picture\(index.count == 1 ? "" : "s")."
                }
            } catch {
                guard let self, !Task.isCancelled, self.clipGeneration == generation,
                      !(error is CancellationError) else { return }
                self.indexedScanProgress = nil
                self.isIndexing = false
                self.indexError = error.localizedDescription
                let message = "Couldn’t index “\(url.lastPathComponent)”: \(error.localizedDescription)"
                self.lastError = message
                self.statusMessage = message
            }
        }
    }

    /// Surfaces a player failure (for example a file libmpv cannot decode) for this clip only.
    private func observePlayer(_ player: any PlaybackController, url: URL, generation: UUID) {
        playerEventsJob = Task { [weak self] in
            for await event in player.events() {
                guard let self, self.clipGeneration == generation else { return }
                if case .status(.failed(let reason)) = event {
                    let message = "“\(url.lastPathComponent)”: \(reason)"
                    self.lastError = message
                    self.statusMessage = message
                }
            }
        }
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
        indexedOpenJob?.cancel()
        indexedOpenJob = nil
        indexedScanJob?.cancel()
        indexedScanJob = nil
        playerEventsJob?.cancel()
        playerEventsJob = nil
        // Drops queued seeks and pauses, as before; the closed player publishes nothing more.
        playback?.close()
        // Closes every reader the clip made (strip, Copy, index scan); late reads are refused.
        indexedClip?.close()
        indexedClip = nil
        indexedFrameIndex = nil
        indexedScanProgress = nil
        indexedThumbnailSource = nil
        clipboardReader = nil
        rangePreviewReader = nil
        clipNotice = nil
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
        manualCaptures = []
        progress = nil
        statusMessage = ""
        lastError = nil
        isRunning = false
    }

    // MARK: - Range selection

    private func prepareRangeIndex() {
        guard tab == .ranges, let url = sourceURL, sourceFrameIndex == nil else { return }
        guard indexedClip == nil else {
            // MKV ranges reuse the clip's own index (scanned once); wait for it if it is still building.
            guard let media = indexedFrameIndex else {
                if indexedScanProgress != nil { isIndexing = true }
                return
            }
            isIndexing = false
            indexError = nil
            sourceFrameIndex = SourceFrameIndex(indexed: media, sourceURL: url)
            if sourceFrameIndex == nil { indexError = "The video has no readable pictures." }
            return
        }
        guard !isIndexing else { return }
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
        let report: SceneScan.ProgressHandler = { [weak self] count in
            guard let self, self.scanJob?.id == id else { return }
            self.scannedFrameCount = count
        }
        let indexed = indexedClip.flatMap { clip in indexedFrameIndex.map { (clip: clip, index: $0) } }
        let task = Task {
            let result: SceneScan
            if let indexed {
                // MKV: every picture through the clip's own in-order reader, on this clip's index.
                result = await SceneScan.scan(frames: indexed.index.frames,
                                              makeSource: { try await indexed.clip.makeFrameSource() },
                                              progress: report)
            } else {
                result = await sceneScanner(index, report)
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
        seek(playback, to: first)
        rangeNavigation = RangeNavigation(time: first.presentationTime)
    }

    /// Seeks to a range frame: an indexed clip by exact key (equal-PTS pictures stay distinct),
    /// a native clip by time as before.
    private func seek(_ playback: any PlaybackController, to frame: SourceFrameIndex.Frame) {
        if let media = indexedFrameIndex, media.frames.indices.contains(frame.ordinal) {
            playback.seek(to: media.frames[frame.ordinal])
        } else {
            playback.seek(to: frame.presentationTime)
        }
    }

    /// The picture a range mark refers to: the pending seek target if one is queued, otherwise the
    /// picture on screen. Never the clock, so a mark cannot land on a neighbour.
    private func indexedPlayheadFrame(_ playback: any PlaybackController,
                                      in media: MediaFrameIndex) -> SourceFrameIndex.Frame? {
        if let pending = playback.pendingSeekTime {
            return MediaRational(pending).flatMap(media.frame(at:))?.sourceFrame
        }
        return playback.presentedFrame.flatMap(media.resolve)?.sourceFrame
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
        let marked: SourceFrameIndex.Frame?
        if let media = indexedFrameIndex {
            marked = indexedPlayheadFrame(playback, in: media)
        } else {
            marked = index.frame(at: playhead)
        }
        guard let frame = marked else {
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
        seek(playback, to: index.frames[target])
    }

    /// Check the timestamp returned by AVFoundation so a neighboring frame is never labeled as this endpoint.
    func previewImage(for frame: SourceFrameIndex.Frame, generation: UUID) async throws -> CGImage {
        guard clipGeneration == generation, let url = sourceURL else { throw CancellationError() }
        if let clip = indexedClip, let media = indexedFrameIndex {
            guard media.frames.indices.contains(frame.ordinal),
                  media.frames[frame.ordinal].presentationTime == frame.presentationTime else {
                throw SourceFrameIndex.ReadError.incomplete
            }
            let reader = rangePreviewReader ?? Task { try await clip.makeFrameSource() }
            rangePreviewReader = reader
            let source: any FrameSource
            do {
                source = try await reader.value
            } catch {
                // A failed open is not kept: the next preview opens a fresh reader.
                if rangePreviewReader == reader { rangePreviewReader = nil }
                throw error
            }
            let image = try await source.image(for: media.frames[frame.ordinal],
                                               maxSize: CGSize(width: 384, height: 216))
            try Task.checkCancellation()
            guard clipGeneration == generation else { throw CancellationError() }
            return image
        }
        let generator = FrameExtractor.makeGenerator(for: AVURLAsset(url: url))
        generator.maximumSize = CGSize(width: 384, height: 216)
        let result = try await generator.image(at: frame.presentationTime)
        try Task.checkCancellation()
        guard clipGeneration == generation else { throw CancellationError() }
        guard result.actualTime == frame.presentationTime else { throw SourceFrameIndex.ReadError.incomplete }
        return result.image
    }

    // MARK: - Manual capture

    /// Q: queues the presented picture. Native keys carry the player clock exactly as before;
    /// indexed clips queue the presented key itself.
    func captureCurrentFrame() {
        guard let frame = playback?.presentedFrame else { return }
        if indexedClip != nil {
            captureFrame(frame)
        } else {
            insertManualTime(frame.presentationTime)
        }
    }

    func captureFrame(at time: CMTime) {
        insertManualTime(time)
    }

    /// Command-click on an exact thumbnail, or Q on an indexed clip: queues that picture's key.
    /// A key from another clip generation (a stale cell or callback) is ignored.
    func captureFrame(_ frame: MediaFrame) {
        guard frame.generation == clipGeneration else { return }
        let key = indexedFrameIndex?.resolve(frame) ?? frame
        insertManualTime(key.presentationTime, frame: key)
    }

    // Sorted insert: the right-pane list is a destination preview, so its
    // row order must match what export writes to disk (which sorts ascending
    // in TimeListGenerator before ordered decoding).
    private func insertManualTime(_ time: CMTime, frame: MediaFrame? = nil) {
        // An exact key was already validated against the index; only native times go through the
        // 600-tick conversion.
        guard let metadata,
              frame != nil || TimeListGenerator.convertedManualTime(time, duration: metadata.duration) != nil else {
            statusMessage = "Cannot capture here — choose a time before the end of the video"
            return
        }
        if let frame {
            // Exact keys dedupe by picture: equal-PTS pictures stay distinct by ordinal.
            if manualCaptures.contains(where: { $0.frame == frame }) { return }
        } else if manualTimes.contains(time) {
            return
        }
        let seconds = CMTimeGetSeconds(time)
        let i = manualCaptures.firstIndex {
            let other = CMTimeGetSeconds($0.time)
            if other != seconds { return other > seconds }
            guard let mine = frame?.ordinal, let theirs = $0.frame?.ordinal else { return false }
            return theirs > mine
        } ?? manualCaptures.count
        manualCaptures.insert(ManualCapture(time: time, frame: frame), at: i)
    }

    func removeManualTime(at index: Int) {
        guard manualCaptures.indices.contains(index) else { return }
        manualCaptures.remove(at: index)
    }

    // MARK: - Clipboard

    /// Renders the presented frame at full resolution and puts it on the
    /// general pasteboard (⌘C). The Task inherits this @MainActor context and
    /// the generator decodes off-thread internally, so no Sendable boundary is
    /// crossed in our code. Tolerance is .zero so the copied pixels match the
    /// frame the playhead is on — same contract as the export path.
    func copyCurrentFrameToClipboard() {
        guard let frame = playback?.presentedFrame, let url = sourceURL else { return }
        let generation = clipGeneration
        if let clip = indexedClip {
            copyIndexedFrame(frame, of: clip, url: url, generation: generation)
            return
        }
        let time = frame.presentationTime
        let pasteboard = self.pasteboard
        clipboardJob?.cancel()
        clipboardJob = Task {
            let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
            generator.appliesPreferredTrackTransform = true
            generator.requestedTimeToleranceBefore = .zero
            generator.requestedTimeToleranceAfter = .zero
            guard let result = try? await generator.image(at: time),
                  !Task.isCancelled, clipGeneration == generation else { return }
            let image = NSImage(cgImage: result.image, size: .zero)
            pasteboard.clearContents()
            pasteboard.writeObjects([image])
        }
    }

    /// Copy for an indexed clip: the presented key, decoded exactly at full resolution by the
    /// clip's own Copy reader (never the player's surface or clock). Waits for the index scan so
    /// a key shown before it finished resolves to its ordinal instead of starting a second scan.
    private func copyIndexedFrame(_ frame: MediaFrame, of clip: any IndexedMediaClip, url: URL, generation: UUID) {
        guard frame.generation == generation else { return }
        let reader = clipboardReader ?? Task { try await clip.makeFrameSource() }
        clipboardReader = reader
        let scan = indexedScanJob
        let pasteboard = self.pasteboard
        clipboardJob?.cancel()
        clipboardJob = Task { [weak self] in
            await scan?.value
            do {
                let source: any FrameSource
                do {
                    source = try await reader.value
                } catch {
                    // A failed open is not kept: the next Copy opens a fresh reader.
                    if let self, self.clipboardReader == reader { self.clipboardReader = nil }
                    throw error
                }
                let image = try await source.image(for: frame, maxSize: nil)
                guard let self, !Task.isCancelled, self.clipGeneration == generation else { return }
                pasteboard.clearContents()
                pasteboard.writeObjects([NSImage(cgImage: image, size: .zero)])
            } catch {
                guard let self, !Task.isCancelled, self.clipGeneration == generation,
                      !(error is CancellationError) else { return }
                let message = "Couldn’t copy the frame from “\(url.lastPathComponent)”: \(error.localizedDescription)"
                self.lastError = message
                self.statusMessage = message
            }
        }
    }

    // MARK: - Extraction lifecycle

    func startExtraction() {
        guard canExport, let outputFolder, let sourceURL else { return }
        let request: ExportJob
        // Indexed (MKV) clips export exact keys read by their own reader, never the 600-tick clock.
        let indexed = indexedClip.flatMap { clip in indexedFrameIndex.map { (clip: clip, index: $0) } }
        if indexedClip != nil && indexed == nil { return }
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
            let standard = ExtractionRequest(
                sourceURL: sourceURL, outputFolder: outputFolder, mode: mode, overlay: overlay,
                numbering: numbering, format: exportFormat, quality: encodingQuality, lossless: exportLossless
            )
            if let indexed {
                guard let selection = TimeListGenerator.selection(for: mode, in: indexed.index,
                                                                  manual: manualCaptures.compactMap(\.frame)) else {
                    let message = "The interval isn’t a positive number this video can sample."
                    lastError = message
                    statusMessage = message
                    return
                }
                guard selection.unresolved.isEmpty else {
                    let count = selection.unresolved.count
                    let message = "\(count) queued picture\(count == 1 ? "" : "s") no longer match this video. Remove and queue again."
                    lastError = message
                    statusMessage = message
                    return
                }
                request = .exact(standard, ExactExport(selection: selection, written: WrittenFiles()))
            } else {
                request = .standard(standard)
            }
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
                    if let indexed {
                        let clip = indexed.clip
                        outcome = try await ExtractionPipeline.run(grouped, frames: indexed.index.frames,
                                                                   makeSource: { try await clip.makeFrameSource() },
                                                                   onProgress: onProgress)
                    } else {
                        outcome = try await ExtractionPipeline.run(grouped, onProgress: onProgress)
                    }
                case .exact(let standard, let exact):
                    let clip = indexed?.clip
                    outcome = try await ExtractionPipeline.run(
                        standard, frames: exact.selection.frames, labelTimes: exact.labelTimes,
                        makeSource: {
                            guard let clip else { throw MediaReadError.closed }
                            return try await clip.makeFrameSource()
                        },
                        dependencies: exact.dependencies(),
                        onProgress: onProgress)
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
                } else if case .exact(_, let exact) = request {
                    // The pipeline throws on cancellation; the write log keeps the files that did land.
                    let files = exact.written.urls
                    lastExportedURLs = files
                    let counts = "\(files.count) of \(exact.selection.count) written"
                    if error is CancellationError {
                        statusMessage = "Cancelled — \(counts); completed files remain on disk"
                    } else {
                        lastError = error.localizedDescription
                        statusMessage = "Failed: \(error.localizedDescription) (\(counts))"
                    }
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
        /// Interval or Manual on an indexed clip: exact pictures in output order.
        case exact(ExtractionRequest, ExactExport)
    }

    /// Thread-safe record of the files an export wrote, kept even when cancellation ends the run
    /// by throwing (the pipeline's outcome is lost then).
    private final class WrittenFiles: Sendable {
        private let files = Mutex<[URL]>([])
        func append(_ url: URL) { files.withLock { $0.append(url) } }
        var urls: [URL] { files.withLock { $0 } }
    }

    private struct ExactExport: Sendable {
        let selection: OrdinalSelection
        let written: WrittenFiles

        /// Per entry: the instant a Seconds sample asked for, else the picture's own time. Names and
        /// overlays use it, so repeated samples of a held picture stay distinct.
        var labelTimes: [CMTime] {
            selection.entries.map { $0.sampleTime?.cmTime ?? $0.frame.presentationTime }
        }

        /// The standard naming, overlay and write steps with exact source ordinals (`{frame}`),
        /// millisecond-exact labels, and a record of every file written.
        func dependencies() -> ExtractionPipeline.Dependencies {
            var dependencies = ExtractionPipeline.Dependencies()
            let ordinals = selection.entries.map { $0.frame.ordinal }
            dependencies.expandName = { request, position, time, fps in
                guard request.numbering.enabled else {
                    return TimestampFormatter.sourceString(from: time).replacingOccurrences(of: ":", with: "-")
                }
                return request.numbering.templater.filename(
                    originalName: request.sourceURL.deletingPathExtension().lastPathComponent,
                    index: position, time: time, fps: fps, sourceOrdinal: ordinals[position])
            }
            let baseWrite = dependencies.write
            let written = self.written
            dependencies.write = { image, url, request in
                try baseWrite(image, url, request)
                written.append(url)
            }
            return dependencies
        }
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

extension VideoMetadata {
    /// The native metadata shape for an indexed clip (display size after orientation and pixel
    /// aspect). The nominal rate is display only; MKV keys never use it.
    init(indexed meta: MediaMetadata) {
        let seconds = meta.duration?.seconds ?? 0
        let rate = meta.nominalFrameRate.map(Float.init) ?? 0
        self.init(duration: seconds.isFinite && seconds > 0 ? seconds : 0,
                  width: meta.displayWidth, height: meta.displayHeight,
                  nominalFrameRate: rate.isFinite && rate > 0 ? rate : 30,
                  minimumFrameDuration: nil, lastNominalFrame: nil)
    }

    func withDuration(_ seconds: Double) -> VideoMetadata {
        VideoMetadata(duration: seconds, width: width, height: height, nominalFrameRate: nominalFrameRate,
                      minimumFrameDuration: minimumFrameDuration, lastNominalFrame: lastNominalFrame)
    }
}

/// Turns a reader's fractional progress into whole percents, each published once (thread-safe).
private final class ScanPercent: Sendable {
    private let last = Mutex(-1)

    /// The new value when `fraction` reaches a whole percent not yet published; nil otherwise.
    func advance(to fraction: Double) -> Double? {
        let percent = Int((min(max(fraction, 0), 1) * 100).rounded(.down))
        let published = last.withLock { last -> Bool in
            guard percent > last else { return false }
            last = percent
            return true
        }
        return published ? Double(percent) / 100 : nil
    }
}
