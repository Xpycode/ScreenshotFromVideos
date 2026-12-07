//
//  MKVPlaybackController.swift
//  ScreenshotFromVideos
//
//  The MKV player (direct-MKV task 2.2): patched libmpv rendering through OpenGL into IOSurfaces
//  that a layer shows, keyed only by the drawn-frame tag of each render call. Ported from the
//  experiment's adapter (scripts/tests/mkv-spike/player/mkv_player.c).
//
//  Threads:
//  - main actor: this controller, libmpv events (wakeup callback hops here), transport, publishing.
//  - render queue (MKVPlaybackRenderer): the GL context and every render call.
//  - libmpv's own threads: only schedule work through the two callbacks; a callback that arrives
//    after `close()` (or for a closed generation) finds the core closed and does nothing.
//
//  Identity: a picture's key comes from the drawn-frame tag's PTS through the reader's index
//  (`setFrameIndex`), never from a seek target, `time-pos` or a render deadline. A REDRAW is a
//  presentation like any other; whether the picture changed is judged by frame_id and PTS.
//

import AppKit
import CoreMedia
import Foundation
import IOSurface
import MediaStackC
import MKVPlayerShim
import os
import Synchronization

/// One libmpv video track as listed in `track-list`.
struct MKVPlayerVideoTrack: Equatable, Sendable {
    let id: Int
    let codec: String
    /// `demux-w` / `demux-h`: the container's pixel size (nil when libmpv reports none).
    let width: Int?
    let height: Int?
    /// Cover art or a still image.
    let isPicture: Bool
}

enum MKVTrackMatch {
    struct Failure: Error, Equatable {
        let reason: String
    }

    /// The libmpv track id for the reader's verified track. Both demuxers list TrackEntries in file
    /// order, so the n-th non-picture video track is the same track in each; the codec and coded size
    /// must also agree, otherwise the mapping is refused rather than guessed.
    /// With a single moving-picture track there is nothing to confuse it with, so only the codec must
    /// agree; the size check (container PixelWidth/Height against the reader's size) only arbitrates
    /// between several tracks, so an unusual container size can't refuse an ordinary recording.
    static func select(from tracks: [MKVPlayerVideoTrack], position: Int?, codecName: String,
                       codedWidth: Int?, codedHeight: Int?) -> Result<Int, Failure> {
        guard let position else {
            return .failure(Failure(reason: "the reader reported no picture-track position"))
        }
        let pictures = tracks.filter { !$0.isPicture }
        guard position >= 0, position < pictures.count else {
            return .failure(Failure(reason: "libmpv lists \(pictures.count) moving-picture tracks, the reader's "
                                            + "track is number \(position + 1)"))
        }
        let track = pictures[position]
        guard track.codec.lowercased() == codecName.lowercased() else {
            return .failure(Failure(reason: "picture track \(position + 1) is \(track.codec) in libmpv, "
                                            + "\(codecName) in the reader"))
        }
        if pictures.count == 1 { return .success(track.id) }
        guard let codedWidth, let codedHeight else {
            return .failure(Failure(reason: "the reader reported no picture size to tell \(pictures.count) "
                                            + "moving-picture tracks apart"))
        }
        guard track.width == codedWidth, track.height == codedHeight else {
            let size = "\(track.width.map(String.init) ?? "?")x\(track.height.map(String.init) ?? "?")"
            return .failure(Failure(reason: "picture track \(position + 1) is \(size) in libmpv, "
                                            + "\(codedWidth)x\(codedHeight) in the reader"))
        }
        return .success(track.id)
    }
}

/// What one presentation showed, for the Debug surface test mode and the headless tests.
struct MKVPresentationInfo {
    let sequence: UInt64
    /// The pixels now on the surface (valid while the observer runs).
    let surface: IOSurfaceRef
    let tagFlags: UInt64
    let frameID: UInt64
    let tagPTS: Double
    /// The key reported after this presentation (nil: unresolved, see `unresolvedReason`).
    let key: MediaFrame?
    let unresolvedReason: String?
    /// libmpv's `pause` when the presentation was published (logging only, never identity).
    let paused: Bool
    let renderedAt: UInt64
    let publishedAt: UInt64

    var hasPicture: Bool { tagFlags & MKVPS_DRAWN_PICTURE != 0 }
    var flagsDescription: String {
        var text = [CChar](repeating: 0, count: 96)
        mkvps_flags_string(tagFlags, &text, text.count)
        return text.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
    }
}

