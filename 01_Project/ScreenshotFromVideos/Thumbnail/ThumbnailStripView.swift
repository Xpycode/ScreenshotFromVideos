//
//  ThumbnailStripView.swift
//  ScreenshotFromVideos
//
//  Contact-sheet grid: vertical ScrollView + LazyVGrid with adaptive columns.
//  Cells wrap to as many rows as fit the container; vertical scroll reveals more.
//  The active cell (containing currentTime) gets a Theme.accent border —
//  the filmstrip-style vertical playhead bar makes no sense in a grid.
//

import SwiftUI
import CoreMedia
import AppKit

struct ThumbnailStripView: View {
    @Environment(\.workspaceTheme) private var theme

    let model: StripModel
    let playback: (any PlaybackController)?
    let vm: ExtractionViewModel

    @State private var activeIndex: Int = -1
    @State private var visibleRows: ClosedRange<Int> = 0...0
    @State private var scrollViewport = ThumbnailViewport(size: .zero, offsetY: 0)
    @State private var viewportSize: CGSize = .zero
    @State private var measuredModelID: ObjectIdentifier?
    @State private var followScrollWork: Task<Void, Never>?
    @State private var playbackScrollTarget: Int?
    // Drives keyboard focus for the grid. The +/-/0/m/arrow handlers only fire
    // while the strip holds focus, so we claim it on cell-tap and re-claim it
    // after a zoom-button click (which would otherwise steal focus).
    @FocusState private var stripFocused: Bool
    // Set by the periodic time observer when a "seek-sized" delta is detected
    // (vs the small per-tick deltas of natural playback). Read by the
    // ScrollViewReader-side onChange below to bring the active cell into view.
    @State private var seekScrollTarget: Int? = nil
    // Columns visible per row, tracked from scroll geometry so ↑/↓ arrow
    // navigation can step a whole row instead of a single cell.
    @State private var cellsPerRow: Int = 1
    // Debounces the seek-driven auto-scroll so a scrub storm (many >0.5s jumps
    // in a row) resolves to a single scrollTo once the playhead settles,
    // instead of stacking interrupted animations + render churn. See
    // observePlayerTime().
    @State private var seekScrollWork: Task<Void, Never>? = nil

    private var cellW: CGFloat { model.thumbWidth }
    private var cellH: CGFloat { cellW * 9.0 / 16.0 }
    private var times: [CMTime] { model.thumbnailTimes(in: 0...model.duration) }

    var body: some View {
        VStack(spacing: 0) {
            StripTransportBar(model: model, playback: playback,
                              frameIndex: vm.tab == .ranges ? vm.sourceFrameIndex : nil,
                              togglePlayPause: togglePlayPause, stripFocused: $stripFocused)
            grid
            zoomControlRow
        }
    }

    private func togglePlayPause() {
        guard let playback else { return }
        if playback.rate != 0 {
            playback.pause()
        } else {
            playback.play()
        }
        stripFocused = true
    }

    // MARK: - Transport: J/K/L shuttle + jump

    // Forward speed ladder for the shuttle. J mirrors it in reverse.
    private static let shuttleLadder: [Float] = [1, 2, 4]

    /// L / J — NLE-style shuttle. First press starts 1× in that direction; each
    /// further press steps up the ladder (2×, 4×). Reverse depends on the codec,
    /// so if the item can't play (fast-)reverse we beep and hold the current
    /// rate rather than stall the player silently at rate 0.
    private func shuttle(forward: Bool) {
        guard let playback else { return }
        let r = playback.rate
        let next: Float
        if forward {
            next = r <= 0 ? 1 : (Self.shuttleLadder.first { $0 > r } ?? Self.shuttleLadder.last!)
        } else if r >= 0 {
            next = -1
        } else {
            let mag = -r
            next = -(Self.shuttleLadder.first { $0 > mag } ?? Self.shuttleLadder.last!)
        }
        // The controller refuses rates the item cannot play (fast-forward, (fast-)reverse).
        if !playback.setRate(next) { NSSound.beep(); return }
        stripFocused = true
    }

