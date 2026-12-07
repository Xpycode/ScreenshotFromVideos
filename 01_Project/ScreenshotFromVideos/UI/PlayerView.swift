//
//  PlayerView.swift
//  ScreenshotFromVideos
//
//  Hosts the current `PlaybackController`'s surface in SwiftUI. For native
//  media that surface is AppKit's AVPlayerView (built by AVPlaybackController):
//  per Apple SDK research, macOS doesn't expose `currentTime` from
//  `VideoPlayer`, so AVPlayerView keeps QuickTime-style chrome
//  (play/pause/scrub/frame-step) while the view-model reads the controller.
//
//  Do NOT apply `.clipShape` to this view — there's a known AVPlayerView
//  hit-test bug when its layer is clipped (controls become unresponsive).
//

import SwiftUI
import AppKit

struct PlayerView: NSViewRepresentable {
    let controller: (any PlaybackController)?

    func makeNSView(context: Context) -> SurfaceHostView {
        let view = SurfaceHostView()
        view.host(controller?.view)
        return view
    }

    func updateNSView(_ nsView: SurfaceHostView, context: Context) {
        nsView.host(controller?.view)
    }

    /// Plain container that keeps exactly one surface filling its bounds. It never clips.
    final class SurfaceHostView: NSView {
        private weak var surface: NSView?

        func host(_ next: NSView?) {
            guard surface !== next else { return }
            surface?.removeFromSuperview()
            surface = next
            guard let next else { return }
            next.frame = bounds
            next.autoresizingMask = [.width, .height]
            addSubview(next)
        }
    }
}