/// Facts libmpv reported about the clip, for logs and evidence.
struct MKVPlaybackDiagnostics: Sendable {
    /// libmpv's per-type track id chosen for the verified FFmpeg stream.
    var mpvTrackID: Int?
    /// Video tracks libmpv saw: "id=… ff-index=… codec=… albumart=… default=…".
    var videoTracks: [String] = []
    /// libmpv's own default choice among the video tracks (ff-index), for comparison only.
    var mpvDefaultFFIndex: Int?
    /// `video-params/rotate` (degrees clockwise, as libmpv applies it) and the display size libmpv renders.
    var rotate: Int?
    var displayWidth: Int?
    var displayHeight: Int?
    var hardwareDecoder: String?
    var demuxerStartTime: Double?
}

@MainActor
final class MKVPlaybackController: PlaybackController {
    let generation: UUID
    let url: URL
    let metadata: MediaMetadata

    private(set) var status: PlaybackStatus = .loading
    private(set) var presentedFrame: MediaFrame?
    private(set) var currentTime: CMTime = .zero
    private(set) var duration: CMTime
    private(set) var isSeeking = false
    private(set) var frameIndex: MediaFrameIndex?

    /// The latest requested target while a seek or indexed step is unsettled: the target
    /// picture's PTS when the index named it, otherwise the requested clip-clock time. Relative
    /// input (held arrows, jumps, range marks) anchors here; it is never the presented key.
    var pendingSeekTime: CMTime? { isSeeking ? seekTargetTime : nil }
    private var seekTargetTime: CMTime?
    private(set) var diagnostics = MKVPlaybackDiagnostics()

    var rate: Float { paused ? 0 : Float(speed) }
    var view: NSView { surfaceView }

    /// Called inside the Core Animation transaction that shows each presentation (test/evidence hook).
    var presentationObserver: ((MKVPresentationInfo) -> Void)?
    /// Why the presented key is nil, when it is.
    private(set) var unresolvedReason: String?

    private let core: MKVPlaybackCore
    private let renderer: MKVPlaybackRenderer
    private let surfaceView = MKVPlaybackSurfaceView()
    private let log: @Sendable (String) -> Void

    private var paused = true
    private var speed = 1.0
    private var continuations: [UUID: AsyncStream<PlaybackEvent>.Continuation] = [:]
    private var displayedSurface: IOSurfaceRef?
    private var lastDrawnPTS: Int64?
    private var lastHasPicture = false

    // Seek coalescing: one restart-producing libmpv command at a time; the latest request waits.
    private enum Operation {
        /// Exact seek to `seconds` on the clip clock; `ordinal` is the indexed target, when known.
        case seek(seconds: Double, ordinal: Int?)
        case backStep
        case forwardStep
    }
    private var operationInFlight = true  // the initial load settles with the first playback restart
    private var pendingOperation: Operation?
    private var targetOrdinal: Int?
    /// Set by `setRate` while its re-seek is unsettled: playback resumes when the seek restarts.
    /// Any explicit play, pause or step cancels it.
    private var resumeAfterSeek = false
    private var requestedSpeed = 1.0
    private var operationSerial = 0

