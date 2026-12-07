//
//  MKVPlayerSurface.swift
//  ScreenshotFromVideos
//
//  SwiftUI host for a player's surface view (direct-MKV task 2.2). It only shows the picture:
//  LeftPaneView puts PlaybackTransportBar under it (U1), and keys, seeks and Copy go through the
//  PlaybackController itself. Works for any PlaybackController; the MKV player's view shows its
//  IOSurfaces aspect-fit on black.
//

import AppKit
import SwiftUI

struct MKVPlayerSurface: NSViewRepresentable {
    let controller: any PlaybackController

    func makeNSView(context: Context) -> PlayerSurfaceHostView {
        let host = PlayerSurfaceHostView()
        host.host(controller.view)
        return host
    }

    func updateNSView(_ nsView: PlayerSurfaceHostView, context: Context) {
        nsView.host(controller.view)
    }

    static func dismantleNSView(_ nsView: PlayerSurfaceHostView, coordinator: ()) {
        nsView.host(nil)
    }
}

/// Holds one player view filling its bounds; swapping players replaces the subview.
final class PlayerSurfaceHostView: NSView {
    private weak var hosted: NSView?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func host(_ view: NSView?) {
        guard view !== hosted else { return }
        hosted?.removeFromSuperview()
        hosted = view
        guard let view else { return }
        view.removeFromSuperview()
        view.frame = bounds
        view.autoresizingMask = [.width, .height]
        addSubview(view)
    }
}