    /// ⌥←/→ (±30 s) and ⇧←/→ (±1 min) — seek relative to the current playhead,
    /// clamped to the clip. The seek detector in observePlayerTime() then
    /// recenters the strip on the landing spot (debounced).
    private func jump(by seconds: Double) {
        guard let playback else { return }
        let cur = CMTimeGetSeconds(playback.pendingSeekTime ?? playback.currentTime)
        let target = max(0, min(model.duration, cur + seconds))
        playback.seek(to: CMTime(seconds: target, preferredTimescale: 600))
        stripFocused = true
    }

    #if DEBUG
    @State private var testPresentationHeld = false

    private func toggleTestPresentationHold() -> KeyPress.Result {
        guard ProcessInfo.processInfo.environment["STILLS_TEST_PRESENTATION_HOLD"] != nil,
              let player = playback as? MKVPlaybackController else { return .ignored }
        testPresentationHeld.toggle()
        player.setPresentationHold(testPresentationHeld)
        return .handled
    }
    #endif

    private var grid: some View {
        // Fixed columns must not contribute their combined minimum width to
        // the split view. In particular, zoom first grows the cells while the
        // previous column count is still in state. Take the pane's proposed
        // size before laying out that content, so it cannot enlarge its own
        // viewport and push the transport/sidebar outside the window.
        GeometryReader { viewport in
        ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: true) {
                LazyVGrid(
                    // Use the same column count as navigation and viewport demand.
                    // Adaptive packing can choose a different count, making arrows
                    // drift diagonally and decoding rows outside the visible grid.
                    columns: Array(repeating: GridItem(.fixed(cellW), spacing: 1), count: cellsPerRow),
                    spacing: 1
                ) {
                    let allTimes = times
                    let highlighted = model.highlightedCells(in: vm.rangeHighlightTimes)
                    ForEach(allTimes.indices, id: \.self) { idx in
                        let time = allTimes[idx]
                        let request = model.thumbnailRequest(atCell: idx, time: time)
                        ThumbnailCellView(
                            request: request,
                            widthBucket: model.widthBucket,
                            displaySize: CGSize(width: cellW, height: cellH),
                            cache: model.cache,
                            cacheVersion: model.cacheVersion,
                            playerIdentity: playerIdentity,
                            captureOwnerIdentity: ObjectIdentifier(vm),
                            onTap: { tapped in
                                if let frame = tapped.frame {
                                    playback?.seek(to: frame)
                                } else {
                                    playback?.seek(to: tapped.time)
                                }
                                stripFocused = true
                            },
                            onCmdTap: { tapped in
                                // An exact cell queues its own picture's key, never the grid time.
                                if let frame = tapped.frame {
                                    vm.captureFrame(frame)
                                } else {
                                    vm.captureFrame(at: tapped.time)
                                }
                            },
                            manualPinned: isPinned(request),
                            rangeHighlighted: highlighted.contains(idx)
                        )
                        .equatable()
                        .frame(width: cellW, height: cellH)
                        .id(idx)
                        .anchorPreference(key: ActiveCellBoundsKey.self, value: .bounds) {
                            [idx: $0]
                        }
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .frame(maxWidth: .infinity, alignment: .leading)
                .overlayPreferenceValue(ActiveCellBoundsKey.self) { anchors in
                    GeometryReader { geometry in
                        if let anchor = anchors[activeIndex] {
                            let bounds = geometry[anchor]
                            Rectangle()
                                .strokeBorder(Theme.accent, lineWidth: 2)
                                .frame(width: bounds.width, height: bounds.height)
                                .position(x: bounds.midX, y: bounds.midY)
                        }
                    }
                    .allowsHitTesting(false)
                }
            }
            // Resolve anchors at the viewport, not the tall lazy-grid content.
            // Publishing only the reduced projection avoids a state update for
            // every pixel of scrolling while the visible indices stay the same.
            .overlayPreferenceValue(ActiveCellBoundsKey.self) { anchors in
                GeometryReader { geometry in
                    let projection = ThumbnailViewport(size: geometry.size, offsetY: 0)
                        .measuredProjection(cellBounds: anchors.mapValues { geometry[$0] },
                                            columns: cellsPerRow, density: model.density,
                                            duration: model.duration, count: model.thumbnailCount)
                    Color.clear.preference(key: MeasuredViewportKey.self,
                                           value: MeasuredViewport(modelID: ObjectIdentifier(model),
                                                                   density: model.density,
                                                                   cellWidth: cellW,
                                                                   projection: projection))
                }
                .allowsHitTesting(false)
            }
            .onPreferenceChange(MeasuredViewportKey.self) { measurement in
                guard let measurement, measurement.modelID == ObjectIdentifier(model),
                      measurement.density == model.density, measurement.cellWidth == cellW,
                      let projection = measurement.projection,
                      projection.columns == cellsPerRow else { return }
                visibleRows = projection.fullyVisibleRows
                if measuredModelID != measurement.modelID || model.visibleTimeRange != projection.timeRange {
                    measuredModelID = measurement.modelID
                    model.onVisibleRangeChange(projection.timeRange)
                }
            }
            .onChange(of: vm.rangeNavigation) { _, request in
                guard let request, let first = model.activeThumbnail(at: request.time) else { return }
                let previous = max(0, first - 1)
                let rows = (previous / cellsPerRow)...(first / cellsPerRow)
                guard !rows.allSatisfy(visibleRows.contains) else { return }
                let fits = viewport.size.height >= CGFloat(rows.count) * (cellH + 1)
                proxy.scrollTo(fits ? previous : first, anchor: fits ? .top : .center)
            }
            .onChange(of: seekScrollTarget) { _, target in
                guard let target else { return }
                withAnimation(.easeInOut(duration: 0.15)) {
                    proxy.scrollTo(target, anchor: .center)
                }
                seekScrollTarget = nil
            }
            .onChange(of: playbackScrollTarget) { _, target in
                guard let target else { return }
                // Continuous following must not stack/restart scroll animations.
                proxy.scrollTo(target, anchor: .center)
                playbackScrollTarget = nil
            }
        .frame(width: viewport.size.width, height: viewport.size.height)
        .background(theme.secondaryBackground)
        .focusable()
        .focused($stripFocused)
        .focusEffectDisabled()
        .onKeyPress(keys: [.init("="), .init("+")]) { press in
            guard !press.modifiers.contains(.command),
                  !press.modifiers.contains(.option),
                  !press.modifiers.contains(.control) else { return .ignored }
            model.zoomIn()
            return .handled
        }
        .onKeyPress(keys: [.init("-")]) { press in
            guard !press.modifiers.contains(.command),
                  !press.modifiers.contains(.option),
                  !press.modifiers.contains(.control) else { return .ignored }
            model.zoomOut()
            return .handled
        }
        .onKeyPress(keys: [.init("0")]) { press in
            guard !press.modifiers.contains(.command),
                  !press.modifiers.contains(.option),
                  !press.modifiers.contains(.control) else { return .ignored }
            model.resetZoom()
            return .handled
        }
        .rangeMarkKeys(vm)
        #if DEBUG
        // Atlas evidence only (STILLS_TEST_PRESENTATION_HOLD): H holds the MKV player's picture so a
        // seek can be pending with the old picture on screen, as in task 2.2's harness.
        .onKeyPress(keys: [.init("h")]) { _ in toggleTestPresentationHold() }
        #endif
        .onKeyPress(keys: [.init("m"), .init("M"), .init("q"), .init("Q")]) { press in
            guard !press.modifiers.contains(.command),
                  !press.modifiers.contains(.option),
                  !press.modifiers.contains(.control) else { return .ignored }
            vm.captureCurrentFrame()
            return .handled
        }
        .onKeyPress(keys: [.leftArrow]) { press in
            if press.modifiers.contains(.command) || press.modifiers.contains(.control) { return .ignored }
            if press.modifiers.contains(.option) { jump(by: -30); return .handled }   // ⌥← : −30 s
            if press.modifiers.contains(.shift)  { jump(by: -60); return .handled }   // ⇧← : −1 min
            navigate(by: -1)
            return .handled
        }
        .onKeyPress(keys: [.rightArrow]) { press in
            if press.modifiers.contains(.command) || press.modifiers.contains(.control) { return .ignored }
            if press.modifiers.contains(.option) { jump(by: 30); return .handled }    // ⌥→ : +30 s
            if press.modifiers.contains(.shift)  { jump(by: 60); return .handled }    // ⇧→ : +1 min
            navigate(by: 1)
            return .handled
        }
        .onKeyPress(keys: [.upArrow]) { press in
            guard !press.modifiers.contains(.command),
                  !press.modifiers.contains(.option),
                  !press.modifiers.contains(.control) else { return .ignored }
            navigate(by: -cellsPerRow)
            return .handled
        }
        .onKeyPress(keys: [.downArrow]) { press in
            guard !press.modifiers.contains(.command),
                  !press.modifiers.contains(.option),
                  !press.modifiers.contains(.control) else { return .ignored }
            navigate(by: cellsPerRow)
            return .handled
        }
        .onKeyPress(keys: [.home, .end, .pageUp, .pageDown]) { press in
            guard !press.modifiers.contains(.command),
                  !press.modifiers.contains(.option),
                  !press.modifiers.contains(.control),
                  !press.modifiers.contains(.shift) else { return .ignored }
            switch press.key {
            case .home: navigate(to: 0)
            case .end: navigate(to: model.thumbnailCount - 1)
            case .pageUp: navigate(by: -pageStride)
            case .pageDown: navigate(by: pageStride)
            default: return .ignored
            }
            return .handled
        }
        // J/K/L shuttle transport + Space toggle. Same modifier guard as the
        // zoom/capture keys so they only fire on the bare key while the strip
        // holds focus (letters allow Shift for their capitalized variants).
        .onKeyPress(keys: [.init("l"), .init("L")]) { press in
            guard !press.modifiers.contains(.command),
                  !press.modifiers.contains(.option),
                  !press.modifiers.contains(.control) else { return .ignored }
            shuttle(forward: true)
            return .handled
        }
        .onKeyPress(keys: [.init("j"), .init("J")]) { press in
            guard !press.modifiers.contains(.command),
                  !press.modifiers.contains(.option),
                  !press.modifiers.contains(.control) else { return .ignored }
            shuttle(forward: false)
            return .handled
        }
        .onKeyPress(keys: [.init("k"), .init("K")]) { press in
            guard !press.modifiers.contains(.command),
                  !press.modifiers.contains(.option),
                  !press.modifiers.contains(.control) else { return .ignored }
            playback?.pause()
            stripFocused = true
            return .handled
        }
        .onKeyPress(keys: [.space]) { press in
            guard !press.modifiers.contains(.command),
                  !press.modifiers.contains(.option),
                  !press.modifiers.contains(.control) else { return .ignored }
            togglePlayPause()
            return .handled
        }
        // Track raw geometry once. Model/zoom changes must also recompute the
        // range: they need not cause a scroll-geometry event on a short clip.
        .onScrollGeometryChange(for: ThumbnailViewport.self) { geometry in
            ThumbnailViewport(size: geometry.containerSize, offsetY: geometry.contentOffset.y)
        } action: { _, viewport in
            scrollViewport = viewport
            refreshViewport(viewport)
        }
        // A short contact sheet may never scroll. Measure the actual viewport
        // independently so the initial split-view layout starts its render too.
        .onGeometryChange(for: CGSize.self) { geometry in
            geometry.size
        } action: { size in
            viewportSize = size
            refreshViewport(scrollViewport)
        }
        .onChange(of: ObjectIdentifier(model), initial: true) { _, _ in
            refreshViewport(scrollViewport)
        }
        .onScrollPhaseChange { _, new in
            model.onScrollPhaseChange(isScrolling: new.isScrolling)
        }
        .task(id: playerIdentity) {
            await observePlayerTime()
        }
        .onChange(of: model.density) { _, _ in
            refreshViewport(scrollViewport)
            if model.followsPresentedFrame {
                updateActiveIndex(presenting: playback?.presentedFrame)
            } else {
                updateActiveIndex(at: playback?.currentTime ?? .zero)
            }
        }
        .onChange(of: model.thumbWidth) { _, _ in
            refreshViewport(scrollViewport)
        }
        .onChange(of: activeIndex) { _, _ in
            schedulePlaybackFollow()
        }
        .task {
            await monitorCmdScrollWheel()
        }
        }
        }
    }