    /// Opens `url` for one clip generation and starts libmpv paused on the verified stream
    /// (matched to libmpv's track by picture-track position and size, see `MKVTrackMatch`). Throws when
    /// libmpv cannot be set up, an isolation option is refused, or the bundled libmpv is not the
    /// patched build. Loading continues asynchronously; failures then appear as `.failed`.
    init(url: URL, generation: UUID, metadata: MediaMetadata,
         configuration: MKVPlaybackConfiguration = .standard) throws {
        self.url = url
        self.generation = generation
        self.metadata = metadata
        duration = metadata.duration ?? .invalid
        let logger = Logger(subsystem: "com.lucesumbrarum.ScreenshotFromVideos", category: "MKVPlayback")
        let sink = configuration.log
        let log: @Sendable (String) -> Void = { line in
            logger.debug("\(line, privacy: .public)")
            sink?(line)
        }
        self.log = log

        guard url.isFileURL, url.path.hasPrefix("/") else {
            throw MediaOpenError.unreadable("the MKV player opens local files only")
        }
        guard let mpv = mpv_create() else { throw MediaOpenError.unreadable("libmpv could not be created") }
        var refused: [String] = []
        for option in MKVPlaybackOptions.options(for: configuration) {
            let rc = mpv_set_option_string(mpv, option.name, option.value)
            if rc == MPV_ERROR_OPTION_NOT_FOUND.rawValue && option.compiledOutIsFine {
                log("option \(option.name) absent from this libmpv build (feature compiled out): ok")
            } else if rc < 0 {
                log("option \(option.name)=\(option.value) refused: \(String(cString: mpv_error_string(rc)))")
                if option.required { refused.append(option.name) }
            }
        }
        guard refused.isEmpty else {
            mpv_terminate_destroy(mpv)
            throw MediaOpenError.unreadable("libmpv refused required options: \(refused.joined(separator: ", "))")
        }
        let initialized = mpv_initialize(mpv)
        guard initialized >= 0 else {
            mpv_terminate_destroy(mpv)
            throw MediaOpenError.unreadable("libmpv could not start: \(String(cString: mpv_error_string(initialized)))")
        }
        mpv_request_log_messages(mpv, "warn")
        mpv_observe_property(mpv, 1, "time-pos", MPV_FORMAT_DOUBLE)
        mpv_observe_property(mpv, 2, "pause", MPV_FORMAT_FLAG)
        mpv_observe_property(mpv, 3, "speed", MPV_FORMAT_DOUBLE)
        mpv_hook_add(mpv, 0, "on_preloaded", 0)

        let core = MKVPlaybackCore(mpv: mpv, generation: generation)
        self.core = core
        let renderer: MKVPlaybackRenderer
        do {
            renderer = try MKVPlaybackRenderer(
                mpv: mpv, width: metadata.displayWidth, height: metadata.displayHeight, log: log,
                onPresentation: { [core] presentation in
                    // Render queue → main actor, in order. A closed core drops it (stale generation).
                    DispatchQueue.main.async {
                        MainActor.assumeIsolated { core.presentationHandler?(presentation) }
                    }
                })
        } catch {
            core.shutdown(renderer: nil)
            throw error
        }
        self.renderer = renderer

        core.eventHandler = { [weak self] in self?.drainEvents() }
        core.presentationHandler = { [weak self, weak renderer] presentation in
            guard let self, !self.core.isClosed else {
                renderer?.unpin(presentation.surface)
                return
            }
            self.publish(presentation)
        }
        core.installWakeupCallback()

        log("open generation \(generation) stream \(metadata.streamIndex) tb \(metadata.timeBase) "
            + "\(metadata.displayWidth)x\(metadata.displayHeight) codec \(metadata.codecName)")
        let loaded = core.command(["loadfile", url.path, "replace"])
        guard loaded >= 0 else {
            let reason = String(cString: mpv_error_string(loaded))
            core.shutdown(renderer: renderer)
            throw MediaOpenError.unreadable("libmpv could not load the file: \(reason)")
        }
    }

    deinit {
        // Normally `close()` already ran; this only releases libmpv if the owner forgot.
        core.shutdown(renderer: renderer)
    }

    // MARK: - Index

    /// The reader's presentation-order index for this generation and stream. From now on the
    /// presented key carries its ordinal. Indices for another generation, stream or time base are ignored.
    func setFrameIndex(_ index: MediaFrameIndex) {
        guard !core.isClosed else { return }
        guard index.generation == generation, index.streamIndex == metadata.streamIndex,
              index.timeBase == metadata.timeBase else {
            log("index ignored: generation/stream/time base does not match this player")
            return
        }
        frameIndex = index
        duration = index.displayEndTime
        log("index set: \(index.count) pictures, end \(index.displayEnd)")
        republishKey()
    }

    // MARK: - Transport

    func play() {
        resumeAfterSeek = false
        setPause(false)
    }

    func pause() {
        resumeAfterSeek = false
        setPause(true)
    }

    @discardableResult
    func setRate(_ rate: Float) -> Bool {
        guard rate.isFinite, !core.isClosed else { return false }
        if rate == 0 {
            pause()
            return true
        }
        // Reverse playback (J) is not offered: libmpv's backward playback demuxes the whole clip.
        guard rate > 0, rate <= 100 else { return false }
        var value = Double(rate)
        let rc = core.withHandle { mpv_set_property($0, "speed", MPV_FORMAT_DOUBLE, &value) } ?? -1
        guard rc >= 0 else { return false }
        let changed = value != requestedSpeed
        requestedSpeed = value
        // libmpv keeps the frame timer it computed at the old speed until the next seek, so a
        // changed speed shows the first interval at the old pace (3.2: 0.5x first interval 506 ms
        // instead of 1,003 ms). Pause, seek exactly to the picture on screen (or to the latest
        // requested target, so a pending seek is not overridden), and play on once that seek settles.
        if changed, let index = frameIndex,
           let anchor = targetOrdinal ?? presentedFrame?.ordinal, index.frames.indices.contains(anchor) {
            setPause(true)
            resumeAfterSeek = true
            let frame = index.frames[anchor]
            seekTargetTime = frame.presentationTime
            enqueue(.seek(seconds: MKVPlaybackKey.seekSeconds(for: frame), ordinal: anchor))
            return true
        }
        setPause(false)
        return true
    }

