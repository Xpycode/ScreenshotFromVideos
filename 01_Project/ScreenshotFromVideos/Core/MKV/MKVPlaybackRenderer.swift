//
//  MKVPlaybackRenderer.swift
//  ScreenshotFromVideos
//
//  The render queue of the MKV player (direct-MKV task 2.2). One serial queue owns the CGL
//  context, libmpv's render context and a small pool of IOSurfaces. Each render call draws one
//  picture into a free surface and returns the drawn-frame tag of that same call; the pair is
//  handed to the main actor as one `Presentation`, which shows the surface and publishes the key
//  together. Nothing here decides identity: it only keeps pixels and tag paired.
//

import Foundation
import IOSurface
import MKVPlayerShim
import Synchronization

final class MKVPlaybackRenderer: @unchecked Sendable {
    /// One render call: the surface it drew into and the tag libmpv filled for it.
    struct Presentation: @unchecked Sendable {
        let sequence: UInt64
        /// Holds the drawn pixels; pinned (never re-rendered) until the main actor unpins it.
        let surface: IOSurfaceRef
        let tag: MKVPShimDrawnFrame
        /// Monotonic time the render call returned (nanoseconds, `DispatchTime.uptimeNanoseconds`).
        let renderedAt: UInt64
        var hasPicture: Bool { tag.flags & MKVPS_DRAWN_PICTURE != 0 }
        var isFilled: Bool { tag.flags & MKVPS_DRAWN_FILLED != 0 }
    }

    enum RendererError: LocalizedError {
        case setup(String)
        case unpatchedLibrary(String)
        var errorDescription: String? {
            switch self {
            case .setup(let reason): "The MKV player could not start: \(reason)"
            case .unpatchedLibrary(let reason): "The bundled libmpv is not the patched build: \(reason)"
            }
        }
    }

    private let queue = DispatchQueue(label: "com.lucesumbrarum.ScreenshotFromVideos.mkv-render", qos: .userInteractive)
    private let width: Int
    private let height: Int
    private let onPresentation: @Sendable (Presentation) -> Void
    private let log: @Sendable (String) -> Void

    // Confined to `queue`.
    private var shim: OpaquePointer?
    private var pool: [IOSurfaceRef] = []
    private var held = false
    private var redrawRequested = false
    private var closed = false
    private var sequence: UInt64 = 0

    /// Surfaces handed to the main actor and not yet released (shown or waiting to be shown).
    private let pinned = Mutex<Set<IOSurfaceID>>([])
    /// Coalesces libmpv's update callbacks into one pending pump.
    private let pumpScheduled = Atomic<Bool>(false)

    private static let poolLimit = 8

    /// Creates the render context on the render queue and proves, with one render call before any
    /// file is loaded, that the loaded libmpv fills the drawn-frame tag (FILLED, no picture).
    init(mpv: OpaquePointer, width: Int, height: Int, log: @escaping @Sendable (String) -> Void,
         onPresentation: @escaping @Sendable (Presentation) -> Void) throws {
        self.width = max(width, 16)
        self.height = max(height, 16)
        self.log = log
        self.onPresentation = onPresentation
        let context = Unmanaged.passUnretained(self).toOpaque()
        let failure: RendererError? = queue.sync {
            var error = [CChar](repeating: 0, count: 300)
            guard let created = mkvps_renderer_create(mpv, { context in
                guard let context else { return }
                Unmanaged<MKVPlaybackRenderer>.fromOpaque(context).takeUnretainedValue().scheduleUpdate()
            }, context, &error, error.count) else {
                return .setup(error.withUnsafeBufferPointer { String(cString: $0.baseAddress!) })
            }
            shim = created
            guard let probe = Self.makeSurface(width: 16, height: 16) else { return .setup("no IOSurface") }
            var tag = MKVPShimDrawnFrame()
            let rc = mkvps_renderer_render(created, probe, 0, &tag)
            mkvps_renderer_forget_surface(created, probe)
            if rc < 0 { return .setup("render self-check failed (\(rc))") }
            guard tag.flags & MKVPS_DRAWN_FILLED != 0 else {
                return .unpatchedLibrary("MPV_RENDER_PARAM_DRAWN_FRAME_INFO was not filled")
            }
            guard tag.flags & MKVPS_DRAWN_PICTURE == 0 else {
                return .unpatchedLibrary("a picture was reported before any file was loaded")
            }
            return nil
        }
        if let failure {
            close()
            throw failure
        }
        log("render: drawn-frame self-check FILLED, no picture before load; surface \(self.width)x\(self.height)")
    }