    private var zoomControlRow: some View {
        HStack(spacing: 10) {
            Button {
                model.zoomOut()
                stripFocused = true
            } label: {
                Image(systemName: "minus.magnifyingglass")
                    .font(.system(size: 11))
            }
            .buttonStyle(.plain)
            .focusable(false)
            .foregroundStyle(theme.secondaryText)
            .help("Zoom out (−)")

            Slider(
                value: Binding(
                    get: { model.zoomLevel },
                    set: { model.setZoom($0) }
                ),
                in: 1.0...12.0
            )
            .controlSize(.mini)

            Button {
                model.zoomIn()
                stripFocused = true
            } label: {
                Image(systemName: "plus.magnifyingglass")
                    .font(.system(size: 11))
            }
            .buttonStyle(.plain)
            .focusable(false)
            .foregroundStyle(theme.secondaryText)
            .help("Zoom in (+)")

            Button {
                model.resetZoom()
                stripFocused = true
            } label: {
                Image(systemName: "arrow.counterclockwise")
                    .font(.system(size: 10))
            }
            .buttonStyle(.plain)
            .focusable(false)
            .foregroundStyle(theme.secondaryText)
            .help("Reset zoom (Command-0)")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 4)
        .background(theme.primaryBackground)
    }

    private func monitorCmdScrollWheel() async {
        let m = model
        let monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { event in
            let isCmd = event.modifierFlags.contains(.command)
            let dy = event.scrollingDeltaY
            guard isCmd, dy != 0 else { return event }
            Task { @MainActor in m.applyZoomDelta(dy) }
            return nil
        }
        defer {
            if let monitor { NSEvent.removeMonitor(monitor) }
        }
        await waitForStripTaskCancellation()
    }