    func seek(to time: CMTime) {
        guard !core.isClosed, let clipTime = MediaRational(time) else { return }
        if let index = frameIndex, let first = index.frames.first, let last = index.frames.last {
            // The picture held at that instant; the leading gap shows the first picture, the
            // endpoint and beyond the last.
            let frame = index.frame(at: clipTime) ?? (clipTime < first.clipTime ? first : last)
            seekTargetTime = frame.presentationTime
            enqueue(.seek(seconds: MKVPlaybackKey.seekSeconds(for: frame), ordinal: frame.ordinal))
        } else {
            // Without the index libmpv decides: the first picture at or after the time.
            seekTargetTime = clipTime.cmTime ?? time
            enqueue(.seek(seconds: clipTime.seconds, ordinal: nil))
        }
    }

    func seek(to frame: MediaFrame) {
        guard !core.isClosed, frame.generation == generation, frame.streamIndex == metadata.streamIndex,
              frame.timeBase == metadata.timeBase else {
            log("seek(to frame) ignored: key belongs to another generation, stream or time base")
            return
        }
        if let index = frameIndex {
            guard let resolved = index.resolve(frame) else {
                log("seek(to frame) ignored: \(frame) is not in the index")
                return
            }
            seekTargetTime = resolved.presentationTime
            enqueue(.seek(seconds: MKVPlaybackKey.seekSeconds(for: resolved), ordinal: resolved.ordinal))
        } else {
            seekTargetTime = frame.presentationTime
            enqueue(.seek(seconds: MKVPlaybackKey.seekSeconds(for: frame), ordinal: nil))
        }
    }

    func step(by delta: Int) {
        guard !core.isClosed, delta != 0 else { return }
        pause()
        if let index = frameIndex, index.count > 0 {
            // Relative to the latest requested target, so repeated steps during a seek accumulate.
            guard let anchor = targetOrdinal ?? presentedFrame?.ordinal else { return }
            let target = min(max(anchor + delta, 0), index.count - 1)
            guard target != anchor else { return }
            let frame = index.frames[target]
            seekTargetTime = frame.presentationTime
            enqueue(.seek(seconds: MKVPlaybackKey.seekSeconds(for: frame), ordinal: target))
        } else {
            // libmpv steps relative to its own position; there is no target time to anchor on.
            seekTargetTime = nil
            enqueue(delta > 0 ? .forwardStep : .backStep)
        }
    }

    func events() -> AsyncStream<PlaybackEvent> {
        let id = UUID()
        let (stream, continuation) = AsyncStream<PlaybackEvent>.makeStream()
        continuation.yield(.status(status))
        continuation.yield(.presented(presentedFrame))
        continuation.yield(.time(currentTime))
        continuation.yield(.rate(rate))
        continuation.yield(.seeking(isSeeking))
        if core.isClosed {
            continuation.finish()
            return stream
        }
        continuations[id] = continuation
        continuation.onTermination = { [weak self] _ in
            Task { @MainActor in self?.continuations[id] = nil }
        }
        return stream
    }

    func close() {
        guard !core.isClosed else { return }
        log("close generation \(generation)")
        // Callbacks from libmpv or the render queue that arrive from now on find the core closed.
        core.shutdown(renderer: renderer)
        surfaceView.show(nil)
        if let displayedSurface { renderer.unpin(displayedSurface) }
        displayedSurface = nil
        presentationObserver = nil
        setStatus(.closed)
        for continuation in continuations.values { continuation.finish() }
        continuations.removeAll()
    }

    // MARK: - Test and evidence hooks

    /// The experiment's presentation barrier: while held the surface keeps its picture and no
    /// render call is made, so a seek can be pending with the old picture still on screen.
    func setPresentationHold(_ held: Bool) {
        guard !core.isClosed else { return }
        renderer.setHold(held)
    }

    /// One render call even without a new frame (a redraw of the current picture).
    func requestRedraw() {
        guard !core.isClosed else { return }
        renderer.requestRedraw()
    }

    /// libmpv's `time-pos` mapped through the index: what a clock-keyed player would report.
    /// Evidence only (it is wrong during held seeks and playback); never used for identity.
    var clockKeyForComparison: MediaFrame? {
        guard let index = frameIndex, let time = MediaRational(currentTime) else { return nil }
        return index.frame(at: time)
    }

    // MARK: - Private

    private func enqueue(_ operation: Operation) {
        if case .seek(_, let ordinal) = operation { targetOrdinal = ordinal }
        if case .forwardStep = operation, !operationInFlight {
            issue(operation)
            return
        }
        if !isSeeking {
            isSeeking = true
            emit(.seeking(true))
        }
        if operationInFlight {
            pendingOperation = operation  // the latest request wins
        } else {
            issue(operation)
        }
    }

