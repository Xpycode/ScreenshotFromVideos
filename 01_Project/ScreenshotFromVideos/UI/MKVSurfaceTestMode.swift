//
//  MKVSurfaceTestMode.swift
//  ScreenshotFromVideos
//
//  Debug-only evidence mode for the MKV player surface (direct-MKV task 2.2). The MKV surface is
//  not part of the app's UI until task 3.1, so this opens a separate window hosting
//  MKVPlayerSurface when SFV_MKV_SURFACE_TEST names a clip, and runs a short script one action
//  per trigger (a file the driver creates), logging the reported key next to every presentation.
//  The status line is updated inside the same Core Animation transaction that shows the picture,
//  so a screenshot pairs a picture with the key reported for it. Compiled out of Release.
//
//  Env: SFV_MKV_SURFACE_TEST=/abs/clip.mkv  SFV_MKV_SURFACE_SCRIPT=A|B (default A)
//       SFV_MKV_SURFACE_DIR (default ~/sfv-mkv-2.2/<script>): advance (trigger), step, surface.log, actions.tsv
//  Driver: scripts/tests/MKVPlaybackTests-atlas.sh (Atlas helper only).
//

#if DEBUG
import AppKit
import CoreMedia
import MediaStackC
import SwiftUI

@MainActor
enum MKVSurfaceTestMode {
    private static var session: MKVSurfaceTestSession?

    static func startIfRequested() {
        let environment = ProcessInfo.processInfo.environment
        guard let clip = environment["SFV_MKV_SURFACE_TEST"], !clip.isEmpty else { return }
        let script = environment["SFV_MKV_SURFACE_SCRIPT"] ?? "A"
        let directory = environment["SFV_MKV_SURFACE_DIR"].map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("sfv-mkv-2.2/\(script)")
        session = MKVSurfaceTestSession(clip: URL(fileURLWithPath: clip), script: script, directory: directory)
    }
}

@MainActor
private final class MKVSurfaceTestSession {
    private struct Action {
        let id: String
        let run: (MKVSurfaceTestSession) -> Void
    }

    private let directory: URL
    private let logURL: URL
    private let actionsURL: URL
    private var window: NSWindow?
    private let status = NSTextField(wrappingLabelWithString: "")
    private var controller: MKVPlaybackController?
    private var index: MediaFrameIndex?
    private var actions: [Action] = []
    private var step = 0
    private var timer: Timer?
    private var lastInfo = "no presentation yet"
    private var presentationCount: UInt64 = 0
    private var currentAction = "V01-open"
    private let openedAt = DispatchTime.now().uptimeNanoseconds

    init(clip: URL, script: String, directory: URL) {
        self.directory = directory
        logURL = directory.appendingPathComponent("surface.log")
        actionsURL = directory.appendingPathComponent("actions.tsv")
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? "".write(to: logURL, atomically: true, encoding: .utf8)
        try? "step\taction\treported key\tunresolved\tpresentation\tframe_id\ttag\tseeking\trate\tclock key (control)\n"
            .write(to: actionsURL, atomically: true, encoding: .utf8)
        try? FileManager.default.removeItem(at: directory.appendingPathComponent("advance"))
        actions = script == "B" ? Self.scriptB : Self.scriptA
        open(clip: clip)
    }

    // MARK: Scripts (step 0 is the open; each trigger runs the next action)

    private static let scriptA: [Action] = [
        Action(id: "V02-index-arrives") { $0.deliverIndex() },
        Action(id: "V03-seek-12") { $0.seek(ordinal: 12) },
        Action(id: "V04-hold-request-13") { $0.hold(true); $0.seek(ordinal: 13) },
        Action(id: "V05-release-13") { $0.hold(false) },
        Action(id: "V06-hold-request-12") { $0.hold(true); $0.seek(ordinal: 12) },
        Action(id: "V07-release-12") { $0.hold(false) },
        Action(id: "V08-step-forward-13") { $0.controller?.step(by: 1) },
        Action(id: "V09-seek-final-29") { $0.seek(ordinal: 29) },
        Action(id: "V10-hold-request-0") { $0.hold(true); $0.seek(ordinal: 0) },
        Action(id: "V11-release-0") { $0.hold(false) },
        Action(id: "V12-play-quarter-speed") { _ = $0.controller?.setRate(0.25) },
        Action(id: "V13-still-playing") { _ in },
        Action(id: "V14-pause") { $0.controller?.pause() },
        Action(id: "V15-play-to-end") { $0.seek(ordinal: 13); $0.controller?.play() },
        Action(id: "V16-final-picture") { _ in },
        Action(id: "Z-finish") { $0.finish() },
    ]

