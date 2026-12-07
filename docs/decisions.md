# Decisions — ScreenshotFromVideos

Long-form rationale for architectural and design decisions. PROJECT_STATE.md's "Key Decisions" section is the TL;DR index pointing here.

### Seek coalescing lifecycle (2026-10-29; accepted)
Repeated exact navigation seeks interrupt decoder work, so the strip now waits for completion and chases only the latest requested target, following Apple QA1820. Zero tolerances are retained to preserve frame/cell correspondence. Relative input uses pending intent while a seek runs, then the player's current time; using only the periodic-observer index would lose rapid input between completion and the next observer callback.

Reset discards queued intent but retains knowledge of outstanding per-player seeks until their callbacks arrive. Clearing the flight flag on reset would permit overlap when a player is reused before an old completion. Player/item identity, lifecycle token and request revision distinguish old callbacks from fresh intent; interrupted seeks do not retry forever without new input. A plain MainActor class held in view State avoids reintroducing observable per-seek invalidation. Tests use an injected completion boundary; real decode/key/scroll timing remains a separate runtime gate. The user passed the finite runtime batch. Task 3.2 trace confirms animated seek scrolling reports isScrolling=true and uses the existing 80 ms debounce; no extra gating added. Probe removed after saving evidence.

Decisions appear in roughly chronological order within each topic so the path of thinking is visible. Older entries that have been superseded are retained with a note rather than deleted.

---

## 1. Project Foundation

### Build tooling: xcodegen
**Date:** project start (Phase 0); regen-requirement claim corrected 2026-05-28
**Decision:** Drive `.xcodeproj` from `01_Project/project.yml` via xcodegen. Regenerate with `cd 01_Project && xcodegen generate` after any structural change — including adding or moving a `.swift` file.
**Why:** A pbxproj is unreviewable in PRs and merges badly. `project.yml` is human-readable, regenerable, and the source of truth.
**Consequences:** Never hand-edit pbxproj — changes vanish on next regen. **The sources glob is resolved at `xcodegen generate` time, not at `xcodebuild` time** — so new files do NOT auto-include in the build. An earlier note in this project (and in `POLISH_PLAN_post_phase5.md`) claimed otherwise; the polish-Item-2 build failure on 2026-05-28 (`cannot find type 'ExportFormat'` on the first build after creating `Models/ExportFormat.swift`) disproved it. Any session that adds/moves a file in `ScreenshotFromVideos/` subtrees must run `xcodegen generate` before the next `xcodebuild`, or accept a build failure first.

### macOS 15.0 / Swift 6.0 / SwiftUI / notarized non-sandboxed
**Date:** project start
**Decision:** Target macOS 15.0+, Swift 6.0 strict concurrency, SwiftUI, hardened runtime, notarized but not sandboxed.
**Why:** This is a personal tool first, distribution-ready second. Non-sandboxed avoids the security-scoped-bookmark dance for output folders. Swift 6 because that's what the sibling apps already use. macOS 15 because `onModifierKeysChanged`, `onScrollPhaseChange`, and the AsyncSequence form of `images(for:)` all need it.

### Bundle ID: `com.lucesumbrarum.ScreenshotFromVideos`, team FDMSRXXN73
**Date:** project start
**Note:** Internal identifiers (bundle ID, repo folder, Xcode target, scheme) intentionally kept as `ScreenshotFromVideos` even after the user-facing rename to "Stills From Video" (Phase 4.5). Internal ≠ marketing.

---

## 2. Code Lineage and Lift Strategy

### Lift strategy: distill, don't copy whole
**Date:** Phase 1
**Decision:** When pulling code from sibling apps (VideoWallpaper, CropBatch), write small focused files (≤120 lines) rather than copy-pasting whole files.
**Why:** The sibling apps have their own assumptions (sandbox state, view-model shapes, target macOS) that don't all transfer. Copying whole files drags in dead code and confuses future-me about what's actually in use here.
**Consequences:** Each lifted file gets a header comment naming its source. Some lifts produce a fraction of the original.

### Graphics lifts need a visual smoke
**Date:** Phase 4.5 (icon work)
**Decision:** Graphics code (CGContext, coordinate transforms, image generation) must be visually verified after lift — clean build is not enough.
**Why:** Context type, coordinate origin, and color-space defaults can differ from the original. The icon generator caught this — looked fine at compile time, would have produced an upside-down filmstrip if not visually checked.

---

## 3. Extraction Pipeline