    private func issue(_ operation: Operation) {
        let rc: Int32
        switch operation {
        case .seek(let seconds, _):
            rc = core.command(["seek", String(format: "%.9f", seconds), "absolute+exact"])
            log("seek \(String(format: "%.6f", seconds)) absolute+exact -> \(rc)")
        case .backStep:
            rc = core.command(["frame-back-step"])
            log("frame-back-step -> \(rc)")
        case .forwardStep:
            rc = core.command(["frame-step"])
            log("frame-step -> \(rc)")
            if !operationInFlight { settleIfIdle() }
            return
        }
        if rc < 0 {
            settle()
            return
        }
        operationInFlight = true
        operationSerial += 1
        let serial = operationSerial
        // Watchdog: a seek that never reports a playback restart must not block later requests.
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, !self.core.isClosed, self.operationInFlight, self.operationSerial == serial else { return }
                self.log("seek watchdog: no playback restart after 5 s")
                self.settle()
            }
        }
    }

    /// The command in flight finished (libmpv restarted playback): run the latest pending request.
    private func settle() {
        if let next = pendingOperation {
            pendingOperation = nil
            operationInFlight = false
            if case .forwardStep = next {
                issue(next)
                settleIfIdle()
            } else {
                issue(next)
            }
            return
        }
        operationInFlight = false
        if resumeAfterSeek {
            resumeAfterSeek = false
            setPause(false)
        }
        settleIfIdle()
    }

    private func settleIfIdle() {
        guard !operationInFlight, pendingOperation == nil, isSeeking else { return }
        isSeeking = false
        seekTargetTime = nil
        emit(.seeking(false))
    }

    private func setPause(_ pause: Bool) {
        var flag: Int32 = pause ? 1 : 0
        _ = core.withHandle { mpv_set_property($0, "pause", MPV_FORMAT_FLAG, &flag) }
    }

    private func setStatus(_ new: PlaybackStatus) {
        guard status != new else { return }
        if status == .closed { return }
        status = new
        emit(.status(new))
    }

    private func emit(_ event: PlaybackEvent) {
        for continuation in continuations.values { continuation.yield(event) }
    }

    /// Shows one presentation and publishes its key in the same Core Animation transaction.
    private func publish(_ presentation: MKVPlaybackRenderer.Presentation) {
        guard presentation.isFilled else {
            renderer.unpin(presentation.surface)
            log("render call without the drawn-frame tag (FILLED unset): not the patched libmpv")
            setStatus(.failed("The bundled libmpv did not report the drawn picture."))
            return
        }
        guard presentation.tag.render_rc >= 0 else {
            renderer.unpin(presentation.surface)
            log("render call failed: \(presentation.tag.render_rc)")
            return
        }
        let resolution = resolve(presentation)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        surfaceView.show(presentation.surface)
        lastHasPicture = presentation.hasPicture
        lastDrawnPTS = resolution.pts
        if targetOrdinal != nil, !operationInFlight, pendingOperation == nil,
           (try? resolution.key.get())?.ordinal != nil {
            targetOrdinal = nil
        }
        let key = try? resolution.key.get()
        let reason: String? = switch resolution.key {
        case .success: nil
        case .failure(let unresolved): unresolved.description
        }
        if let presentationObserver {
            presentationObserver(MKVPresentationInfo(
                sequence: presentation.sequence, surface: presentation.surface, tagFlags: presentation.tag.flags,
                frameID: presentation.tag.frame_id, tagPTS: presentation.tag.pts, key: key, unresolvedReason: reason,
                paused: paused, renderedAt: presentation.renderedAt,
                publishedAt: DispatchTime.now().uptimeNanoseconds))
        }
        CATransaction.commit()

        if let displayedSurface, displayedSurface !== presentation.surface { renderer.unpin(displayedSurface) }
        displayedSurface = presentation.surface
        setPresented(key, reason: reason)
        if presentation.hasPicture, status == .loading { setStatus(.ready) }
    }

    private func resolve(_ presentation: MKVPlaybackRenderer.Presentation)
        -> (pts: Int64?, key: Result<MediaFrame, MKVPlaybackKey.Unresolved>) {
        let tag = presentation.tag
        guard tag.flags & MKVPS_DRAWN_PICTURE != 0 else { return (nil, .failure(.noPicture)) }
        guard tag.flags & MKVPS_DRAWN_PTS != 0 else { return (nil, .failure(.noTimestamp)) }
        guard let pts = MKVPlaybackKey.ticks(seconds: tag.pts, timeBase: metadata.timeBase) else {
            return (nil, .failure(.offGrid(tag.pts)))
        }
        return (pts, MKVPlaybackKey.key(pts: pts, generation: generation, metadata: metadata, index: frameIndex))
    }

    /// Re-resolves the picture on screen after the index arrived (same tag, now with an ordinal).
    private func republishKey() {
        guard lastHasPicture, let pts = lastDrawnPTS else { return }
        switch MKVPlaybackKey.key(pts: pts, generation: generation, metadata: metadata, index: frameIndex) {
        case .success(let key): setPresented(key, reason: nil)
        case .failure(let reason): setPresented(nil, reason: reason.description)
        }
    }

    private func setPresented(_ key: MediaFrame?, reason: String?) {
        unresolvedReason = reason
        guard key != presentedFrame else { return }
        presentedFrame = key
        emit(.presented(key))
    }

    // MARK: - libmpv events (main actor)

    private func drainEvents() {
        while let mpv = core.handle {
            guard let event = mpv_wait_event(mpv, 0) else { return }
            let id = event.pointee.event_id
            if id == MPV_EVENT_NONE { return }
            handle(event.pointee, mpv: mpv)
            if core.isClosed { return }
        }
    }

    private func handle(_ event: mpv_event, mpv: OpaquePointer) {
        switch event.event_id {
        case MPV_EVENT_HOOK:
            let hook = event.data.assumingMemoryBound(to: mpv_event_hook.self).pointee
            if String(cString: hook.name) == "on_preloaded" { selectVideoTrack(mpv) }
            mpv_hook_continue(mpv, hook.id)
        case MPV_EVENT_FILE_LOADED:
            verifySelectedTrack(mpv)
        case MPV_EVENT_VIDEO_RECONFIG:
            readVideoParameters(mpv)
        case MPV_EVENT_PLAYBACK_RESTART:
            // A seek (or the load) settled. Render once more: libmpv may have promoted a frame
            // without asking for a render, and only a redraw shows it.
            renderer.requestRedraw()
            settle()
        case MPV_EVENT_END_FILE:
            let end = event.data.assumingMemoryBound(to: mpv_event_end_file.self).pointee
            if end.reason == MPV_END_FILE_REASON_ERROR {
                let reason = String(cString: mpv_error_string(end.error))
                log("end-file with error: \(reason)")
                setStatus(.failed("Playback failed: \(reason)"))
            }
        case MPV_EVENT_PROPERTY_CHANGE:
            let property = event.data.assumingMemoryBound(to: mpv_event_property.self).pointee
            propertyChanged(property)
        case MPV_EVENT_LOG_MESSAGE:
            let message = event.data.assumingMemoryBound(to: mpv_event_log_message.self).pointee
            let text = String(cString: message.text).trimmingCharacters(in: .newlines)
            log("mpv[\(String(cString: message.prefix))/\(String(cString: message.level))] \(text)")
        default:
            break
        }
    }

    private func propertyChanged(_ property: mpv_event_property) {
        let name = String(cString: property.name)
        switch (name, property.format) {
        case ("time-pos", MPV_FORMAT_DOUBLE):
            let seconds = property.data.assumingMemoryBound(to: Double.self).pointee
            let time = clipTime(seconds: seconds)
            if time != currentTime {
                currentTime = time
                emit(.time(time))
            }
        case ("pause", MPV_FORMAT_FLAG):
            let before = rate
            paused = property.data.assumingMemoryBound(to: Int32.self).pointee != 0
            if rate != before { emit(.rate(rate)) }
        case ("speed", MPV_FORMAT_DOUBLE):
            let before = rate
            speed = property.data.assumingMemoryBound(to: Double.self).pointee
            if rate != before { emit(.rate(rate)) }
        default:
            break
        }
    }

    /// Seconds on the clip clock as a CMTime on the stream's tick grid (display only, not a key).
    private func clipTime(seconds: Double) -> CMTime {
        let base = metadata.timeBase
        let ticks = (seconds * Double(base.denominator) / Double(base.numerator)).rounded()
        guard ticks.isFinite, let value = Int64(exactly: ticks), let time = base.time(ticks: value) else {
            return CMTime(seconds: seconds, preferredTimescale: base.denominator)
        }
        return time
    }

    /// on_preloaded: before libmpv selects tracks or creates decoders, pick the libmpv video track that
    /// is the reader's verified one: the same position among the moving-picture tracks, with the same
    /// codec and coded size. libmpv's `ff-index` is not FFmpeg's stream index (the two demuxers count
    /// unknown track types differently), so it is logged but never used to choose.
    private func selectVideoTrack(_ mpv: OpaquePointer) {
        let count = Int(MKVPlaybackCore.int64(mpv, "track-list/count") ?? 0)
        var candidates: [MKVPlayerVideoTrack] = []
        var tracks: [String] = []
        var defaultFFIndex: Int?
        for i in 0..<count {
            guard MKVPlaybackCore.string(mpv, "track-list/\(i)/type") == "video",
                  let id = MKVPlaybackCore.int64(mpv, "track-list/\(i)/id").map(Int.init) else { continue }
            let ffIndex = MKVPlaybackCore.int64(mpv, "track-list/\(i)/ff-index").map(Int.init)
            let albumArt = MKVPlaybackCore.flag(mpv, "track-list/\(i)/albumart") ?? false
            let image = MKVPlaybackCore.flag(mpv, "track-list/\(i)/image") ?? false
            let isDefault = MKVPlaybackCore.flag(mpv, "track-list/\(i)/default") ?? false
            let codec = MKVPlaybackCore.string(mpv, "track-list/\(i)/codec") ?? "?"
            let width = MKVPlaybackCore.int64(mpv, "track-list/\(i)/demux-w").map(Int.init)
            let height = MKVPlaybackCore.int64(mpv, "track-list/\(i)/demux-h").map(Int.init)
            tracks.append("id=\(id) ff-index=\(ffIndex.map(String.init) ?? "?") codec=\(codec) "
                          + "size=\(width.map(String.init) ?? "?")x\(height.map(String.init) ?? "?") "
                          + "albumart=\(albumArt) image=\(image) default=\(isDefault)")
            if isDefault, !albumArt, !image, defaultFFIndex == nil { defaultFFIndex = ffIndex }
            candidates.append(MKVPlayerVideoTrack(id: id, codec: codec, width: width, height: height,
                                                  isPicture: albumArt || image))
        }
        diagnostics.videoTracks = tracks
        diagnostics.mpvDefaultFFIndex = defaultFFIndex
        for line in tracks { log("mpv video track: \(line)") }
        let outcome = MKVTrackMatch.select(from: candidates, position: metadata.videoPosition,
                                           codecName: metadata.codecName, codedWidth: metadata.codedWidth,
                                           codedHeight: metadata.codedHeight)
        let chosen: Int
        switch outcome {
        case .success(let id):
            chosen = id
        case .failure(let failure):
            log("track selection failed: \(failure.reason)")
            setStatus(.failed("The video track could not be selected: \(failure.reason)."))
            return
        }
        diagnostics.mpvTrackID = chosen
        let rc = mpv_set_property_string(mpv, "vid", String(chosen))
        log("vid=\(chosen) for FFmpeg stream \(metadata.streamIndex) (picture track \(metadata.videoPosition ?? -1)) "
            + "-> \(rc); libmpv's own default was ff-index \(defaultFFIndex.map(String.init) ?? "none")")
    }

    private func verifySelectedTrack(_ mpv: OpaquePointer) {
        let id = MKVPlaybackCore.int64(mpv, "current-tracks/video/id").map(Int.init)
        diagnostics.demuxerStartTime = MKVPlaybackCore.double(mpv, "demuxer-start-time")
        log("file loaded: current video id \(id.map(String.init) ?? "none"), demuxer-start-time "
            + "\(diagnostics.demuxerStartTime.map { String($0) } ?? "?")")
        if id != diagnostics.mpvTrackID, status == .loading {
            setStatus(.failed("The player did not select the verified video track."))
        }
    }

    private func readVideoParameters(_ mpv: OpaquePointer) {
        diagnostics.rotate = MKVPlaybackCore.int64(mpv, "video-params/rotate").map(Int.init)
        diagnostics.displayWidth = MKVPlaybackCore.int64(mpv, "video-out-params/dw").map(Int.init)
        diagnostics.displayHeight = MKVPlaybackCore.int64(mpv, "video-out-params/dh").map(Int.init)
        diagnostics.hardwareDecoder = MKVPlaybackCore.string(mpv, "hwdec-current")
        log("video reconfig: rotate=\(diagnostics.rotate.map(String.init) ?? "?") display "
            + "\(diagnostics.displayWidth.map(String.init) ?? "?")x\(diagnostics.displayHeight.map(String.init) ?? "?") "
            + "hwdec=\(diagnostics.hardwareDecoder ?? "?")")
    }
}