    private static let scriptB: [Action] = [
        Action(id: "W02-index-arrives") { $0.deliverIndex() },
        Action(id: "W03-seek-2s-held-picture-1") { $0.controller?.seek(to: CMTime(value: 2000, timescale: 1000)) },
        Action(id: "W04-hold-request-2") { $0.hold(true); $0.seek(ordinal: 2) },
        Action(id: "W05-release-2") { $0.hold(false) },
        Action(id: "W06-seek-clip-zero-gap") { $0.controller?.seek(to: .zero) },
        Action(id: "W07-play-to-end") { $0.controller?.play() },
        Action(id: "W08-final-picture") { _ in },
        Action(id: "Z-finish") { $0.finish() },
    ]

    // MARK: Actions

    private func deliverIndex() {
        guard let index else { return }
        controller?.setFrameIndex(index)
    }

    private func seek(ordinal: Int) {
        guard let index, index.frames.indices.contains(ordinal) else { return }
        controller?.seek(to: index.frames[ordinal])
    }

    private func hold(_ held: Bool) {
        controller?.setPresentationHold(held)
    }

    private func finish() {
        controller?.close()
        log("finish: closed; status \(String(describing: controller?.status))")
        timer?.invalidate()
        NSApp.terminate(nil)
    }

    // MARK: Setup