### Batch API: `AVAssetImageGenerator.images(for: [CMTime])`
**Date:** Phase 1
**Decision:** Use the macOS 13+ AsyncSequence API. The older callback API (`generateCGImagesAsynchronously(forTimes:completionHandler:)`) is banned.
**Why:** The callback API crashes under Swift 6 strict concurrency (Apple DTS #761194). The AsyncSequence form is safe and integrates cleanly with structured concurrency.

### Cancellation: `withTaskCancellationHandler { generator.cancelAllCGImageGeneration() }`
**Date:** Phase 1 (export pipeline), reaffirmed Phase 5 Wave 6.1 (thumbnail renderer)
**Decision:** Any consumer of `images(for:)` MUST wrap the loop in `withTaskCancellationHandler` with `onCancel: { generator.cancelAllCGImageGeneration() }`.
**Why:** `images(for:)` does NOT honor Swift `Task` cancellation promptly. `task.cancel()` flips the flag but the AsyncSequence keeps yielding while VTDecoderXPCService keeps decoding. Confirmed twice in this project — once during export, once when fast pinch on a 5-min clip saturated VTDecoderXPCService at 430% CPU and made the Mac unresponsive (2026-05-28 Wave 6.1).
**Consequences:** Belt-and-suspenders. `Task.checkCancellation()` inside the loop is still useful but it's not sufficient on its own. **See §8** — this cancellation requirement is exactly what makes sharing one generator across batches unsafe.

### Concurrency shape: `@MainActor @Observable` view-model with one `Task<Void, Never>`
**Date:** Phase 2
**Decision:** No custom actor. No AsyncStream wrapping. The view-model is `@MainActor`, owns one render task, and updates progress via a `@MainActor` callback per iteration.
**Why:** A custom actor is overkill for a single user-driven export task. The hop-to-main-actor cost per progress update is negligible. AsyncStream wrapping adds backpressure machinery we don't need.

### `TaskGroup` rejected for frame extraction
**Date:** Phase 2
**Decision:** Do not parallelize frame extraction with `TaskGroup`.
**Why:** `images(for:)` already exploits sequential GOP decoding internally. Multiple concurrent generators on the same asset hurt more than they help (re-decoding overlapping keyframes).

### Times sorted ascending before passing to `images(for:)`
**Date:** Phase 2; manual list also sorted on insert from 2026-05-28
**Decision:** `TimeListGenerator.times(for: .timestamps(_:))` sorts ascending; filename indices are assigned in delivery order so on-disk numbering is chronological by clip time. The right-pane manual list also sorts on insert (added 2026-05-28) so UI row order matches export order.
**Why:** `images(for:)` benefits from sequential GOP decoding when times are sorted. The earlier "filename index preserves *requested* order" aspiration was overridden in practice by this upstream sort; aligning the UI to that is simpler than removing the sort.

### Filename collisions: `_1`, `_2`, … suffix; never overwrite
**Date:** Phase 2
**Decision:** Append `_N` suffix on filename collision.

### `autoreleasepool` only around the PNG encode
**Date:** Phase 2
**Decision:** Wrap only the PNG encode step in `autoreleasepool`. Swift Concurrency handles the rest on Darwin.

### Default seek tolerance `.zero` (export); per-zoom for the strip
**Date:** Phase 2 (export); Phase 5 Wave 3 (strip)
**Decision:** Export pipeline always uses `.zero / .zero` (sample-accurate). Strip uses `.zero` when density ≥ 5/sec, else `±0.5s` (snaps to nearest I-frame, faster).

---

## 4. UI Architecture

### Discrete UI fields are the source of truth
**Date:** Phase 2 Wave 2
**Decision:** The view-model exposes `tab`, `intervalUnit`, `intervalSeconds`, `intervalFrames`, `manualTimes` separately; `buildRequest()` resolves them into a locked `ExtractionMode` at Export time. No redundant `mode` field on the view-model.

### TimelineView over periodic time observer for current-time label
**Date:** Phase 3
**Decision:** Use `TimelineView(.periodic)` for the visible current-time label. Use `addPeriodicTimeObserver` only when other code (e.g., strip auto-scroll) needs the actual playback callback.
**Why:** No observer token to manage, no leak risk for purely-cosmetic time displays.

### `SplitViewAutosaveHelper` lifted from cookbook
**Date:** Phase 4 Wave 4
**Decision:** Persist split-view divider positions via `NSSplitView.autosaveName`. Lifted verbatim from `cookbook/01-window-layouts.md`. Used for both horizontal (`MainSplit`) and vertical (`LeftPaneVSplit`) splits.

### `Theme` stays a static enum (for now)
**Date:** Phase 4 Wave 4
**Decision:** `Theme` is a static enum read via `Theme.primaryBackground`, not an `EnvironmentKey`. Skipped from the original plan.
**Why:** No per-scheme tokens needed yet (dark-mode-only app). When the deferred light-mode toggle ships, this is the time to revisit and convert `Theme` to an `EnvironmentKey`-backed struct.
**Update 2026-11-08 (light mode shipped, user-accepted):** `Theme` stays a static enum. The tokens became adaptive `Color`s (an `NSColor` dynamic provider keyed on `NSAppearance`), so no `EnvironmentKey` is needed. The dark values are the unchanged floor; the light values are Conjoyn's soft-gray palette. The Appearance menu (Match System / Light / Dark, default Dark, `@AppStorage("appearancePreference")`) sets `NSApp.appearance`, not `.preferredColorScheme`. That choice also covers the standalone Help window, and the `nil` case cleanly returns to following the system. On-accent, on-video and burn-in whites stay white on purpose.

### `@State var vm` at App level, not in ContentView
**Date:** Phase 4.5
**Decision:** The root view-model lives on the App struct, not ContentView.
**Why:** The `Commands { ... }` block on `WindowGroup` needs to capture the same view-model instance for menu actions to work. Single-window app — multi-window would need `@FocusedValue` instead.

### App renamed user-facing to "Stills From Video"
**Date:** 2026-05-27 (Phase 4.5)
**Decision:** `CFBundleName` and `CFBundleDisplayName` → "Stills From Video". All internal identifiers kept as `ScreenshotFromVideos`.
**Why:** "Screenshot" implies screen capture, but the app accepts arbitrary video files. "Still" is the established cinematography term for an extracted frame. The macOS menu bar reads `CFBundleName` — both bundle strings must match for the rename to read clean.
**Update 2026-11-08:** user asked that the name be "Stills From Video" everywhere user-facing. `PRODUCT_NAME` → "Stills From Video" so the `.app` file (Finder, /Applications, DMG) matches; `PRODUCT_MODULE_NAME` pinned to `ScreenshotFromVideos`. Target, scheme, bundle ID, folder and GitHub repo stay internal `ScreenshotFromVideos` (bundle ID change would orphan Sparkle updates; repo rename would put `SUFeedURL` on a GitHub redirect).

### No ⌘⇧O for output folder
**Date:** Phase 4.5
**Decision:** Skip the dedicated keyboard shortcut for output-folder selection.
**Why:** The right-pane "Choose folder" button is right there. Users set output folder once per session — a menu duplicate is redundant.

### Preferences pattern: dedicated enum + UserDefaults
**Date:** Phase 4.5
**Decision:** `App/Preferences.swift` enum with static read/write functions. View-model properties declared without default values, populated in `init()` from `Preferences.*()`, write-throughs via `didSet`. `manualTimes` left transient.
**Why:** The no-default trick avoids spurious writes during init (Swift skips `didSet` on first assignment in init). `nonisolated(unsafe) static let defaults = UserDefaults.standard` is the Swift-6 strict-concurrency escape hatch — `UserDefaults` is documented thread-safe but Foundation doesn't conform it to `Sendable`.

---

## 5. Phase 5 — Thumbnail Strip

### Contact-sheet grid over horizontal filmstrip
**Date:** 2026-05-27 (Wave 2 pivot)
**Decision:** Strip is a `LazyVGrid(.adaptive)` with active-cell border indicator, not a single-row `LazyHStack` with vertical playhead bar.
**Why:** Original plan called for iMovie/FCP-style filmstrip. User asked for multi-row wrapping after seeing empty vertical space. Grid pattern matches QuickTime's keyframe-export UI and the Photos browser — valid prior art.
**Consequences:** Playhead bar removed; active-cell border replaces it. Visible time range derived from `firstRow × cellsPerRow → lastRow × cellsPerRow`.

### Player ↔ strip split is user-adjustable
**Date:** 2026-05-27 (Wave 2)
**Decision:** Player and strip wrapped in `VSplitView` with `autosaveSplitView(named: "LeftPaneVSplit")`. Player `minHeight: 120`, strip `minHeight: 100, idealHeight: 320`. Footer stays outside the split.

### `.frame(maxWidth: .infinity)` on vertical-scroll containers in `VSplitView`
**Date:** 2026-05-27 (Wave 2 bugfix)
**Decision:** Any `ScrollView(.vertical)` containing a `LazyVGrid` inside a `VSplitView` must explicitly fill horizontally.
**Why:** Without it, `ScrollView(.vertical)` reports a narrow intrinsic content width (= one cell), and `VSplitView` matches both panes to that — entire split column collapses.

### `MagnifyGesture`: snapshot the baseline, don't compound
**Date:** 2026-05-27 (Wave 3 bugfix)
**Decision:** Apply `MagnifyGesture.value.magnification` against `zoomBaseline` (captured in `onMagnifyStart` and `commitZoom`), NOT against the live `zoomLevel`.
**Why:** `magnification` is **absolute** from gesture start (1.0 at start), not a per-tick delta. Multiplying `zoomLevel * magnification` per tick compounds: even tiny pinches send zoom straight to the max clamp within ~50ms. Symptom of the wrong pattern is unmistakable once seen.

### All zoom input paths converge on `setZoom(_:)`
**Date:** 2026-05-27 (Wave 3+)
**Decision:** Menu commands, keyboard, scroll-wheel, and slider all route through `StripModel.setZoom(_:)`. `setZoom` clamps to [1, 12] AND re-syncs `zoomBaseline` to the new value.
**Why:** Without baseline sync, pinching after a slider/menu/wheel zoom snaps back to the baseline at last `onMagnifyStart`. `onZoomChange` is pinch-only and not a sufficient choke point.

### `@FocusedValue` for view-scoped menu commands
**Date:** 2026-05-27 (Wave 3+)
**Decision:** `LeftPaneView` publishes a `StripZoomActions` struct via `.focusedSceneValue(\.stripZoom, …)`; `ZoomCommands` reads via `@FocusedValue(\.stripZoom)` and `.disabled(zoom == nil)` greys the menu out when no video is loaded.
**Why:** `StripModel` lives inside `LeftPaneView` as `@State private var stripModel: StripModel?`. Hoisting it to App level just to feed menu commands would force the metadata-driven lifecycle up there too. `@FocusedValue` is the cleaner indirection.

### `⌘`+scroll-wheel via `NSEvent.addLocalMonitorForEvents`
**Date:** 2026-05-27 (Wave 3+)
**Decision:** Catch `⌘`+scroll-wheel via `NSEvent.addLocalMonitorForEvents(matching: .scrollWheel)` in a `.task` on the strip, not via NSViewRepresentable.
**Why:** NSViewRepresentable overlay would need `nextResponder?.scrollWheel(with:)` pass-through, which is fragile in SwiftUI's responder chain. Local monitor returns the event by default (pass-through), returns nil to consume (when ⌘ held). Lifecycle: monitor removed in `defer` of the task.

### `.onKeyPress(keys:)` form for modifier-filterable handlers
**Date:** 2026-05-27 (Wave 3+)
**Decision:** Use `.onKeyPress(keys: [.init("+"), …])` over `.onKeyPress(_:)` when the handler needs to read modifier flags.
**Why:** The single-key form defaults to a zero-arg action closure; the keys-array form only has the `(KeyPress) -> Result` overload, which disambiguates cleanly.

### Cell-side fallback cascade for zoom-transition flash
**Date:** 2026-05-27 (Wave 3+)
**Decision:** `ThumbnailCellView.bestImage()` resolves: exact `(time, bucket)` → same time at other buckets `[240, 120, 60]` → `@State lastImage: CGImage?` (kept across cell rebinds via `.onChange(of: cellIdentity) { syncLastImage() }`).
**Why:** Both `widthBucket` and density-driven `timeMillis` change at most zoom transitions → new cache key misses entirely → placeholder flash. Alternatives rejected: snap timestamps to 100ms grid (only helps zoom-out); centralized nearest-time lookup (NSCache doesn't support iteration).
**Consequences:** ~5 MB extra resident for 100 visible cells. Cell-scoped, evaporates on LazyVGrid unload.

### `.allowsHitTesting(false)` on decorative overlays
**Date:** 2026-05-27 (Wave 4.1)
**Decision:** Active-cell border overlay (`Rectangle().strokeBorder(...)`) gets `.allowsHitTesting(false)`. As a general rule: any decorative overlay inside a tap-handling view.
**Why:** SwiftUI hit-tests by **layout shape, not visual shape**. A `strokeBorder` has a full-rect hit region despite painting only the border line — without the modifier, taps on the active cell would be swallowed.

### `.rounded()` not `.rounded(.down)` in `activeIndex`
**Date:** 2026-05-27 (Wave 4.1 bugfix)
**Decision:** `activeIndex = (currentTime × density).rounded()`.
**Why:** AVPlayer's sample-accurate seek lands on the frame *containing* the target time and reports `currentTime()` as that frame's *start* time — ε below the target whenever target doesn't align to a frame boundary (common at fractional density). `.rounded(.down)` pushed the border one cell left of the clicked cell. Round-to-nearest tolerates the undershoot.

### Sample-accurate seek (`.zero/.zero`) for click-to-seek
**Date:** 2026-05-27 (Wave 4.1)
**Decision:** Click-to-seek uses `seek(to:toleranceBefore:.zero, toleranceAfter:.zero)`.
**Why:** User clicked a *specific* thumb — they expect to land on its frame, not the nearest keyframe minus 0.5s. The decoding-delay cost cited in Apple's *"Controlling the transport behavior of a player"* article only matters for continuous-scrub UIs.

### `onModifierKeysChanged` over `TapGesture.modifiers(.command)`
**Date:** 2026-05-27 (Wave 4 plan rewrite)
**Decision:** Detect ⌘-held state via `onModifierKeysChanged(mask: .command, initial: false)` (macOS 15+) tracked into `@State`, branched inside `.onTapGesture`. Fallback: synchronous `NSEvent.modifierFlags.contains(.command)` at tap time.
**Why:** `TapGesture.modifiers(_:)` has been flaky on macOS for years (Apple DevForums #654154, ongoing 2024–2025 reports).
**Consequences:** Wave 4.2 used both APIs simultaneously — state-tracked variable for the normal case, in-closure NSEvent read for focus-race edge cases.

### Manual list sorted by clip time on insert
**Date:** 2026-05-28 (after Wave 4.2)
**Decision:** `captureCurrentFrame()` and `captureFrame(at:)` both route through a private `insertManualTime(_:)` helper that finds sorted position via `firstIndex { CMTimeGetSeconds($0) > CMTimeGetSeconds(time) }` and `insert(_:at:)`.
**Why:** Right-pane manual list is a destination preview — row N corresponds to filename `_N`. The aspirational "filename index preserves *requested* order" decision was overridden in practice by the existing ascending sort in `TimeListGenerator`. Aligning the UI to that is simpler than removing the upstream sort.
**Side effect:** `captureCurrentFrame()` now also dedupes (it didn't before; `captureFrame(at:)` already did). Trade-off: "remove the last row to undo the last capture" affordance is gone — strip cell-dot + footer-count already signal capture.

### Bare `M` on focused strip routes to `captureCurrentFrame()`
**Date:** 2026-05-28
**Decision:** `.onKeyPress(keys: [.init("m"), .init("M")])` with the same `⌘/⌥/⌃` modifier-filter guards as the +/-/0 zoom keys.
**Why:** Scoped to strip focus so it doesn't shadow `M` typed into right-pane interval TextFields. App-wide via Commands would.

### Placeholder visually distinct from strip background
**Date:** 2026-05-28 (Wave 5)
**Decision:** Empty cell placeholder is `Color(white: 0.07)`. Strip background remains `Theme.secondaryBackground`.
**Why:** Both had been `Theme.secondaryBackground` (~0.15 grey), making empty cells invisible against the strip. Now the 1pt cell-spacing gap shows the lighter strip background through — empty grid reads as "many dark cells separated by lighter dividers" → "loading", not "void".

### Debounce only while actively interacting
**Date:** 2026-05-28 (Wave 5)
**Decision:** `StripModel.scheduleRender()` gates its 80ms `Task.sleep` on `isScrolling || isMagnifying`.
**Why:** During continuous scroll/pinch the debounce prevents render thrash. The moment a phase ends, the next `scheduleRender` call reads both flags false → no sleep → renders within one frame.

### Player-seek auto-scroll via delta-detection
**Date:** 2026-05-28 (Wave 5)
**Decision:** A delta > 0.5s between consecutive periodic-time-observer ticks counts as a seek; `seekScrollTarget = activeIndex` then triggers `ScrollViewReader.scrollTo(target, anchor: .center)` over 0.15s.
**Why:** Brings the active cell into view when the user clicks elsewhere in AVPlayer's seek bar or click-to-seeks on an off-screen thumb. Natural per-tick deltas (≤33ms) don't trigger it, so manual scroll position is respected during playback.

### Design target: 30s–2min clips; long-clip optimization out of scope
**Date:** 2026-05-28 (Wave 5)
**Decision:** The app targets short clips (30s to 2min). Multi-hour clips work but visible rendering lag is acknowledged-imperfect and explicitly NOT on the optimization roadmap.
**Why:** Use case is screen-recording context for Claude Code. Mitigations that would help long clips (hot+cold task split, virtualized rows, coarser default density at high duration) are documented but not planned.

### In-flight decode cap: 256, prioritized by visible center
**Date:** 2026-05-28 (Wave 6.1 fix — mid-matrix)
**Decision:** `StripModel.scheduleRender` caps the requested times list at 256 per render batch, sorted by `abs(CMTimeGetSeconds(time) - visibleCenter)` ascending. Off-center prefetch loses first when the cap bites.
**Why:** During fast pinch, `visibleTimeRange` is stale (it's set by scroll-geometry callback, lags zoom by frames), so `prefetchRange × new density` can compute hundreds of cells. Combined with the AVF cancellation bug above, this saturated VTDecoderXPCService at 430% CPU on a 5-min clip (within design target) and made the Mac unresponsive — user had to force-quit.
**Emergent UX:** Cells render outward from the viewport center, which reads as a "blooming" effect — accidentally nicer than uniform fill.

---

## 6. Post-Phase-5 Polish — Frame-Count Preview, Multi-Format Export, Unload Clarity

Three small items shipped on branch `polish/post-phase-5` on 2026-05-28. Planning, execution, and smoke all happened the same day. See `sessions/_archive/2026-05-28_POLISH_PLAN_post_phase5.md` for the original plan and `sessions/2026-05-28.md` for the execution log.

### WebP omitted from SFV's format list — load-bearing
**Date:** 2026-05-28 (planning) — confirmed in execution
**⚠️ SUPERSEDED 2026-05-29 — WebP now ships via SDWebImageWebPCoder. See §7.** The reasoning below is retained because it is still true and load-bearing: ImageIO *still* cannot write WebP on macOS, so the only path is the third-party encoder this entry's "Consequences" anticipated. What changed is the conclusion — the user's paid Apple Developer account made the notarization cost acceptable, so the "documented but not planned" encoder was actually built. Re-run the runtime probe before assuming Apple ever fixed ImageIO itself.
**Decision (original):** SFV ships PNG / JPG / HEIC. No WebP. Not now, possibly never.
**Why:** ImageIO has no WebP write support on macOS through 26.5. Triangulated from four sources during planning:
1. **Apple docs.** The WebP documentation collection (`developer.apple.com/documentation/imageio/webp-data`) exposes only *read* metadata keys (`kCGImagePropertyWebP*`). No write key.
2. **Runtime probe on this Mac.** `swift /tmp/probe.swift` calling `CGImageDestinationCopyTypeIdentifiers()` returned 22 writable types. `org.webmproject.webp` was NOT among them. `public.heic`, `public.jpeg`, `public.png`, `public.tiff` were all present. Definitive for the version actually running here.
3. **Apple Developer Forum #688001** reports `CGImageDestinationCreateWithURL(..., UTType.webP.identifier, …, nil)` returning nil on macOS 11 → 15. Unresolved by Apple. No mention of a WebP encoder in the macOS 14 / 15 / 26 release notes.
4. **CropBatch audit.** When the user fairly pushed back ("how does CropBatch get WebP export?"), I dug: `Package.resolved` lists only Sparkle 2.8.1. No `libwebp` / `SDWebImage` / `WebPKit` / vendored xcframework / bridging header anywhere. Recursive `grep -i webp` finds only ImageIO calls. No pre-export interception, no fallback. The error from `CGImageDestinationCreateWithURL` returning nil is logged at `CropBatchApp.swift:368` and execution silently continues — **no `.webp` file is ever written.** CropBatch's README claim of WebP support is hollow. We are not replicating that bug.
**Consequences:** If WebP becomes non-negotiable later, vendor [SDWebImageWebPCoder](https://github.com/SDWebImage/SDWebImageWebPCoder) (~200 KB libwebp), accept the notarization / hardened-runtime cost, and route only `.webp` through it while keeping ImageIO for the other three. Documented but not planned. Future-me reading this: the runtime-probe finding is the load-bearing evidence — re-run the probe before assuming Apple has fixed this.

### `ExportFormat` enum with `.jpg` extension override
**Date:** 2026-05-28
**Decision:** `ExportFormat.fileExtension` hardcodes `.jpeg → "jpg"`. Other cases use the preferred extension as-is.
**Why:** `UTType.jpeg.preferredFilenameExtension` returns `"jpeg"`, but macOS Finder, web upload forms, and human convention all expect `.jpg`. Confirmed in smoke — exported files are `*.jpg`. The override is cleaner than rewriting elsewhere.

### Single shared quality across JPG and HEIC
**Date:** 2026-05-28
**Decision:** One `exportQuality: Double` value persisted in Preferences, shared between JPG and HEIC. Not per-format.
**Why:** Simpler UI (one slider), simpler Preferences (one key), simpler mental model. Alternative would be `{ jpeg: 0.85, heic: 0.75 }` since HEIC's quality scale produces visibly different file sizes from JPEG's at the same value, but: (a) the typical use case is "pick a format, then tune quality once", not constant switching; (b) HEIC files at 0.85 came out reasonable in smoke. Revisit only if HEIC files come out too big in real use.

### PNG default; quality slider hidden (not disabled) when PNG
**Date:** 2026-05-28
**Decision:** First-run default is PNG. Quality slider row is hidden via `if vm.exportFormat.supportsCompression { ... }`, not just `.disabled(...)`-grey'd.
**Why (PNG default):** Preserves prior behavior on first launch — pre-existing users see no behavior change.
**Why (hidden, not disabled):** A grey'd-out slider invites the question "what value would that be if I could move it?" — but the answer is "nothing, PNG is always lossless." Removing the row entirely is unambiguous. The layout shift is small (one row) and the slider's quality value is preserved in Preferences regardless of visibility, so switching PNG → JPG → PNG → JPG doesn't reset it.

### Format section sits between Output and Options
**Date:** 2026-05-28
**Decision:** `formatSection` is a top-level section in `RightPaneView`'s scroll stack, between `outputSection` and `optionsSection`. NOT nested inside the existing Options DisclosureGroup.
**Why:** Read top-to-bottom as "what / when / where / how": Mode → Params → Output → Format → Options. Format materially changes file size and on-disk extension; it belongs alongside the destination folder, not nested under "Options" (which is about cosmetic post-processing like overlay and numbering).

### "Unload" label, no menu item, no confirmation dialog
**Date:** 2026-05-28
**Decision:** Footer ✕ icon → `Label("Unload", systemImage: "xmark.circle.fill")` with `.labelStyle(.titleAndIcon)`. No `File > Close Video` menu item. No confirmation dialog.
**Why (label):** "Unload" is the standard term in media tools. "Close Video" would conflict with ⌘W (window close). "Remove" sounds destructive to the source file. Tooltip explicitly clarifies "The source file is not deleted."
**Why (no menu item):** ⌘W is already taken. A menu item without a shortcut is pure clutter; the labeled footer button is discoverable enough.
**Why (no confirmation dialog):** The operation is non-destructive by design — `manualTimes` is intentionally transient (output folder, options, overlay, etc. all persist). A dialog would be friction without value.

### Frame-count preview placement and pluralization
**Date:** 2026-05-28
**Decision:** New `Text("\(n) frame\(n == 1 ? "" : "s") will be exported")` row at the *top* of `exportFooter`'s VStack, gated on `vm.metadata != nil && !vm.isRunning`. Native English pluralization via ternary — no `String.localizedStringWithFormat`.
**Why (placement):** First child of the footer, so the magnitude reads immediately before the Export button. During export, the existing progress UI takes that space and the count row hides; on launch, no metadata means no row.
**Why (visible at 0):** The "0 frames will be exported" state is informative (it tells the user *why* the Export button is disabled — empty Manual list, or interval = 0). Hiding it would force the user to guess.
**Why (no localization):** App is English-only.

### Factor mode resolution into a `currentMode` computed
**Date:** 2026-05-28
**Decision:** `ExtractionViewModel.currentMode: ExtractionMode?` is the single resolver for "do the UI fields currently describe a valid mode?". Both `previewFrameCount` and `buildRequest()` read from it.
**Why:** Item 1 added the count preview, which needed the same `tab / intervalUnit / intervalSeconds / intervalFrames / manualTimes` → `ExtractionMode` resolution that `buildRequest()` was already doing inline. Factoring out the resolver collapsed `buildRequest()` from ~20 lines to 9 and made the two paths impossible to drift. Returns `nil` for incomplete selections (zero interval, empty manual list) — both callers handle nil the same way (no count / no request).

---

## 7. WebP Export — Shipped via SDWebImageWebPCoder

WebP support, planned and executed across 2026-05-29 (Waves A–D) on branch `polish/webp-support`, now merged to `main`. This section **supersedes the "WebP omitted" decision in §6** — the omission's evidence (ImageIO can't write WebP) still holds; what changed is that a third-party encoder was adopted to route around it. See `sessions/2026-05-29.md` for the execution log and `sessions/_archive/2026-05-29_POLISH_PLAN_webp_support.md` for the original plan.

### Encoder pick: SDWebImageWebPCoder 0.15.0 via SPM (Option A over Option B)
**Date:** 2026-05-29 (planning)
**Decision:** Vendor [SDWebImageWebPCoder](https://github.com/SDWebImage/SDWebImageWebPCoder) 0.15.0 through SwiftPM, pulling the full SDWebImage core (Option A), rather than writing a bespoke libwebp Xcode wrapper (~50 LOC of owned C-interop, Option B).
**Why:** Option A is upstream-maintained and gives the ICC-embed feature for free. The trade-off is ~2 MB binary growth (SDWebImage core + libwebp 1.5.0) and a heavier dependency graph. All sources build from source — no xcframework, no `dlopen` — so notarization and hardened-runtime stay clean. The paid Apple Developer account (acquired before this work) made the notarization cost a non-issue.
**Resolved versions:** SDWebImageWebPCoder 0.15.0 + SDWebImage 5.21.7 + libwebp 1.5.0.
**Future-shrink path:** if the 2 MB matters, Option B (libwebp-only, bespoke wrapper) is documented in the plan.

### `@preconcurrency import` on both SDWebImage modules
**Date:** 2026-05-29 (Wave A)
**Decision:** Both `import SDWebImage` and `import SDWebImageWebPCoder` in `Services/WebPEncoder.swift` carry `@preconcurrency`.
**Why:** Neither module's headers are Sendable-audited. Under this project's `SWIFT_STRICT_CONCURRENCY=complete`, the un-audited types light up as concurrency warnings without `@preconcurrency`. The pair suppresses the noise; verified warning-free on SFV's own code at every wave. (SourceKit will still show a transient "No such module 'SDWebImage'" until `xcodegen generate` regenerates the pbxproj — expected, SPM products aren't visible to SourceKit before regen.)

### Hardcode `SDImageCoderOption.encodeWebPMethod = 6` on every encode
**Date:** 2026-05-29 (planning, landed Wave B)
**Decision:** Every WebP encode passes `method=6` in the options dict.
**Why:** SDWebImageWebPCoder issue #116 — the default `method=4` produces visibly lower output than the `cwebp` CLI at the same quality. `method=6` closes the gap. CPU cost is 2–3× per encode, acceptable for batch export.
**⚠️ Constant-rename gotcha (execution finding):** SDWebImageWebPCoder 0.15.0 **renamed** the option constants the plan was written against. Use member-shorthand `SDImageCoderOption.encodeWebPMethod` / `.encodeWebPLossless` — NOT the old top-level `SDImageCoderEncodeWebPMethod` / `SDImageCoderEncodeWebPLossless`. The dict is `[SDImageCoderOption: Any]`, so shorthand resolves cleanly. The old names fail to compile.

### Convert CGImage to sRGB via transient `CGContext` before the encoder handoff
**Date:** 2026-05-29 (planning, landed Wave B)
**Decision:** `WebPEncoder.encode` draws the incoming CGImage into a transient sRGB `CGContext` (`premultipliedLast | order32Big`) → `makeImage()` → `NSImage(cgImage:size:.zero)` before handing to `SDImageWebPCoder.shared.encodedData`.
**Why:** `AVAssetImageGenerator` returns CGImages tagged with the *video* color space — Rec.709 for SDR, BT.2020 for HDR. libwebp writes pixels as-is; a color-unmanaged viewer would see a shift. Converting to sRGB first means SDWebImageWebPCoder 0.15.0 embeds the correct sRGB ICC profile.

### One quality slider, two backing values: `exportQuality` (lossy) and `exportEffort` (lossless)
**Date:** 2026-05-29 (Wave C + effort-split fix `207b2a6`)
**Decision:** The single Quality slider in `RightPaneView.formatSection` binds — via ternary on `(format == .webp && lossless)` — to one of two persisted values: `exportQuality` (shared by JPG / HEIC / WebP-lossy, default per §6) or `exportEffort` (WebP-lossless only, default 0.75). The label flips "Quality" → "Effort" when WebP + Lossless is active. `buildRequest` feeds effort only in WebP-lossless mode. The Lossless toggle appears only when `format.hasLosslessOption`.
**Why:** libwebp reuses its `quality` parameter as an *encode-effort* knob in lossless mode (higher = smaller/slower, same pixels), so one control can serve both roles. But the two axes must not share a backing value — a Wave C smoke caught JPG's 33% quality leaking into WebP-lossless "effort" when they shared `exportQuality`. Splitting the storage keeps them independent; the slider being one widget with two semantic roles is fine because they're never both active. Label flip (chosen over always-"Quality"-plus-tooltip via AskUserQuestion) is the more honest signal of what the slider does.

### Our WebP "lossless" is near-lossless (≤5/255), not bit-exact
**Date:** 2026-05-29 (Wave D smoke; tooltip fixed `cf7a98b`)
**Decision:** Accept the encoder as-is and label WebP-lossless output "visually identical (within ~2%), ~55% smaller" — NOT "bit-exact pixels". A true-bit-exact path was offered and declined.
**Why:** Wave D smoke on a 4K HEVC Rec.709 clip showed WebP-lossless differs from the source PNG by maxAbs **5/255** (mean 0.34) — confirmed via libwebp's reference `dwebp` decoder, so it is NOT a decode artifact. The two effort levels are bit-exact to *each other* (dwebp e50 vs e100 maxAbs=0), which localizes the ≤5 shift to the `CGImage → NSImage → SDWebImage` encode hand-off, before libwebp ever runs. The shift is sub-perceptual (~2%) and the file is still ~57% smaller than PNG. True bit-exact would require feeding sRGB RGBA straight to libwebp, bypassing NSImage — not worth the bespoke path for an imperceptible gain. Plan criterion #4 ("bit-exact lossless-vs-PNG byte compare") therefore does NOT hold; this is the honest correction of record.
**Lossy results (same smoke):** q0.5 → 96 KB (mean err 0.99), q1.0 → 663 KB (err 0.47, better as expected); all outputs valid `RIFF … WebP`; no color cast in side-by-side.

### Shipped on a fresh `polish/webp-support` branch
**Date:** 2026-05-29
**Decision:** WebP shipped on a branch cut fresh from `main`, NOT stacked on `polish/post-phase-5`.
**Why:** Cleanly separable for review/revert — the two polish efforts are independent. (Both have since fast-forwarded to `main`.)

### Bonus fix carried in Wave B: format-correct export-complete message
**Date:** 2026-05-29 (Wave B)
**Decision:** `ExtractionViewModel.startExtraction` line 239: `"wrote N PNG"` → uses `request.format.rawValue`.
**Why:** Pre-existing bug surfaced during recon — the message hardcoded "PNG" regardless of format, silently wrong for JPG/HEIC since the multi-format ship (2026-05-28, §6). Fixed opportunistically since the request shape was already being touched.

---

## 8. Strip Performance Pass (2026-07-19, Wave 1)

### One `AVAssetImageGenerator` per render batch — reuse is unsafe
**Date:** 2026-07-19 (Wave 1, task 1.4 — attempted `c0c8609`, reverted `79a4d5a`)
**Decision:** `ThumbnailRenderer` creates a **fresh** `AVAssetImageGenerator` for every `render(...)` call. Do not cache or share one across batches, with or without a batch-ID guard.
**Context:** A new generator per batch tears down and renegotiates the decoder session on every scroll- and zoom-settle. The performance plan (finding F4, MED severity) proposed reusing one, guarded by a monotonically increasing batch ID so a stale batch's cancellation handler would only fire if it was still the current batch.
**Why it fails:** `cancelAllCGImageGeneration()` is **all-or-nothing per generator** — AVFoundation offers no per-request cancel. Combined with §3's rule that every `images(for:)` consumer *must* call it on cancellation, a stale batch's teardown necessarily poisons a newer batch's requests on a shared instance. The batch-ID guard cannot help: `scheduleRender()` cancels the prior task **synchronously**, and the successor has not yet called `render()` at that moment, so the stale token is still current and the cancel proceeds — straight into the generator the new batch is about to use.
**Measured:** 191 of 204 batches requested images and received **zero**, with zero decode failures; the stream simply finished empty.
**Why it survived review:** `scheduleRender()` only sleeps 80 ms when `isScrolling || isMagnifying`. Scroll- and pinch-driven renders are debounced and appeared to work. The zoom **slider** and keyboard zoom are not debounced, call `render()` immediately, and broke. A clean build, `SWIFT_STRICT_CONCURRENCY=complete`, and a scroll-based smoke test all passed it; only a live slider drag exposed it.
**Consequences:** Per-batch generators also restore the *accidental* isolation the 2026-05-28 decoder-saturation fix depends on — a stale batch can only ever cancel its own decodes. If reuse is revisited, it requires true serialisation (a new batch must not touch the shared generator until the previous stream has fully terminated) and **must be tested on the non-debounced zoom path specifically**. Wave 4.2's re-measurement should establish whether generator churn costs anything measurable before that complexity is taken on.

### `cacheVersion` is throttled, and its completion bump is conditional
**Date:** 2026-07-19 (Wave 1, task 1.2 — `af453c4`)
**Decision:** Bump `cacheVersion` at most every 100 ms (leading-edge) while streaming decoded images, plus one completion bump **gated on a `pendingSinceBump` flag**.
**Why time-based, not count-based:** A slow fill whose images arrive further apart than the interval still bumps on every image — correct, since few images should each appear promptly. A count-based throttle ("every 16th image") makes exactly that case feel stalled, because it couples to batch size rather than to human perception.
**Why the completion bump must be conditional:** Cancelling a batch terminates the `AsyncStream`, so `for await` exits with **zero iterations** — and the in-loop `if Task.isCancelled { return }` guard never runs, because it lives inside the loop body. An unconditional post-loop bump therefore fires a whole-grid invalidation for every cancelled batch. Dragging the zoom slider cancels constantly: instrumentation counted 94 such no-op invalidations in a single session.
**Measured:** 256-image batch → 17–18 bumps (was 256). Cancelled batches → 0 (was 1 each).
**Consequences:** `cacheVersion` must stay in `ThumbnailCellView`'s `==` when Wave 2.4 adds `Equatable` — if equality skips the body, `.onChange(of: cacheVersion)` never sees the new value and images stop refreshing.

### Thumbnail seek tolerance is half the inter-thumbnail gap
**Date:** 2026-07-19 (Wave 1, task 1.3 — `53b0ead`)
**Decision:** Strip thumbnail tolerance is `0.5 / density` at every density, replacing the old `density < 5 ? 0.5s : .zero`.
**Why:** `.zero` is the most expensive decode mode and it was engaging precisely when request volume peaks. Half the gap means adjacent targets' tolerance windows touch but never overlap, so neighbouring cells still resolve to distinct frames while the decoder gets latitude to snap to a nearby keyframe.
**Consequences:** Strip thumbnails only. Export/extraction tolerance stays `.zero` (§3) — that path needs frame-exact output.

---

## Condensed Log (migrated from PROJECT_STATE.md, 2026-07-18)

These three entries lived only in PROJECT_STATE.md's "Key Decisions" list and were never promoted into the sections above. Preserved verbatim during the lean-digest migration so no rationale is lost. They keep their original one-line summary form (no fabricated Context/Options/Rationale fields).

### Extraction mode: segmented picker
**Origin:** Phase 2 (Wave 2)
**Decision:** Extraction mode is a segmented picker — Interval (seconds / frames) OR Manual timestamps. (Relates to §4 "Discrete UI fields are the source of truth", which describes the backing fields the picker drives.)

### Icon strategy: placeholder generator + Claude Design prompt
**Origin:** Phase 4.5
**Decision:** Icon strategy lives in `02_Design/`: a reproducible placeholder (`swift 02_Design/generate_app_icon.swift`) with the polished version one prompt away. Placeholder visual: dark navy gradient + filmstrip (sprocket holes punched via even-odd fill) + a detached warm-amber frame above-right (the extraction gesture).

### Manual-pin half-interval window in seconds, not CMTime
**Origin:** Phase 5 Wave 4.2
**Decision:** Cell pin renders when `abs(CMTimeGetSeconds($0) - cellTimeSec) < 0.5 / model.density`. CMTime arithmetic via `CMTimeSubtract` + `CMTimeAbsoluteValue` would work, but Double seconds is cleaner since we already work in seconds in `activeIndex`, `thumbnailTimes`, etc. Resolved at the strip level — the cell stays vm-unaware (takes a `manualPinned: Bool`, not the model).

## 9. Resolve the active thumbnail border from actual layout
**Date:** 2026-10-28

Wave 2 replaces per-cell strokes with one non-interactive overlay. The original plan proposed duplicating adaptive-grid offset arithmetic, which could disagree with SwiftUI’s packing at fractional widths. Keep the existing adaptive layout and publish the selected cell’s bounds through an anchor preference instead. The overlay resolves those bounds inside the scrolling content, preserving alignment without changing cell placement. Navigation still calculates column count, including the final-spacing boundary correction. Visual acceptance at zoom 1/6/12 and two widths remains open; this is an implementation decision, not evidence that the visual gate passed.

### Indexed cell anchors for playback highlight
**Date:** 2026-10-28

Live testing showed an earlier-cell border while the readout reached the clip end. Index arithmetic was correct; conditional selected-anchor publication from lazy cells was suspected of retaining stale selection. Cells now publish bounds keyed by index independently of playback. The outer overlay selects the current active index, preserving one border and actual layout geometry without making image content depend on playback time. This avoids relying on lazy-cell preference reevaluation for selection. User passed every-frame highlight testing after the change; the exact runtime cause was not instrumented. Remaining multi-width/zoom-layout acceptance stays open.

## 10. One grid-column count inside a parent-constrained viewport
**Date:** 2026-10-28

**Context:** manual acceptance exposed four rendered columns but five-index vertical navigation at high zoom. The viewport projection also used the estimated count, leaving visible thumbnails outside requested decode ranges. Actual-cell border anchors alone cannot correct navigation/demand disagreement.

**Decision:** render explicit fixed GridItems using the same cellsPerRow as navigation and viewport demand. Retain indexed anchor bounds for the border. Wrap the grid in a GeometryReader and frame its ScrollView to the parent-proposed viewport dimensions.

**Alternatives:** retaining separate adaptive packing preserves the mismatch; inferring columns from lazy visible anchors adds another asynchronous geometry feedback path. A first explicit-column implementation without a viewport boundary caused the old column count times the new cell width to enlarge the pane during zoom. That version was corrected before acceptance.

**Consequences:** layout, vertical navigation and thumbnail demand share one count, while content cannot enlarge its own viewport and displace the sidebar/transport. This supersedes section9's instruction to retain adaptive packing, but preserves its actual-anchor border decision. User reports navigation/rendering working and subsequent screenshots show a contained interface. Full prescribed zoom/width matrix and performance remain open. See grid validation evidence and current session handoff.


## 11. Isolate playback state and preserve thumbnail refresh identity
**Date:** 2026-10-29 (Waves 2–4)

**Context:** storing the 30 Hz playhead time in the outer strip invalidated its grid on every tick. Merely reading that state in fewer places would still invalidate the owning view. Closure properties also defeated automatic cell comparison.

**Decision:** keep raw transport time and playback observation in the leaf transport view; the outer strip observes derived selection/follow targets only. Compare thumbnail cells explicitly using time, width, display size, cache identity/version, pin state and player/capture-owner identity, excluding closures. Keep cacheVersion in equality so a skipped body cannot strand a newly cached image; include owner identities so retained handlers cannot target an obsolete player or capture owner.

**Alternatives and rationale:** reducing reads of outer @State does not change its invalidation scope. Comparing closures prevents useful skipping; ignoring refresh/owner identities risks stale images/actions. The leaf split and explicit identities preserve behavior while limiting hot updates.

**Evidence and consequences:** retained Wave 2 SwiftUI traces show 30/s transport body-accessor events and zero named outer strip/cell events in the stable playback window; paused trace has zero named custom-view updates. Late-attach and framework-view limitations remain in the evidence README. Final manual/CPU verification is tracked separately; profiling is not a substitute for it. Section 8's fresh-per-batch generator decision remains in force: its batch-ID reuse guard was disproven, not implemented successfully. The throttle limits streaming refresh rate to about ten per second, not a fixed ten per batch (historical measured fill: 17–18).

## 12. Chase the latest exact seek and reuse measured scroll debounce
**Date:** 2026-10-29 (Wave 3)

**Context:** repeated navigation could stack expensive frame-exact seeks. Loosening navigation tolerance could make the selected cell disagree with the landed frame. A suspected animated-scroll debounce bypass had not been measured.

**Decision:** keep zero-tolerance navigation seeks and route click, relative navigation and jumps through a MainActor coalescer. Permit one outstanding seek per player, retain only latest intent, and use pending intent for repeated relative input. Reset intent on lifecycle changes while preserving flight barriers until callbacks finish; reject stale item/lifetime callbacks. Do not add another scroll debounce.

**Alternatives and rationale:** fire-and-forget retains the queueing problem; loose tolerance weakens frame selection; clearing barriers during reset permits overlapping flights. Additional debounce would duplicate existing behavior: all 31 measured animating phases reported scrolling=true and all 293 scrolling schedules were debounced.

**Evidence and consequences:** deterministic strict-concurrency tests, independent fresh-context review, user-passed held-arrow/click/jump/capture/reload checks and saved runtime scroll trace support Wave 3 acceptance. Temporary instrumentation was removed; final strict build and exact-path launch were verified. The scroll trace establishes phase/gating, not actual AVPlayer seek flight counts or CPU. Broader final-artifact checks remain Wave 4 work.

## 13. Derive thumbnail demand from measured visible cells
**Date:** 2026-11-01 (Wave 4 fix; runtime accepted November 1)

**Context:** the focused paused-zoom trace showed final decode demand about ten seconds before the selected/rendered cells. Earlier frames decoded and refreshed correctly, but the selected key was never stored. Dividing a deep lazy-grid offset by nominal row height did not reliably describe the displayed indices; the exact framework cause remains unproven.

**Decision:** resolve existing indexed cell bounds at the scroll viewport, include all positive-area intersections in demand, and derive playback-follow rows from the same measurements. Keep analytical projection only for column packing. Carry layout/model identity with measurements and avoid rescheduling unchanged demand.

**Alternatives and rationale:** more cache invalidations cannot supply unrequested images. Always requesting the selected key would conceal its symptom while leaving visible neighbors starved. Correcting offset arithmetic alone assumes a uniform layout origin that the captured trace does not establish.

**Consequences:** preserves rendering/debounce/cache/seek policies and reuses existing anchors. Headless regression checks and strict build pass; independent review found no concrete issues. The finite paused-fill, scroll/zoom/resize and maximum-zoom follow retests were user-passed November 1; see `validation/viewport-demand-2026-11-01/README.md`. No performance improvement is inferred.


## 14. Retry missing thumbnail decodes once with a fresh generator
**Date:** 2026-11-01 (runtime accepted November 1)

**Context:** after the measured-demand fix, a neighboring cell was still black. The production renderer independently failed exactly that frame in a 12-frame local-clip fixture (AVFoundation -11821 / OSStatus -12911). A fresh-generator request recovered the missing frame. Previously a failed request was left missing until another viewport event scheduled work.

**Decision:** allow two sequential passes maximum; each owns a fresh generator and its cancellation handler. Retry only failed/unreturned requested times, preserving size and tolerances. Stop on cancellation. Keep successful outputs keyed to requested time.

**Alternatives:** repeated viewport-driven retries require user interaction; unlimited retries risk continuous work for genuinely undecodable media. Generator reuse retains the disproven cancellation hazard. Changing tolerances risks frame identity and is unnecessary for the reproduced failure.

**Consequences:** at most one extra attempt per requested frame; genuine failures may remain after both attempts. Policy/cancellation tests, independent review, real fixture12/12 and strict build pass. Runtime paused-fill/follow and the remaining manual matrix were user-passed November 1. No broad claim that decoder failures explain every observed placeholder.


## 15. Preserve progressive thumbnail publication instead of a total batch cap
**Date:** 2026-11-02 (explicit user decision)

**Context:** the acceptance text required roughly ten grid refreshes per 256-image batch, while task 1.2/design decision 4 described a 100 ms streaming throttle. Historical measurement recorded 17–18 cache-version increments. These statements are not equivalent.

**Decision:** the user chose “Keep progressive fill; explicitly revise the criterion.” Keep production code unchanged. Within each batch, publish its first stored image immediately, subsequent streaming increments at least 100 ms apart, and one final increment on completion or cancellation only when stored images remain unpublished. Batches storing no images publish nothing.

**Alternatives and consequences:** a ten-total budget can delay visibility during slow fills; changing it would require new source and runtime acceptance. The chosen policy preserves accepted progressive behavior. Each replacement batch starts its own clock; final flushes bypass the streaming interval. Therefore this is neither a global ten-per-second ceiling nor a ten-total limit. Cache-version increments are publication signals, not measured SwiftUI body counts. Original historical evidence remains unchanged; independent source review supports the revised contract, with no fresh runtime count claimed. See [closeout evidence](validation/performance-closeout-2026-11-02/README.md).


## 16. Sign updates with the `eH6j…` Sparkle key instead of `o388…`
**Date:** 2026-11-13 (user-approved)

**Context:** the app embedded the shared `o388…` public key, but the release Mac (M1 Max) holds only `eH6j…` (also used by DiskVerdict). `release.sh` refused to run here, blocking 1.0.

**Decision:** switch `SUPublicEDKey`, `release.sh`, `sign-for-sparkle.sh` and docs to `eH6j…` before 1.0 shipped. Notarize with the existing `DiskVerdict` notarytool profile.

**Alternatives:** release from the Mac holding `o388…` (inactive for about a month); import `o388…` here (backup not at hand); ship 1.0 without an appcast item.

**Consequences:** safe because no installed copy carried `o388…`. Every future release must be signed with `eH6j…`; losing that key means users must update manually once. `docs/sparkle-signing.md` records the switch.


### Performance pass closeout — November 6, 2026

Decisions 11–15 are the retained implementation contract: leaf-owned raw player time, cache-version-aware cell equality, latest-intent single-flight seeking, measured visible demand, bounded fresh-generator retry and the explicitly revised progressive-refresh policy. Decision 8 continues to reject shared-generator reuse; a batch-ID guard was tried and reverted, not a successful optimization.

The [archived plan](sessions/_archive/2026-11-06_STRIP_PLAYER_PERFORMANCE_PLAN.md) closes 14 tasks with one reverted experiment. Independent read-only closeout review found no concrete source defect. Default playback isolation is supported by retained named-body trace evidence; shuttle uses the same source-reviewed observation path but was not directly profiled. Current-source strict build and prior manual acceptance are retained. CPU results are historical/unpaired comparisons, and zoom cue timing/cache state do not establish a cold-decode performance win. See the [evidence archive](sessions/_archive/2026-11-06_STRIP_PLAYER_PERFORMANCE_EVIDENCE.md).

## 17. Sample and count each selected range independently

**December 2, 2026 · Approved export behavior.** The existing Interval mode samples a whole clip and Manual collects individual timestamps. A flat list of unique source times loses which scene requested a frame when ranges overlap.

For scene and range export, count displayed frames from each range’s first frame through its inclusive end. Each selection owns an output folder. A frame shared by two sampling schedules produces a file in each folder, and both files contribute to the preview count. Original video timestamps identify the source moment across folders. This gives each folder a complete, independently usable sequence. The choice of scene detector is pending feasibility work. [Approved spec](../specs/scene-and-range-export.md) · [Implementation plan](sessions/_archive/2026-12-02_SCENE_AND_RANGE_EXPORT_PLAN.md)

## 18. Detect cuts in the app; do not adopt the shared detector package

**December 2, 2026 · User-approved after plan review.** The sibling `MediaKitSceneDetect` detector compares 100 sparse samples, reports the requested sample time and returns an empty array on timeout. It cannot place a cut on an exact frame or tell a timeout from a clip with no cuts. Its package also brings a second dependency and a local path the public repository cannot reproduce.

Implement detection in the app as one dense pass at reduced size: a small brightness grid per frame, compared with the previous frame, with a changed-cell share to ignore cursor motion and a short look-ahead to reject flashes. A global histogram was rejected because it cannot separate two screens with the same colours. The approach still has to qualify on fixtures in task 2.2 before it ships; thresholds are tuned there. [Implementation plan](sessions/_archive/2026-12-02_SCENE_AND_RANGE_EXPORT_PLAN.md)

**December 2, 2026 · Task 2.2 qualification passed.** The headless probe placed seven cuts on the correct source frames across 13 numbered movies (332/332 decoded and indexed). It retained a three-frame shot and suppressed the scroll, cursor and five white-flash controls, including three-frame flashes at 24 and 29.97 fps. Interrupted and damaged reads returned distinct cancellation or failure outcomes. On the recorded window it found precisely the two inspected appearance changes, at frames 45 and 102. All 117 indexed times matched the image generator’s returned times. Use the measured 24 × 16 grid, mean difference of 40, 22% changed cells and cadence-aware 100 ms flash check for task 3.2. A brief cutaway returning to identical content can be suppressed along with flashes. [Measurements, source movie and boundary images](validation/scene-detection/README.md)

## 19. Mark ranges at the playhead, with the inspector preview as authority

**December 2, 2026 · User-approved after plan review.** Thumbnail cells sit at evenly spaced times and decode loosely, so a cell cannot identify an exact source frame.

Ranges is a third tab beside Interval and Manual. Mark First and Mark Last buttons in the Range inspector, and the I and O keys on the strip, mark the frame under the playhead. Each endpoint has single-frame step buttons and an exact-frame preview, which is the authority for what will be exported. The strip shows the marked span as a highlight. Click-to-seek, Command-click capture and the existing strip keys are unchanged. [Implementation plan](sessions/_archive/2026-12-02_SCENE_AND_RANGE_EXPORT_PLAN.md)

## 20. Keep main's generation-based job isolation when merging the 1.0.1 fixes

**December 6, 2026 · Merge resolution.** The unpushed 1.0.1 branch guarded exports and clip loads with per-job and per-load UUIDs (`jobID`, `loadID`) and an `invalidateJob()` helper. Meanwhile `main` had independently guarded the same races with a clip-wide `clipGeneration` token, a load task that `clear()` cancels, and export jobs that queue behind their predecessor so a synchronous final write drains before a replacement starts.

Main's design was kept because it also covers scene scans, range indexing, clipboard copies and grouped range exports, which the branch never saw. Combining both would have produced two competing ownership schemes. The branch's other fixes were kept: overflow-safe and sub-1-FPS timecodes, filename containment, clip-endpoint exclusion, ordered decode with one retry, and the end-of-clip Manual capture guard. The branch's job-state suite was retired; main's range view-model suite covers queued cancellation across reloads. [Session](sessions/2026-12-06.md) · [Archived 1.0.1 plan](sessions/_archive/2026-11-14_1.0.1_FIXES_PLAN.md)

## 21. Patch libmpv to report the drawn frame (MKV experiment route a)

**December 7, 2026 · User choice after task 2.1.** Unpatched libmpv 0.42 chooses the frame to draw under its own lock and never tells the host which one it drew. Its exposed clocks lead or lag the surface: the core reported 13 while the screen showed 12, and the audio clock was reported at end of file. So the experiment could not prove which picture is on screen.

Add a small patch so `mpv_render_context_render()` returns the drawn frame's PTS and frame id through a new render parameter, then rerun 2.1. This keeps mpv's playback timing and audio sync. The cost is a maintained patch on the pinned set, and the distributed libmpv becomes modified LGPL code, which the open licence review must cover. Rejected: presenting FFmpeg-decoded pictures (changes playback timing and audio sync, needs its own design), and stopping with the current evidence. [Plan tasks 2.3 and 2.4](sessions/_archive/2026-12-07_DIRECT_MKV_EXPERIMENT_PLAN.md) · [2.1 verdict](../scripts/tests/mkv-spike/player/README.md)

**December 7, 2026 · Outcome.** The patch (about 25 code lines) worked. The player's key now comes from the frame each render call draws: 0 wrong keys over 504 audited presentations, including 265 during playback, and 16/16 Atlas screenshots. In task 3.1, screen, pasteboard and saved PNG agreed on every Copy and Save, including while a seek was pending. Whether to start production planning is still the user's decision. [Archived plan](sessions/_archive/2026-12-07_DIRECT_MKV_EXPERIMENT_PLAN.md)

## 22. First MKV release: H.264 only, and the app becomes arm64 only

**December 7, 2026 · User choice when starting production planning.** The direct MKV experiment passed, so the user asked for a production plan with two scope limits.

- **Codecs:** the first release supports H.264 8-bit video, with AAC audio or silent. H.264 is the usual codec for screen recordings. HEVC SDR (the spec's proposed baseline) is deferred: its decoder is already bundled, but 10-bit Main 10 needs conversion to 8-bit, its own colour checks and its own fixtures. Other codecs show a clear "not supported yet" message.
- **Architecture:** the whole app ships arm64 only from the next release, with no Intel testing. The bundled media libraries shrink from about 24.5 MB to 11.6 MB compressed, and the x86_64 runtime gate disappears. Intel Macs stay on 1.1; the appcast must stop offering them the update. Rejected: a universal app with MKV hidden on Intel, which would need run-time library loading and a second set of test paths.

[Production plan](../IMPLEMENTATION_PLAN.md) · [Spec](../specs/direct-mkv-support.md)

## 23. Debug builds load the media stack through a Debug-only entitlement

**December 7, 2026 · Task 1.1.** This Mac has no Apple Development certificate, so local Debug builds are signed ad hoc, and neither the app nor the embedded media libraries carries a Team ID. With hardened runtime on, library validation would refuse the libraries. Debug alone gets `01_Project/MediaStack/Debug.entitlements` (`com.apple.security.cs.disable-library-validation`). Release has no entitlements file and sets `CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO`, so hardened runtime and library validation stay on. `MediaStack/check.sh --release` enforces this and proves the refusal with a library re-signed ad hoc.

Xcode currently signs ad-hoc builds without hardened runtime, so today the entitlement has no effect; it matters as soon as a Debug build carries hardened runtime. On a Mac with Apple Development signing, the app and libraries share a team and load either way. Rejected: Developer ID signing for Debug. It needs the Developer ID key on every development Mac, makes Developer-ID-signed debug builds, and differs from how `release.sh` signs. [MediaStack README](../01_Project/MediaStack/README.md)

## 24. A cut-short MKV opens with its readable pictures

**December 7, 2026 · Task 2.1.** A recording that ends part-way through, such as one from a crashed OBS session, opens with the pictures that can actually be read. Its index is marked as truncated and gives a reason, for example "the file's data ends at 0.840 s, before its declared end at 2.000 s". The Matroska demuxer reports such a cut as a clean end of file, so the reader compares the declared duration with where packet data really ends on every track. A read error or a damaged packet also marks the index truncated. A damaged header still fails as `unreadable`. In the CORRUPT_MID fixture, 21 of 50 pictures open, and each matches the corresponding picture of the intact SILENT clip. Rejected: refusing the whole file, which would throw away exactly the recordings someone most wants to rescue. Task 3.1 decides how the truncation is shown in the UI. [Plan task 2.1](../IMPLEMENTATION_PLAN.md)

## 25. How the media stack meets its licences

**December 7, 2026 · User choice after the E1 review.** The review found libmpv free of GPL-only code (385 compiled files, 0 GPL), FFmpeg built LGPL, and the dated change notice in place ([E1 review](validation/direct-mkv-prod/E1/README.md)). The user chose:

- **Source:** each GitHub Release carries `StillsFromVideo-<version>-media-source.tar` (the pinned archives from `sources.lock`, the mpv patch and `build.sh`, about 48 MB) next to the DMG. Offering it from the same place as the download meets LGPL §6 without a three-year written offer.
- **Notices:** shown from the About window, with the full licence texts bundled in the app. They cover the media stack and the Swift packages that shipped without notices since 1.0. The exact UI placement follows the UI changes protocol.
- **Relinking:** a user swaps in their own library and re-signs the app with `codesign --force --deep -s -`. This was tested on a copy of the release candidate, and the notice states the command. Rejected: a build without library validation.
- **Security updates:** the user owns them. FFmpeg and mpv security releases are checked at each app release, and a fix is a new pin in `sources.lock` plus `build.sh`.