/// The libmpv handle and its callback target. Sendable so libmpv's threads can reach it; the
/// handlers are set and called on the main actor only. `shutdown` is idempotent.
final class MKVPlaybackCore: @unchecked Sendable {
    private let mpv: OpaquePointer
    let generation: UUID
    private let closed = Atomic<Bool>(false)
    private let wakeupScheduled = Atomic<Bool>(false)
    private let shutdownOnce = Mutex<Bool>(false)

    /// Main actor only.
    nonisolated(unsafe) var eventHandler: (@MainActor () -> Void)?
    /// Main actor only.
    nonisolated(unsafe) var presentationHandler: (@MainActor (MKVPlaybackRenderer.Presentation) -> Void)?

    init(mpv: OpaquePointer, generation: UUID) {
        self.mpv = mpv
        self.generation = generation
    }

    // libmpv holds an unretained pointer to this object. Owners call shutdown() before releasing it;
    // no fallback here, since a release on a libmpv thread would block on libmpv's own wakeup lock.
    deinit {
        assert(shutdownOnce.withLock { $0 }, "MKVPlaybackCore released without shutdown()")
    }

    var isClosed: Bool { closed.load(ordering: .acquiring) }

    /// The handle while open (main actor use).
    var handle: OpaquePointer? { isClosed ? nil : mpv }