    // A cell is "pinned" if any manual time falls within half a cell-interval
    // of its timestamp. Linear contains is fine — the manual list is small.
    // An exact cell is pinned when its own picture is queued.
    private func isPinned(_ request: ThumbnailRequest) -> Bool {
        if let frame = request.frame, let ordinal = frame.ordinal,
           vm.manualCaptures.contains(where: { $0.frame != nil }) {
            return vm.manualCaptures.contains { $0.frame?.ordinal == ordinal && $0.frame?.pts == frame.pts }
        }
        return isPinned(at: request.time)
    }

    private func isPinned(at time: CMTime) -> Bool {
        guard !vm.manualTimes.isEmpty, model.density > 0 else { return false }
        let halfInterval = 0.5 / model.density
        let t = CMTimeGetSeconds(time)
        return vm.manualTimes.contains { abs(CMTimeGetSeconds($0) - t) < halfInterval }
    }

    // Arrow-key navigation: step the active cell by `offset` (±1 for ←/→,
    // ±cellsPerRow for ↑/↓), seek the player to that cell's time, and bring it
    // into view. Pending input is the anchor during a seek, so held keys advance
    // even before the player's periodic observer reports the landing time.
    private func navigate(by offset: Int) {
        guard offset != 0 else { return }
        let current: Int
        if let playback {
            if let pending = playback.pendingSeekTime {
                current = model.activeThumbnail(at: pending) ?? max(0, activeIndex)
            } else if model.followsPresentedFrame, let frame = playback.presentedFrame {
                // MKV: anchor on the picture on screen, not libmpv's clock.
                current = model.activeCell(for: frame) ?? max(0, activeIndex)
            } else {
                current = model.activeThumbnail(at: playback.currentTime) ?? max(0, activeIndex)
            }
        } else {
            current = max(0, activeIndex)
        }
        navigate(to: current + offset)
    }

