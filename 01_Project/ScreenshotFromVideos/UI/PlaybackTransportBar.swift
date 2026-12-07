//
//  PlaybackTransportBar.swift
//  ScreenshotFromVideos
//
//  Thin transport bar under the MKV picture (decision U1, December 7, 2026): step back,
//  play/pause, step forward, a scrubber and the presented picture's time. AVPlayerView supplies
//  this chrome inline for MOV and MP4; libmpv has none, so MKV clips get this bar and native
//  clips keep AVPlayerView's controls unchanged.
//
//  Built from the house controls: flat FCPToolbarButtonStyle buttons, a small Slider like the
//  strip's zoom slider, the footer's thin monospaced time text, and the Theme surfaces. The
//  buttons never take keyboard focus, so the strip keeps its keys (Space, J/K/L, arrows, Q).
//

import CoreMedia
import SwiftUI

struct PlaybackTransportBar: View {
    @Environment(\.workspaceTheme) private var theme

    let playback: any PlaybackController
    /// Clip-clock end of the scrubber (the index's display end once known).
    let duration: CMTime

    @State private var presentedFrame: MediaFrame?
    @State private var clockTime: CMTime = .zero
    @State private var isPlaying = false
    @State private var scrubSeconds: Double = 0
    @State private var isScrubbing = false

    var body: some View {
        HStack(spacing: 8) {
            transportButton("backward.frame.fill", label: "Step back one frame",
                            help: "Step back one frame") {
                playback.step(by: -1)
            }
            transportButton(isPlaying ? "pause.fill" : "play.fill", label: isPlaying ? "Pause" : "Play",
                            help: "Play or pause (Space, with the thumbnail strip focused)") {
                if playback.rate != 0 { playback.pause() } else { playback.play() }
            }
            transportButton("forward.frame.fill", label: "Step forward one frame",
                            help: "Step forward one frame") {
                playback.step(by: 1)
            }

            Slider(value: $scrubSeconds, in: 0...max(endSeconds, 0.001)) { editing in
                isScrubbing = editing
                if editing { playback.pause() } else { seekToScrubPosition() }
            }
            .controlSize(.small)
            .focusable(false)
            .onChange(of: scrubSeconds) { _, _ in
                if isScrubbing { seekToScrubPosition() }
            }
            .help("Drag to move through the video")
            .accessibilityLabel("Playback position")

            Text("\(TimestampFormatter.sourceString(from: displayTime)) / \(TimestampFormatter.sourceString(from: duration))")
                .font(.system(size: 13, weight: .thin).monospacedDigit())
                .foregroundStyle(theme.primaryText)
                .fixedSize()
                .help("Time of the picture on screen / length of the video")
                .accessibilityIdentifier("mkv-transport-time")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(theme.secondaryBackground)
        .task(id: ObjectIdentifier(playback)) { await observe() }
    }

    private var endSeconds: Double {
        let seconds = duration.seconds
        return seconds.isFinite && seconds > 0 ? seconds : 0
    }

    /// The presented picture's time; the clock only until a picture has a key.
    private var displayTime: CMTime {
        presentedFrame?.presentationTime ?? clockTime
    }

    private func transportButton(_ systemImage: String, label: String, help: String,
                                 action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 12))
                .frame(width: 16, height: 14)
        }
        .buttonStyle(FCPToolbarButtonStyle(isOn: .constant(false)))
        .focusable(false)
        .help(help)
        .accessibilityLabel(label)
    }

    private func seekToScrubPosition() {
        // Exact rational target; the MKV player resolves it to the picture held at that instant.
        playback.seek(to: CMTime(seconds: scrubSeconds, preferredTimescale: 1_000_000))
    }

    private func syncScrubber() {
        guard !isScrubbing else { return }
        let seconds = displayTime.seconds
        if seconds.isFinite, abs(seconds - scrubSeconds) > 0.000_5 { scrubSeconds = max(0, seconds) }
    }

    /// One event stream drives the readout, the play/pause icon and the scrubber knob.
    private func observe() async {
        presentedFrame = playback.presentedFrame
        clockTime = playback.currentTime
        isPlaying = playback.rate != 0
        syncScrubber()
        for await event in playback.events() {
            switch event {
            case .presented(let frame):
                if presentedFrame != frame { presentedFrame = frame }
                syncScrubber()
            case .time(let time):
                if clockTime != time { clockTime = time }
                if presentedFrame == nil { syncScrubber() }
            case .rate(let rate):
                isPlaying = rate != 0
            default:
                break
            }
        }
    }
}