    func withHandle<T>(_ body: (OpaquePointer) -> T) -> T? {
        guard !isClosed else { return nil }
        return body(mpv)
    }

    func installWakeupCallback() {
        mpv_set_wakeup_callback(mpv, { context in
            guard let context else { return }
            Unmanaged<MKVPlaybackCore>.fromOpaque(context).takeUnretainedValue().wakeup()
        }, Unmanaged.passUnretained(self).toOpaque())
    }

    /// libmpv thread: drain events on the main actor (coalesced).
    private func wakeup() {
        guard !isClosed, !wakeupScheduled.exchange(true, ordering: .acquiringAndReleasing) else { return }
        DispatchQueue.main.async { [self] in
            wakeupScheduled.store(false, ordering: .releasing)
            guard !isClosed else { return }
            MainActor.assumeIsolated { eventHandler?() }
        }
    }

    func command(_ arguments: [String]) -> Int32 {
        guard !isClosed else { return MPV_ERROR_UNINITIALIZED.rawValue }
        var pointers: [UnsafeMutablePointer<CChar>?] = arguments.map { strdup($0) }
        defer { pointers.forEach { free($0) } }
        pointers.append(nil)
        return pointers.withUnsafeMutableBufferPointer { buffer in
            buffer.baseAddress!.withMemoryRebound(to: UnsafePointer<CChar>?.self, capacity: buffer.count) {
                mpv_command(mpv, $0)
            }
        }
    }