    private var pageStride: Int {
        let rows = max(1, Int(viewportSize.height / (cellH + 1)))
        return rows * cellsPerRow
    }

    private func navigate(to index: Int) {
        let allTimes = times
        let count = allTimes.count
        guard count > 0 else { return }
        let target = max(0, min(count - 1, index))
        if let frame = model.thumbnailRequest(atCell: target, time: allTimes[target]).frame {
            playback?.seek(to: frame)
        } else {
            playback?.seek(to: allTimes[target])
        }
        seekScrollTarget = target
    }

    private func refreshViewport(_ raw: ThumbnailViewport) {
        // The view's own size is authoritative once layout has measured it;
        // scroll callbacks can still contain transient container dimensions.
        let viewport = ThumbnailViewport(
            size: viewportSize.width > 0 && viewportSize.height > 0 ? viewportSize : raw.size,
            offsetY: raw.offsetY
        )
        guard let projection = viewport.project(
            cellWidth: cellW, density: model.density,
            duration: model.duration, count: model.thumbnailCount
        ) else { return }
        cellsPerRow = projection.columns
        // Demand and following use actual cell bounds. Never let a later raw
        // offset callback overwrite them with a lazy-grid height estimate.
    }

    private func updateActiveIndex(at time: CMTime) {
        let index = model.activeThumbnail(at: time) ?? -1
        if activeIndex != index { activeIndex = index }
    }

