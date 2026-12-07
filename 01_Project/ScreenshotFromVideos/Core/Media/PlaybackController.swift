//
//  PlaybackController.swift
//  ScreenshotFromVideos
//
//  The player seen by the view model, strip and transport keys. The presented frame is the
//  picture on screen: for MKV it comes only from libmpv's drawn-frame tag; for native media
//  from the player clock resolved through the source index. A requested seek target never
//  stands in for it.
//

import AppKit
import CoreMedia
import Foundation

/// Lifecycle of a player.
enum PlaybackStatus: Equatable, Sendable {
    /// Opening; no picture yet.
    case loading
    /// A picture can be shown and transport works.
    case ready
    /// Playback stopped with a message naming the operation.
    case failed(String)
    /// `close()` was called; nothing more will be published.
    case closed
}

/// Changes published to observers, always on the main actor and in order.
enum PlaybackEvent: Equatable, Sendable {
    /// The on-screen picture changed (nil: no picture, or its identity is unresolved).
    case presented(MediaFrame?)
    /// The clip-clock position moved (display only; not a frame key).
    case time(CMTime)
    case rate(Float)
    case status(PlaybackStatus)
    /// A seek started (true) or the last coalesced seek settled (false).
    case seeking(Bool)
}

/// A player for one clip generation. Main actor only.
@MainActor
protocol PlaybackController: AnyObject {
    /// Generation of the clip this player shows; every presented frame carries it.
    var generation: UUID { get }

    /// The surface to host in the player area.
    var view: NSView { get }

    /// Current lifecycle state.
    var status: PlaybackStatus { get }

    /// The picture on screen now; Copy, Q and the frame counter read this. nil before the first
    /// picture or when identity is unresolved.
    var presentedFrame: MediaFrame? { get }

    /// Clip-clock position for the scrubber and time label (not a key).
    var currentTime: CMTime { get }

    /// Clip duration on the clip clock (exact when known).
    var duration: CMTime { get }

    /// Current playback rate; 0 when paused.
    var rate: Float { get }

    /// True while a seek is in flight or queued.
    var isSeeking: Bool { get }

    /// The latest requested clip-clock seek target while it has not settled; nil otherwise.
    /// Relative input (held arrows, jumps, range marks) anchors here so repeats advance before
    /// the player lands. It is intent, never the presented picture.
    var pendingSeekTime: CMTime? { get }

    /// Starts playback at rate 1.
    func play()

    /// Pauses on the presented picture.
    func pause()

    /// Sets the rate (J/K/L). Returns false when the backend cannot play at that rate (e.g. reverse).
    @discardableResult func setRate(_ rate: Float) -> Bool

    /// Exact seek on the clip clock. Coalesced: only the latest request runs after the one in flight.
    func seek(to time: CMTime)

    /// Exact seek to the picture a key names (by ordinal where the backend can); coalesced the same way.
    func seek(to frame: MediaFrame)

    /// Pauses and steps one picture forward (+1) or back (-1) in presentation order.
    func step(by delta: Int)

    /// A new stream of events, starting with the current state. Ends at `close()` or when the
    /// consuming task is cancelled. Several streams may be active at once.
    func events() -> AsyncStream<PlaybackEvent>

    /// Stops playback, releases the surface and decoder, and finishes every event stream. Idempotent.
    func close()
}

extension PlaybackController {
    /// Default for players that do not expose their queued target: relative input anchors on the clock.
    var pendingSeekTime: CMTime? { nil }
}

/// A player whose presented keys gain ordinals once it receives its clip's index (MKV).
@MainActor
protocol IndexedPlaybackController: PlaybackController {
    /// The clip's index; indices for another generation, stream or time base are ignored.
    func setFrameIndex(_ index: MediaFrameIndex)
}