    /// Marks the core closed, frees the render context (before the core, as libmpv requires),
    /// detaches the wakeup callback and destroys the core off the main thread.
    func shutdown(renderer: MKVPlaybackRenderer?) {
        let first = shutdownOnce.withLock { done -> Bool in
            defer { done = true }
            return !done
        }
        guard first else { return }
        closed.store(true, ordering: .releasing)
        renderer?.close()
        mpv_set_wakeup_callback(mpv, nil, nil)
        let handle = UncheckedHandle(mpv)
        DispatchQueue.global(qos: .utility).async {
            mpv_terminate_destroy(handle.pointer)
        }
    }

    private struct UncheckedHandle: @unchecked Sendable {
        let pointer: OpaquePointer
        init(_ pointer: OpaquePointer) { self.pointer = pointer }
    }

    static func int64(_ mpv: OpaquePointer, _ name: String) -> Int64? {
        var value: Int64 = 0
        return mpv_get_property(mpv, name, MPV_FORMAT_INT64, &value) >= 0 ? value : nil
    }

    static func double(_ mpv: OpaquePointer, _ name: String) -> Double? {
        var value = 0.0
        return mpv_get_property(mpv, name, MPV_FORMAT_DOUBLE, &value) >= 0 ? value : nil
    }

    static func flag(_ mpv: OpaquePointer, _ name: String) -> Bool? {
        var value: Int32 = 0
        return mpv_get_property(mpv, name, MPV_FORMAT_FLAG, &value) >= 0 ? value != 0 : nil
    }

    static func string(_ mpv: OpaquePointer, _ name: String) -> String? {
        guard let raw = mpv_get_property_string(mpv, name) else { return nil }
        defer { mpv_free(raw) }
        return String(cString: raw)
    }
}

/// The layer-backed view that shows the presented IOSurface, aspect-fit on black.
final class MKVPlaybackSurfaceView: NSView {
    private let pictureLayer = CALayer()

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 320, height: 240))
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        layer?.backgroundColor = NSColor.black.cgColor
        pictureLayer.contentsGravity = .resizeAspect
        pictureLayer.backgroundColor = NSColor.black.cgColor
        pictureLayer.frame = bounds
        pictureLayer.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
        layer?.addSublayer(pictureLayer)
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityIdentifier("mkv-player-surface")
        setAccessibilityLabel("Video")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        pictureLayer.frame = bounds
        CATransaction.commit()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        pictureLayer.contentsScale = window?.backingScaleFactor ?? 1
    }

    /// Call inside the caller's Core Animation transaction.
    func show(_ surface: IOSurfaceRef?) {
        pictureLayer.contents = surface
    }
}

extension MKVPlaybackController: IndexedPlaybackController {}