    /// MKV: the outline marks the presented picture's cell; no key (equal-PTS tie, nothing shown) clears it.
    private func updateActiveIndex(presenting frame: MediaFrame?) {
        let index = frame.flatMap(model.activeCell(for:)) ?? -1
        if activeIndex != index { activeIndex = index }
    }

    private func schedulePlaybackFollow() {
        guard activeIndex >= 0, seekScrollWork == nil, followScrollWork == nil,
              !visibleRows.contains(activeIndex / cellsPerRow) else { return }
        // Throttle, not trailing debounce: later playback ticks update activeIndex
        // without restarting this timer, even at one thumbnail per video frame.
        followScrollWork = Task { @MainActor in
            do { try await Task.sleep(for: .milliseconds(80)) }
            catch { return }
            followScrollWork = nil
            guard seekScrollWork == nil, activeIndex >= 0,
                  !visibleRows.contains(activeIndex / cellsPerRow) else { return }
            playbackScrollTarget = activeIndex
        }
    }

    // MARK: - Player time observation

    private var playerIdentity: ObjectIdentifier? {
        playback.map { ObjectIdentifier($0) }
    }

    private func observePlayerTime() async {
        guard let playback else { activeIndex = -1; return }
        var previousTime = playback.currentTime
        let followsPresented = model.followsPresentedFrame
        if followsPresented {
            updateActiveIndex(presenting: playback.presentedFrame)
        } else {
            updateActiveIndex(at: previousTime)
        }
        defer {
            seekScrollWork?.cancel()
            seekScrollWork = nil
            followScrollWork?.cancel()
            followScrollWork = nil
        }
        // The controller's 30 Hz clock, which also reports time jumps and play/pause changes.
        for await event in playback.events() {
            if followsPresented, case .presented(let frame) = event {
                updateActiveIndex(presenting: frame)
                continue
            }
            guard case .time(let time) = event else { continue }
            let delta = abs(CMTimeGetSeconds(time) - CMTimeGetSeconds(previousTime))
            previousTime = time
            if !followsPresented { updateActiveIndex(at: time) }
            // Preserve seek-sized jump detection and the 150 ms trailing debounce.
            if delta > 0.5 {
                followScrollWork?.cancel()
                followScrollWork = nil
                seekScrollWork?.cancel()
                seekScrollWork = Task { @MainActor in
                    do { try await Task.sleep(for: .milliseconds(150)) }
                    catch { return }
                    seekScrollWork = nil
                    // A scene selection positions the strip one thumbnail before the cut.
                    // Keep that context when the player confirms the same seek.
                    if vm.rangeNavigation?.time != time || !visibleRows.contains(activeIndex / cellsPerRow) {
                        seekScrollTarget = activeIndex
                    }
                }
            }
        }
    }
}

/// Keep each registration alive until its SwiftUI task is cancelled, then let its defer remove it.
private func waitForStripTaskCancellation() async {
    let lifetime = AsyncStream<Void> { _ in }
    for await _ in lifetime {}
}

/// Identify the layout that produced a reduced measurement so a pending
/// preference update cannot apply demand to a replacement model or zoom.
private struct MeasuredViewport: Equatable {
    let modelID: ObjectIdentifier
    let density: Double
    let cellWidth: CGFloat
    let projection: ThumbnailViewport.Projection?
}

private struct MeasuredViewportKey: PreferenceKey {
    static let defaultValue: MeasuredViewport? = nil

    static func reduce(value: inout MeasuredViewport?, nextValue: () -> MeasuredViewport?) {
        if let next = nextValue() { value = next }
    }
}

/// Stable indexed bounds serve both the selection outline and visible demand.
private struct ActiveCellBoundsKey: PreferenceKey {
    static let defaultValue: [Int: Anchor<CGRect>] = [:]

    static func reduce(value: inout [Int: Anchor<CGRect>], nextValue: () -> [Int: Anchor<CGRect>]) {
        value.merge(nextValue(), uniquingKeysWith: { _, latest in latest })
    }
}