    // libmpv holds an unretained pointer to this object. No fallback close() here: the last release
    // can happen on the render queue itself, where close()'s queue.sync would deadlock.
    deinit {
        assert(closed, "MKVPlaybackRenderer released without close()")
    }

    /// libmpv's update callback (any libmpv thread): schedule one pump on the render queue.
    private func scheduleUpdate() {
        guard !pumpScheduled.exchange(true, ordering: .acquiringAndReleasing) else { return }
        queue.async { [self] in
            pumpScheduled.store(false, ordering: .releasing)
            pump()
        }
    }

    /// Renders once even without a new frame (after a seek settles or a hold is released, mpv may
    /// have promoted a frame without asking for a render; only a redraw shows it).
    func requestRedraw() {
        queue.async { [self] in
            redrawRequested = true
            pump()
        }
    }

    /// Test and evidence hook (the experiment's presentation barrier): while held no render call is
    /// made, so the surface keeps its picture while libmpv decodes and queues what was requested.
    func setHold(_ hold: Bool) {
        queue.async { [self] in
            held = hold
            if !hold { redrawRequested = true }
            log("render: barrier \(hold ? "HELD" : "released")")
            pump()
        }
    }

    /// The main actor no longer shows or waits to show this surface.
    func unpin(_ surface: IOSurfaceRef) {
        let id = IOSurfaceGetID(surface)
        _ = pinned.withLock { $0.remove(id) }
    }

    /// Frees the render context (before the mpv core is destroyed), the GL objects and the pool.
    /// Idempotent and synchronous; libmpv never calls the update callback after it returns.
    func close() {
        queue.sync {
            guard !closed else { return }
            closed = true
            if let shim {
                mkvps_renderer_free(shim)
                self.shim = nil
            }
            pool.removeAll()
        }
    }

    // MARK: - Render queue

    private func pump() {
        guard !closed, let shim else { return }
        let update = mkvps_renderer_update(shim)
        let newFrame = update & MKVPS_UPDATE_FRAME != 0
        guard !held, newFrame || redrawRequested else { return }
        redrawRequested = false
        guard let surface = takeSurface() else {
            log("render: no free surface; render skipped")
            return
        }
        var tag = MKVPShimDrawnFrame()
        mkvps_renderer_render(shim, surface, 1, &tag)
        sequence += 1
        _ = pinned.withLock { $0.insert(IOSurfaceGetID(surface)) }
        onPresentation(Presentation(sequence: sequence, surface: surface, tag: tag,
                                    renderedAt: DispatchTime.now().uptimeNanoseconds))
    }

    /// A surface that is neither pinned by the main actor nor still used by the window server.
    private func takeSurface() -> IOSurfaceRef? {
        let pinnedNow = pinned.withLock { $0 }
        if let free = pool.first(where: { !pinnedNow.contains(IOSurfaceGetID($0)) && !IOSurfaceIsInUse($0) }) {
            return free
        }
        if pool.count < Self.poolLimit, let surface = Self.makeSurface(width: width, height: height) {
            pool.append(surface)
            return surface
        }
        // Every pooled surface is pinned or still on screen: reuse an unpinned one rather than stall.
        return pool.first(where: { !pinnedNow.contains(IOSurfaceGetID($0)) })
    }

    static func makeSurface(width: Int, height: Int) -> IOSurfaceRef? {
        let properties: [CFString: Any] = [
            kIOSurfaceWidth: width,
            kIOSurfaceHeight: height,
            kIOSurfaceBytesPerElement: 4,
            kIOSurfacePixelFormat: 0x4247_5241,  // 'BGRA'
        ]
        return IOSurfaceCreate(properties as CFDictionary)
    }
}
