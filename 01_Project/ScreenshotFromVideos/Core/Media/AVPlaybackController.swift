//
//  AVPlaybackController.swift
//  ScreenshotFromVideos
//
//  The native (MOV/MP4) player behind `PlaybackController`: the same AVPlayer and inline
//  AVPlayerView the app has always used, exact seeks through `SeekCoalescer`, and events
//  fanned out from one 30 Hz periodic time observer.
//
//  The presented frame is the player clock as Q and Copy have always read it
//  (`player.currentTime()`), wrapped as a pending-ordinal key on that time's own grid.
//  Building every native key from this one source keeps structural equality meaningful.
//

import AppKit
import AVFoundation
import AVKit
import Combine

@MainActor
final class AVPlaybackController: PlaybackController {
    let generation: UUID
    /// The underlying player. Native-only callers may use it; shared code goes through the protocol.
    let player: AVPlayer
    /// Track position stamped on native keys (the first video track, as AVFoundation chooses it).
    let streamIndex: Int
    private(set) var status: PlaybackStatus = .loading

    private let seekCoalescer: SeekCoalescer
    private let fallbackDuration: CMTime
    private var playerView: AVPlayerView?
    private var continuations: [UUID: AsyncStream<PlaybackEvent>.Continuation] = [:]
    private var timeObserver: Any?
    private var observations: [AnyCancellable] = []
    private var lastPresented: MediaFrame?
    private var lastSeeking = false

    /// `duration` is used until the player item reports its own.
    init(url: URL, generation: UUID, duration: CMTime, streamIndex: Int = 0,
         seekCoalescer: SeekCoalescer = SeekCoalescer()) {
        self.generation = generation
        self.player = AVPlayer(url: url)
        self.streamIndex = streamIndex
        self.fallbackDuration = duration
        self.seekCoalescer = seekCoalescer
        observePlayer()
    }

    // MARK: - State

    /// Created on first use with the configuration PlayerView always applied.
    var view: NSView {
        if let playerView { return playerView }
        let view = AVPlayerView()
        view.controlsStyle = .inline
        view.showsFrameSteppingButtons = true
        view.videoGravity = .resizeAspect
        view.player = status == .closed ? nil : player
        playerView = view
        return view
    }

    var presentedFrame: MediaFrame? {
        guard status != .closed else { return nil }
        return key(at: player.currentTime())
    }

    var currentTime: CMTime { player.currentTime() }

    var duration: CMTime {
        if let itemDuration = player.currentItem?.duration, itemDuration.isNumeric { return itemDuration }
        return fallbackDuration
    }

    var rate: Float { player.rate }

    var isSeeking: Bool { pendingSeekTime != nil }

    var pendingSeekTime: CMTime? { seekCoalescer.pendingTarget(on: player) }

    // MARK: - Transport

    func play() {
        guard status != .closed else { return }
        player.play()
    }

    func pause() {
        player.pause()
    }

    /// Forward rates above 1 need fast-forward support and reverse rates need (fast-)reverse
    /// support from the item, as the J/K/L shuttle has always checked.
    @discardableResult
    func setRate(_ rate: Float) -> Bool {
        guard status != .closed else { return false }
        let item = player.currentItem
        if rate > 1, item?.canPlayFastForward != true { return false }
        if rate < 0 {
            let supported = rate < -1 ? item?.canPlayFastReverse == true : item?.canPlayReverse == true
            if !supported { return false }
        }
        player.rate = rate
        return true
    }

    func seek(to time: CMTime) {
        guard status != .closed else { return }
        seekCoalescer.request(time, on: player)
        publishSeekingIfChanged()
    }

    func seek(to frame: MediaFrame) {
        guard frame.generation == generation else { return }
        seek(to: frame.presentationTime)
    }

    func step(by delta: Int) {
        guard status != .closed, delta != 0 else { return }
        player.pause()
        player.currentItem?.step(byCount: delta)
    }

    // MARK: - Events

    func events() -> AsyncStream<PlaybackEvent> {
        let (stream, continuation) = AsyncStream.makeStream(of: PlaybackEvent.self)
        continuation.yield(.status(status))
        guard status != .closed else {
            continuation.finish()
            return stream
        }
        let time = player.currentTime()
        continuation.yield(.rate(player.rate))
        continuation.yield(.seeking(isSeeking))
        continuation.yield(.time(time))
        continuation.yield(.presented(key(at: time)))
        let id = UUID()
        continuations[id] = continuation
        continuation.onTermination = { [weak self] _ in
            Task { @MainActor in self?.continuations[id] = nil }
        }
        startTimeObserver()
        return stream
    }

    func close() {
        guard status != .closed else { return }
        status = .closed
        seekCoalescer.reset()
        player.pause()
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        timeObserver = nil
        observations.removeAll()
        playerView?.player = nil
        playerView = nil
        player.replaceCurrentItem(with: nil)
        let open = continuations.values
        continuations.removeAll()
        for continuation in open {
            continuation.yield(.status(.closed))
            continuation.finish()
        }
    }

    // MARK: - Private

    private func key(at time: CMTime) -> MediaFrame? {
        MediaFrame(generation: generation, streamIndex: streamIndex, ordinal: nil, presentationTime: time)
    }

    private func broadcast(_ event: PlaybackEvent) {
        for continuation in continuations.values { continuation.yield(event) }
    }

    /// One observer for every stream, at the 30 Hz the strip and readouts have always used.
    /// AVPlayer also calls it when time jumps and when playback starts or stops.
    private func startTimeObserver() {
        guard timeObserver == nil else { return }
        timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(value: 1, timescale: 30), queue: .main
        ) { @Sendable [weak self] time in
            MainActor.assumeIsolated { self?.publishTime(time) }
        }
    }

    private func publishTime(_ time: CMTime) {
        guard status != .closed else { return }
        broadcast(.time(time))
        let presented = key(at: time)
        if presented != lastPresented {
            lastPresented = presented
            broadcast(.presented(presented))
        }
        publishSeekingIfChanged()
    }

    private func publishSeekingIfChanged() {
        let seeking = isSeeking
        guard seeking != lastSeeking else { return }
        lastSeeking = seeking
        broadcast(.seeking(seeking))
    }

    private func observePlayer() {
        // KVO can arrive off the main thread; deliver on main like the transport bar always did.
        observations.append(player.publisher(for: \.rate, options: [.new])
            .receive(on: DispatchQueue.main)
            .sink { [weak self] rate in
                MainActor.assumeIsolated {
                    guard let self, self.status != .closed else { return }
                    self.broadcast(.rate(rate))
                }
            })
        guard let item = player.currentItem else { return }
        observations.append(item.publisher(for: \.status, options: [.initial, .new])
            .receive(on: DispatchQueue.main)
            .sink { [weak self, weak item] itemStatus in
                MainActor.assumeIsolated {
                    guard let self, self.status != .closed else { return }
                    let next: PlaybackStatus
                    switch itemStatus {
                    case .readyToPlay: next = .ready
                    case .failed: next = .failed(item?.error?.localizedDescription ?? "Playback failed.")
                    default: next = .loading
                    }
                    guard next != self.status else { return }
                    self.status = next
                    self.broadcast(.status(next))
                }
            })
    }
}