    private func open(clip: URL) {
        let generation = UUID()
        let probe: MKVSurfaceProbe
        do {
            probe = try MKVSurfaceProbe(path: clip.path, generation: generation)
        } catch {
            log("probe failed: \(error)")
            return
        }
        index = probe.index
        log("probe: stream \(probe.metadata.streamIndex) codec \(probe.metadata.codecName) tb \(probe.metadata.timeBase) "
            + "display \(probe.metadata.displayWidth)x\(probe.metadata.displayHeight) pictures \(probe.index.count)")
        let logURL = self.logURL
        var configuration = MKVPlaybackConfiguration.standard
        configuration.log = { line in Self.append(line, to: logURL) }
        let player: MKVPlaybackController
        do {
            player = try MKVPlaybackController(url: clip, generation: generation, metadata: probe.metadata,
                                               configuration: configuration)
        } catch {
            log("open failed: \(error.localizedDescription)")
            return
        }
        controller = player
        player.presentationObserver = { [weak self] info in self?.presented(info) }
        makeWindow(player: player, size: CGSize(width: probe.metadata.displayWidth, height: probe.metadata.displayHeight))
        timer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.poll() }
        }
        writeStep()
    }

    private func makeWindow(player: MKVPlaybackController, size: CGSize) {
        let picture = NSRect(x: 20, y: 160, width: size.width, height: size.height)
        let content = NSView(frame: NSRect(x: 0, y: 0, width: picture.width + 40, height: picture.height + 180))
        let surface = NSHostingView(rootView: MKVPlayerSurface(controller: player))
        surface.frame = picture
        content.addSubview(surface)
        status.frame = NSRect(x: 20, y: 10, width: picture.width, height: 140)
        status.font = .monospacedSystemFont(ofSize: 10, weight: .regular)
        status.setAccessibilityIdentifier("mkv-surface-status")
        content.addSubview(status)
        let window = NSWindow(contentRect: content.frame, styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = "MKV Surface Test"
        window.contentView = content
        window.isReleasedWhenClosed = false
        window.center()
        window.makeKeyAndOrderFront(nil)
        self.window = window
        // Crop geometry for the driver: picture rect from the window's top-left (title bar included).
        let inWindow = surface.convert(surface.bounds, to: nil)
        let top = window.frame.height - inWindow.maxY
        log("geometry: picture x=\(Int(inWindow.minX)) y=\(Int(top)) w=\(Int(inWindow.width)) h=\(Int(inWindow.height)) "
            + "points from the window's top-left; window \(Int(window.frame.width))x\(Int(window.frame.height)); "
            + "backing scale \(window.backingScaleFactor)")
        updateStatus()
    }

    /// Runs inside the transaction that shows the picture: the status text commits with it.
    private func presented(_ info: MKVPresentationInfo) {
        presentationCount = info.sequence
        let key = info.key.map(Self.describe) ?? "nil (\(info.unresolvedReason ?? "?"))"
        lastInfo = "presentation #\(info.sequence) frame_id \(info.frameID) \(info.flagsDescription) pts \(String(format: "%.3f", info.tagPTS))"
        if info.hasPicture, presentationCount > 0 {
            let latency = Double(info.publishedAt - openedAt) / 1_000_000
            log("present #\(info.sequence) key \(key) frame_id \(info.frameID) \(info.flagsDescription) "
                + "pts \(info.tagPTS) \(info.paused ? "paused" : "PLAYING") t+\(String(format: "%.1f", latency)) ms [\(currentAction)]")
        }
        updateStatus(key: info.key, reason: info.unresolvedReason)
        status.displayIfNeeded()
    }

    private func updateStatus() {
        updateStatus(key: controller?.presentedFrame, reason: controller?.unresolvedReason)
    }

    private func updateStatus(key: MediaFrame?, reason: String?) {
        let keyText = key.map(Self.describe) ?? "nil (\(reason ?? "no picture yet"))"
        status.stringValue = """
        step \(step) \(currentAction)
        KEY \(keyText)
        \(lastInfo)
        seeking \(controller?.isSeeking ?? false)  rate \(controller?.rate ?? 0)  status \(controller.map { "\($0.status)" } ?? "-")
        index \(controller?.frameIndex != nil ? "ready" : "pending")
        """
    }

    private func poll() {
        let trigger = directory.appendingPathComponent("advance")
        guard FileManager.default.fileExists(atPath: trigger.path) else { return }
        try? FileManager.default.removeItem(at: trigger)
        guard step < actions.count else { return }
        let action = actions[step]
        step += 1
        currentAction = action.id
        log("ACTION \(step) \(action.id)")
        action.run(self)
        updateStatus()
        writeStep()
        // Record the state shortly after the driver's wait (the driver screenshots ~1 s later).
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self, step] in
            MainActor.assumeIsolated { self?.recordAction(step: step, id: action.id) }
        }
    }

    private func recordAction(step: Int, id: String) {
        guard let controller, controller.status != .closed else { return }
        let key = controller.presentedFrame.map(Self.describe) ?? "nil"
        let row = [String(step), id, key, controller.unresolvedReason ?? "", String(presentationCount), lastInfo,
                   "", String(controller.isSeeking), String(controller.rate),
                   controller.clockKeyForComparison.map(Self.describe) ?? "-"].joined(separator: "\t")
        Self.append(row, to: actionsURL)
    }

    private func writeStep() {
        try? String(step).write(to: directory.appendingPathComponent("step"), atomically: true, encoding: .utf8)
        recordAction(step: step, id: step == 0 ? "V01-open" : currentAction)
    }

    private func log(_ line: String) { Self.append(line, to: logURL) }

    private static func describe(_ frame: MediaFrame) -> String {
        "stream \(frame.streamIndex) #\(frame.ordinal.map(String.init) ?? "pending") pts \(frame.pts)@\(frame.timeBase)"
    }

    nonisolated private static func append(_ line: String, to url: URL) {
        let stamped = "\(DispatchTime.now().uptimeNanoseconds / 1_000_000)\t\(line)\n"
        guard let handle = try? FileHandle(forWritingTo: url) else {
            try? stamped.write(to: url, atomically: true, encoding: .utf8)
            return
        }
        defer { try? handle.close() }
        _ = try? handle.seekToEnd()
        try? handle.write(contentsOf: Data(stamped.utf8))
    }
}

/// Debug-only stand-in for the task 2.1 reader: selects the default (else first) decodable
/// moving-picture stream, refusing attached pictures, and indexes its packet PTS.
private struct MKVSurfaceProbe {
    let metadata: MediaMetadata
    let index: MediaFrameIndex