/// Owns the 30 Hz readout state so time ticks never invalidate the grid.
private struct StripTransportBar: View {
    @Environment(\.workspaceTheme) private var theme

    let model: StripModel
    let playback: (any PlaybackController)?
    let frameIndex: SourceFrameIndex?
    let togglePlayPause: () -> Void
    let stripFocused: FocusState<Bool>.Binding
    @State private var currentTime: CMTime = .zero
    @State private var presentedFrame: MediaFrame?
    @State private var isPlaying = false

    // MARK: - Transport bar (play/pause · selected-frame timecode · zoom scale)

    var body: some View {
        HStack(spacing: 12) {
            Button {
                togglePlayPause()
                stripFocused.wrappedValue = true
            } label: {
                Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 15))
                    .frame(width: 16)
            }
            .buttonStyle(.plain)
            .focusable(false)
            .foregroundStyle(theme.primaryText)
            .help("Play/Pause (Space) · J/K/L shuttle · Option-Left/Right Arrow jump 30s · Shift-Left/Right Arrow jump 1min")

            // Selected frame: frame-accurate timecode + absolute frame index.
            // The frame number rides in a worst-case-width field (hidden
            // template) so the right-hand scale doesn't jitter as it ticks.
            HStack(spacing: 6) {
                Text(timecodeString)
                Text("·")
                    .foregroundStyle(theme.secondaryText)
                ZStack(alignment: .leading) {
                    Text("frame \(totalFrames)").hidden()
                    Text("frame \(frameNumber)")
                }
                .foregroundStyle(theme.secondaryText)
            }
            .font(.system(size: 14, weight: .thin).monospacedDigit())

            Spacer()

            // Zoom scale: how many source frames fall between two thumbnails,
            // plus the real-time gap. Collapses to "every frame · 1:1" at max.
            HStack(spacing: 5) {
                Image(systemName: "ruler")
                    .font(.system(size: 10))
                Text(scaleString)
            }
            .font(.system(size: 11, weight: .regular).monospacedDigit())
            .foregroundStyle(theme.secondaryText)
            .help("Spacing between thumbnails at the current zoom")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(theme.secondaryBackground)
        .task(id: playerIdentity) { await observePlayback() }
    }

    private var timecodeString: String {
        if model.followsPresentedFrame {
            // MKV: the presented picture's exact source time.
            return model.playheadTimecode(at: presentedFrame?.presentationTime ?? currentTime)
        }
        return model.playheadTimecode(at: currentTime)
    }

    private var frameNumber: String {
        if model.followsPresentedFrame {
            return model.frameNumber(for: presentedFrame).map(String.init) ?? "—"
        }
        if let frameIndex {
            return frameIndex.frame(at: currentTime).map { String($0.ordinal) } ?? "—"
        }
        return String(model.nominalFrame(at: currentTime))
    }

    private var totalFrames: Int {
        if let index = model.frameIndex { return max(0, index.count - 1) }
        return TimestampFormatter.frameNumber(
            from: CMTime(seconds: model.duration, preferredTimescale: 600),
            fps: model.nominalFPS
        )
    }

    private var scaleString: String {
        let n = model.framesPerThumbnail
        if n <= 1 { return "every frame · 1:1" }
        let secs = model.secondsPerThumbnail
        let gap = secs < 1
            ? String(format: "%.0fms", secs * 1000)
            : String(format: "%.2fs", secs)
        return "every \(n) fr · \(gap)"
    }

    private var playerIdentity: ObjectIdentifier? {
        playback.map { ObjectIdentifier($0) }
    }

    /// One event stream drives the readout and the play/pause icon. It starts with the current
    /// state, and rate events also arrive when playback ends and the clock stops.
    private func observePlayback() async {
        guard let playback else { currentTime = .zero; isPlaying = false; return }
        currentTime = playback.currentTime
        presentedFrame = playback.presentedFrame
        isPlaying = playback.rate != 0
        for await event in playback.events() {
            switch event {
            case .time(let time):
                if currentTime != time { currentTime = time }
            case .presented(let frame):
                if presentedFrame != frame { presentedFrame = frame }
            case .rate(let rate):
                isPlaying = rate != 0
            default:
                break
            }
        }
    }
}