    struct ProbeError: Error, CustomStringConvertible { let description: String }

    init(path: String, generation: UUID) throws {
        var context: UnsafeMutablePointer<AVFormatContext>?
        var options: OpaquePointer?
        av_dict_set(&options, "protocol_whitelist", "file", 0)
        let opened = avformat_open_input(&context, path, nil, &options)
        av_dict_free(&options)
        guard opened >= 0, let context else { throw ProbeError(description: "avformat_open_input \(opened)") }
        var owned: UnsafeMutablePointer<AVFormatContext>? = context
        defer { avformat_close_input(&owned) }
        guard avformat_find_stream_info(context, nil) >= 0 else { throw ProbeError(description: "no stream info") }
        var pick = -1, first = -1
        for i in 0..<Int(context.pointee.nb_streams) {
            guard let stream = context.pointee.streams[i], let parameters = stream.pointee.codecpar else { continue }
            guard parameters.pointee.codec_type == AVMEDIA_TYPE_VIDEO,
                  stream.pointee.disposition & AV_DISPOSITION_ATTACHED_PIC == 0,
                  avcodec_find_decoder(parameters.pointee.codec_id) != nil else { continue }
            if first < 0 { first = i }
            if pick < 0, stream.pointee.disposition & AV_DISPOSITION_DEFAULT != 0 { pick = i }
        }
        if pick < 0 { pick = first }
        guard pick >= 0, let stream = context.pointee.streams[pick], let parameters = stream.pointee.codecpar,
              let timeBase = MediaTimeBase(numerator: stream.pointee.time_base.num, denominator: stream.pointee.time_base.den)
        else { throw ProbeError(description: "no moving-picture video stream") }
        var width = Int(parameters.pointee.width), height = Int(parameters.pointee.height)
        let codedWidth = width, codedHeight = height
        // Position among the moving-picture tracks, as the reader counts them.
        var position = 0
        for i in 0..<pick {
            guard let other = context.pointee.streams[i], let otherParameters = other.pointee.codecpar,
                  otherParameters.pointee.codec_type == AVMEDIA_TYPE_VIDEO,
                  other.pointee.disposition & AV_DISPOSITION_ATTACHED_PIC == 0,
                  otherParameters.pointee.width > 0, otherParameters.pointee.height > 0 else { continue }
            position += 1
        }
        if let side = av_packet_side_data_get(parameters.pointee.coded_side_data, parameters.pointee.nb_coded_side_data,
                                              AV_PKT_DATA_DISPLAYMATRIX), let data = side.pointee.data {
            let rotation = av_display_rotation_get(UnsafeRawPointer(data).assumingMemoryBound(to: Int32.self))
            if rotation.isFinite, Int(abs(rotation).rounded()) % 180 == 90 { swap(&width, &height) }
        }
        let codec = String(cString: avcodec_get_name(parameters.pointee.codec_id))
        var pts: [Int64] = []
        var end = Int64.min
        let packet = av_packet_alloc()
        defer { var p = packet; av_packet_free(&p) }
        while av_read_frame(context, packet) >= 0 {
            if let packet, Int(packet.pointee.stream_index) == pick, packet.pointee.pts != Int64.min,
               packet.pointee.flags & AV_PKT_FLAG_DISCARD == 0 {
                pts.append(packet.pointee.pts)
                end = max(end, packet.pointee.pts + max(packet.pointee.duration, 1))
            }
            av_packet_unref(packet)
        }
        pts.sort()
        guard let index = MediaFrameIndex(generation: generation, streamIndex: pick, timeBase: timeBase,
                                          presentationTimestamps: pts, displayEnd: end) else {
            throw ProbeError(description: "index could not be built")
        }
        self.index = index
        metadata = MediaMetadata(codecName: codec, streamIndex: pick, timeBase: timeBase, displayWidth: width,
                                 displayHeight: height, duration: index.displayEndTime, nominalFrameRate: nil,
                                 hasAudio: false, videoPosition: position, codedWidth: codedWidth,
                                 codedHeight: codedHeight)
    }
}
#endif
