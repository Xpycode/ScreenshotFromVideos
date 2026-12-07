# Implementation Plan — Direct MKV support (production)

> **Persists across sessions.** Execute using the shared `commands/execute.md` procedure.
> Repair scheduling errors while preserving task IDs, completed evidence and approved scope.
> Task state/evidence is authoritative here; TASKS links here and holds backlog/inbox.
> Follow the master's `reference/task-state.md` for legacy reconciliation and archival.

**Progress:** 12/14 tasks (Waves 1–4 and 5.2 complete; 5.1 awaits U2); external acceptance: U1 done (transport bar), U2 (three by-hand checks), E1 done (licence review), E2 (signed arm64 release), E3 (real recording).
**Task states:** unchecked = pending / implemented-unverified / blocked (name gate);
checked = complete with required evidence. Task identity includes this plan path plus ID.

## Goal

Open an original H.264 MKV in Stills From Video on Apple silicon, then play, browse, copy and export exactly the pictures the user sees. MOV and MP4 keep their current AVFoundation behavior.

**Journey.** Drop or pick `recording.mkv` → it plays with sound in the player area, and the strip fills with its thumbnails → pause, step, press Q or Command-click a thumbnail, or Copy → export Manual, Interval or Scenes & Ranges to a folder → the predicted count, the filenames and the pixels on disk match the chosen source frames.

**Scope decided December 7, 2026 ([decision §22](docs/decisions.md)).**
- First release: H.264 8-bit video only, with AAC audio or silent. HEVC and other codecs get a clear "not supported yet" message and a later follow-up.
- From the next release the whole app is arm64 only. Sparkle must stop offering it to Intel Macs, which stay on 1.1. There is no x86_64 build, test or gate.
- Route (a) is kept: patched libmpv 0.42.0 for playback, keyed by the drawn-frame tag ([decision §21](docs/decisions.md)), plus pinned FFmpeg 9.1 for indexing and exact reads.

**Evidence this builds on.** The [archived experiment](docs/sessions/_archive/2026-12-07_DIRECT_MKV_EXPERIMENT_PLAN.md) passed 7/7. Reuse its recipe (`scripts/tests/mkv-spike/dependencies/`), its reader (`reader/reader.c`), its player adapter (`player/mkv_player.c`), its harness and its fixture tools rather than starting again.

## Acceptance Criteria

Taken from the [spec](specs/direct-mkv-support.md#acceptance-criteria), minus HEVC and Intel:
- [ ] Picker, Open Video and Finder drop open an original MKV, including from a path with spaces and non-ASCII characters, offline. It plays and seeks before the full index finishes. The source checksum is unchanged, there is no movie-sized staging copy, and only the selected file and its embedded tracks are read.
- [x] 28-frame 1 fps MKV: Interval every 10 s writes 0, 10, 20. Manual with the first and last frames writes 0 and 27. Frame 28 is never produced.
- [x] VFR clip with a long hold and B-frames: after rapid seeks both ways, pause, step, Command-click, capture during a pending seek and Copy while paused, the visible frame, outline, frame counter, clipboard pixels and queued export all agree.
- [x] Offset clip (pictures at 0.5, 1 and 3 s, ending at 4 s): every second gives ordinals 1, 1, 2 with distinct names, and every second frame gives 0, 2. Nothing is written for the gap or the endpoint, and predictions match disk counts.
- [ ] Cover art, two video tracks and audio: the same moving-picture track is used everywhere. Audio stays aligned after seeking, and a silent MKV works.

*Wave 5 ([5.1 evidence](docs/validation/direct-mkv-prod/5.1/README.md)): checked items passed. The first and the cover-art/audio items pass except for the parts in U2 (a real Finder drag, sound by ear, offline with the network off), which Atlas cannot do.*
- [x] Oriented H.264 sample with known display size and colour patches: thumbnail, Copy and all four export formats have the expected dimensions, orientation and aspect, with colours inside the fixture manifest's declared tolerance.
- [x] 20-frame MKV cut at 10: scenes export 0, 4, 8 and 10, 14, 18. A marked range of 12–18 with step 3 gives 12, 15, 18. PNG, JPG, HEIC and WebP keep naming, overlay and output options.
- [x] Corrupt, audio-only, HEVC, or an active seek, scan or export: the failure names the input or operation, the next clip opens, and a stale callback can't touch the new clip, clipboard or export. Completed files survive cancellation, and partial failures report actual counts.
- [x] Native MOV/MP4 regression: every existing `scripts/tests/run-*.sh` passes, and the release fixtures export the same counts as 1.1.

## Specs
- [`specs/direct-mkv-support.md`](specs/direct-mkv-support.md): product requirements and release criteria (HEVC and Intel deferred by §22).

---

## Execution schedule and ownership

- **Execution scope/limits:** on December 7, 2026 the user asked for Wave 1, then Wave 2, then Wave 3, then Wave 4 (with the 3.2 fixes as 4.2); all four are complete. Wave 5 was requested and run the same day. Desktop/app control follows the user's standing limits; visual checks run in the Atlas helper.
- **Coordinator-owned files/resources:** `01_Project/project.yml` (after 1.1), regenerating the `.xcodeproj`, `build/`, `docs/validation/direct-mkv-prod/`, this plan, `TASKS.md`, `docs/PROJECT_STATE.md`, session logs and Git. Two agents never build the app into the same DerivedData folder at once, so each task uses its own `-derivedDataPath`.
- **Interfaces to establish before dispatch (task 1.2 writes them, and Waves 2–4 consume them):**
  - `MediaFrame`: generation, stream index, presentation ordinal (optional while the index builds), integer PTS and rational time base, plus an exact `CMTime` bridge (`value = pts·num`, `timescale = den`). CMTime is used here only as a rational number. MKV keys never pass through the 600-tick clock, nominal FPS or millisecond dedupe.
  - `PlaybackController` (`@MainActor`): NSView surface, play/pause/rate, exact seek with coalescing, step ±1, current presented `MediaFrame` (MKV: from the drawn-frame tag; native: from the player clock as today), time/status observation and close.
  - `FrameSource` (Sendable, one instance per consumer, so each has its own read position): `metadata`, a cancellable `index(progress:)` giving `[SourceFrameIndex.Frame]`-compatible frames, `image(for:maxSize:)` with an exact key, an in-order sequence for export and scene scan, and `close()`.
  - `MediaBackend`: `canOpen(url)` plus `open(url, generation)`, which throws typed errors (unsupported codec, no video track, unreadable or corrupt, audio-only).
- **Native behavior is preserved by keeping the existing AVFoundation code paths.** The Wave 2 seam tasks (2.3, 2.4) wrap them behind the protocols without changing their outputs.

## Tasks

### Wave 1 (parallel — no mutual dependencies)

- [x] **1.1**: Production arm64 media stack, linked into the app → `01_Project/MediaStack/`, `project.yml`
  - Depends on / external gates: none
  - Owns: `01_Project/MediaStack/` (recipe, lock, patch, notices draft, module map, check script), `01_Project/project.yml`, entitlements files and the app target's build settings.
  - Interface: an importable C module (`MediaStackC`, with libmpv client/render headers including `MPV_RENDER_PARAM_DRAWN_FRAME_INFO` and libavformat/libavcodec/libavutil/libswscale) and `@rpath` dylibs embedded in `Contents/Frameworks`, for 2.1 and 2.2.
  - Work: port the spike's `build.sh`/`check.sh`/`sources.lock`/patch to arm64 only with a neutral build path and explicit `--sysconfdir`. Keep `-Dgpl=false`, no GPL or nonfree FFmpeg, and the same pins. Set `ARCHS = arm64`. Embed and sign nested code. Release keeps hardened runtime **and** library validation. Debug builds on this Mac are ad-hoc signed (memory note), so choose and document a Debug-only way to load the libraries, either Developer ID signing for Debug or a Debug-only entitlement, without weakening Release. Add the patch's dated change notice (LGPL-2.1 §2(b)) to the patched files.
  - Success: `check.sh` passes (arm64 only, minimum macOS 15.0, `@rpath` only, patch hash and header present, strict codesign, a loaded-image receipt from the **app**, not a probe). A Debug app and a Release archive both launch headless, log the libmpv and libavformat versions, and refuse an ad-hoc re-signed library in Release. Record the compressed size against 1.1.
  - Backpressure: `bash 01_Project/MediaStack/check.sh "$run"`, then `xcodebuild -scheme ScreenshotFromVideos -configuration Release -derivedDataPath build/dd-1.1 build`, then `lipo -archs` on the app binary returns `arm64`.
  - On this Mac the Release build needs `CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY="Developer ID Application" DEVELOPMENT_TEAM=FDMSRXXN73 PROVISIONING_PROFILE_SPECIFIER=""`. A fresh checkout must run `bash 01_Project/MediaStack/build.sh "$run"` (about 3 minutes, needs network) before the app builds, because `build/mediastack-current` is git-ignored. `check.sh` also takes `--debug APP --release APP --baseline APP`, and `CHECK_EVIDENCE=DIR` for a second run.

- [x] **1.2**: Backend-neutral types and MKV frame selection → `Core/Media/`
  - Depends on / external gates: none
  - Owns: new `01_Project/ScreenshotFromVideos/Core/Media/` (`MediaFrame.swift`, `MediaBackend.swift`, `PlaybackController.swift`, `FrameSource.swift`, `OrdinalSelection.swift`), `scripts/tests/MediaSelectionTests.swift`, `scripts/tests/run-media-selection-tests.sh`. Edits no existing file.
  - Interface: the protocols above, and `OrdinalSelection`: every N frames → ordinals 0, N, 2N. Every N seconds samples the clip clock from zero and resolves each instant to the picture held then, skipping gaps and excluding the endpoint, so a repeated picture gives a repeated entry with a distinct position. Manual dedupes by key. Clip-clock mapping includes the leading gap (`rebase-start-time=no` semantics).
  - Success: pure Swift with no AVFoundation import except CoreMedia for the bridge. Tests cover the spec cases: 28 frames at 1 fps → 0, 10, 20 and 0, 27; offset clip → 1, 1, 2 and 0, 2; empty and endpoint cases; equal-PTS pictures stay distinct by ordinal; and exact CMTime round-trips for time bases 1/1000, 1/90000 and 1001/30000.
  - Backpressure: `bash scripts/tests/run-media-selection-tests.sh` (swiftc, Swift 6 strict concurrency, warnings as errors).

- [x] **1.3**: Production MKV fixture set → `scripts/tests/mkv-fixtures/`
  - Depends on / external gates: none
  - Owns: `scripts/tests/mkv-fixtures/` (generator, manifest, marker verifier, `check.sh`), reusing `scripts/tests/mkv-spike/fixtures/` code by copy or import. Must not edit the spike folder.
  - Interface: a run folder containing the fixtures below and a manifest (track, time base, integer PTS, ordinals, keyframes, display end, size, colour patches with tolerances, SHA-256), plus a verifier that reads frame markers from PNG/JPG/HEIC/WebP and pasteboard dumps.
  - Fixtures: A (VFR hold, B-frames, known last); B (offset 0.5/1/3→4 s, cover art, two tracks, default marked, AAC); 28-frame 1 fps; 20-frame cut at 10; oriented H.264 with colour patches; silent; corrupt (truncated); audio-only; HEVC (must be refused); **equal-PTS**, meaning two distinct pictures with the same timestamp. If Matroska or the muxer can't author it, retain the attempt and record why. That closes the open gate as "not reproducible", not as passed.
  - Success: `check.sh` passes, including negative controls (wrong track, adjacent frame, cover art, blank), and two runs produce identical SHA-256 values.
  - Backpressure: `bash scripts/tests/mkv-fixtures/check.sh "$run"`.

### Wave 2 (parallel — each consumes Wave 1; disjoint ownership)

- [x] **2.1**: MKV frame reader in the app → `Core/MKV/MKVFrameSource*`
  - Depends on: 1.1 (module), 1.2 (`FrameSource`, `MediaFrame`), 1.3 (fixtures)
  - External gates: none
  - Owns: new `Core/MKV/` reader files (Swift plus a small C shim ported from `reader.c`), `scripts/tests/MKVReaderTests.swift` and its runner.
  - Interface: `MKVBackend.open` → `FrameSource` instances for 3.1/4.1. Track rule: the default supported moving-picture track, otherwise the first in file order, ignoring attachments and cover art, verified by stream index plus header fingerprint (FFmpeg reports `AVStream.id` 0). A picture lasts until the next distinct PTS, since packet durations are unreliable. Index on demand with progress and cancellation. Full-resolution read with orientation and pixel aspect applied, plus a bounded-size thumbnail read and an in-order sequence. Non-H.264, or H.264 that isn't 8-bit, throws `unsupportedCodec` naming the codec.
  - Success: on fixtures A, B, 28-frame, cut and oriented, nonsequential reads match the manifest's track and ordinal and are rejected for ordinal+1. Gap and endpoint give specific errors. Stale generation is refused. Cancel releases all frames and packets. Peak cache is bounded and recorded. Corrupt, audio-only and HEVC give their typed errors. The source hash is unchanged.
  - Backpressure: `bash scripts/tests/run-mkv-reader-tests.sh "$fixtures"`.

- [x] **2.2**: MKV player surface in the app → `Core/MKV/MKVPlayback*`, `UI/MKVPlayerSurface.swift`
  - Depends on: 1.1, 1.2 (`PlaybackController`), 1.3
  - External gates: U1 applies only to visible controls. The surface, keying and transport API can be built before U1.
  - Owns: new `Core/MKV/MKVPlayback*.swift` (port of `mkv_player.c`), `UI/MKVPlayerSurface.swift`, a headless `scripts/tests/MKVPlaybackTests` runner, and the 2.2 Atlas evidence.
  - Interface: `PlaybackController` for MKV. The presented key comes **only** from the drawn-frame tag's PTS through the reader's index (judged by `frame_id`, not REDRAW). Exact seek uses coalescing, and a pending seek never replaces the presented key. Play/pause/rate (J/K/L where libmpv supports it), step ±1 and audio. libmpv options lock access to the selected file only: no scripts, no user config, no sidecars, no external references or playlists, `rebase-start-time=no`, interpolation off.
  - Success: the spike's audit is repeated in-app with 0 wrong keys, including during playback. Atlas screenshots of the app surface agree with the reported key on both sides of a held seek and on the final picture. The direct-file sampler shows only the selected clip, and the sidecar controls are caught. First-picture and seek latency are recorded.
  - Backpressure: `bash scripts/tests/run-mkv-playback-tests.sh "$fixtures"` plus Atlas evidence under `docs/validation/direct-mkv-prod/2.2/`.

- [x] **2.3**: Native playback and strip behind `PlaybackController` (no MKV yet) → strip, player, view-model player parts
  - Depends on: 1.2
  - External gates: none
  - Owns: `Thumbnail/*` (StripModel, ThumbnailStripView, ThumbnailRenderer, ThumbnailCache, ThumbnailCellView, SeekCoalescer, RangeCellHighlight), `UI/PlayerView.swift`, `UI/LeftPaneView.swift`, and the player/seek/strip-feeding members of `App/ExtractionViewModel.swift` (load creates the controller; Copy and Q read `presentedFrame`).
  - Interface: an `AVPlaybackController` adapter, a strip driven by `PlaybackController` and a thumbnail provider protocol, and a thumbnail cache key that can carry an ordinal (an exact key for MKV, milliseconds kept for native).
  - Success: native behavior is unchanged. `run-seek-coalescer-tests.sh`, `StripSelectionTests`, `ThumbnailViewportTests`, `ThumbnailRendererRetryTests` and `RangeViewModelTests` pass, plus an Atlas check that play, scrub, J/K/L, arrows, Q, Command-click, Copy and range marking behave as in 1.1 on a release fixture.
  - Backpressure: the listed `scripts/tests/run-*.sh` scripts, then a Debug build into `build/dd-2.3`, then the Atlas run.

- [x] **2.4**: Native export and scene scan behind `FrameSource` (no MKV yet) → pipelines
  - Depends on: 1.2
  - External gates: none
  - Owns: `Core/ExtractionPipeline.swift`, `GroupedExtractionPipeline.swift`, `SequentialFrameReader.swift`, `SceneScan.swift`, `SourceFrameIndex.swift` (AV build moves behind `FrameSource`; the `Frame` shape is kept), `FrameExtractor.swift`, `VideoMetadataLoader.swift`, `Models/ExtractionRequest.swift`, and their tests. It must not edit `ExtractionViewModel.swift`. If a call-site signature changes, keep a compatible overload for 4.1 to migrate.
  - Interface: pipelines take a `FrameSource` factory and either `[MediaFrame]` (exact) or the existing `[CMTime]` (native Interval/Manual, unchanged).
  - Success: `run-extraction-pipeline-tests.sh`, `run-range-export-tests.sh`, `run-range-index-tests.sh`, scene tests, `run-filename-containment-tests.sh` and `run-range-output-check.sh` all pass with outputs byte-identical to before on the release fixtures.
  - Backpressure: those scripts, then a Debug build into `build/dd-2.4`.

### Wave 3 (serial — first end-to-end MKV slice; touches the view model)

- [x] **3.1**: Open, play, browse, Copy and Q for MKV in the app
  - Depends on: 2.1, 2.2, 2.3
  - External gates: U1 for the visible transport controls. Without U1, ship the surface with strip and keyboard transport only, and record that as provisional.
  - Owns: `UI/FilePickers.swift`, `UI/DropHandling.swift`, `ContentView.swift`, `ScreenshotFromVideosApp.swift`, `Info.plist` (an MKV document/UTType declaration if needed), the load and error parts of `ExtractionViewModel.swift`, `LeftPaneView.swift` (surface switch), and `RightPaneView.swift` metadata display.
  - Work: accept `.mkv` by UTType and extension in the picker, the drop and Open Video. `load()` chooses the backend. MKV shows its first picture before the index finishes, then the strip fills. Thumbnails at max zoom are keyed by ordinal. Command-click queues the thumbnail's own key. Q and Copy use the presented key. The outline and frame counter follow it. Show clear messages for unsupported codec, corrupt and audio-only files, and for files dropped while unsupported (today these are silently ignored). Generation guards cover every MKV callback.
  - Success: the first three acceptance criteria hold in-app for open, play, browse, Copy and Q (export comes in 4.1). Atlas evidence shows visible frame, outline, counter and clipboard pixels agreeing on fixture A, including Copy during a pending seek. Alternating MKV and MP4 with work pending leaves no stale effects. Native release-fixture behavior is unchanged.
  - Backpressure: all `scripts/tests/run-*.sh`, the reader and playback runners, a Debug build into `build/dd-3.1`, and an Atlas script whose evidence goes to `docs/validation/direct-mkv-prod/3.1/`.

- [x] **3.2**: Profile the MKV seek and first-picture latency (investigation only)
  - Depends on: 2.2
  - External gates: none
  - Owns: a report at `docs/validation/direct-mkv-prod/3.2-latency.md`. Edits no source file; fixes go to the owner of the affected file, or into 4.1 when it touches the view model.
  - Success: the ~214 ms seek and ~265 ms first picture are explained with traces (for example, keyframe distance, libmpv seek mode, the index or render wake-up), and one or more concrete, measured candidate fixes are named. No performance threshold is invented.
  - Backpressure: a reproducible measurement script cited in the report.

### Wave 4 (parallel — 4.1 export in the view model; 4.2 player fixes in the MKV player files; disjoint ownership)

- [x] **4.1**: Manual, Interval and Scenes & Ranges export for MKV
  - Depends on: 3.1, 2.4, 1.2
  - External gates: none
  - Owns: the export, preview-count, scene and range parts of `ExtractionViewModel.swift`, `Core/TimeListGenerator.swift` (MKV routes to `OrdinalSelection`; native unchanged), `Models/RangeExportPlan.swift`, `UI/RangeInspector.swift`, `UI/RightPaneView.swift` (after 3.1), `Services/FilenameTemplater.swift` and `Core/TimestampFormatter.swift` (source-relative MKV labels only if needed).
  - Work: Manual dedupes by key. Interval Frames and Seconds use ordinal selection. Scene scan and range export use MKV `FrameSource` sequences. Preview counts equal the disk counts. Repeated samples get distinct names. Overlays are source-relative. All four formats are supported, and cancellation keeps completed files with actual counts.
  - Success: the export criteria hold on fixtures (28-frame, offset, cut, oriented, colours), checked by the 1.3 verifier from the files on disk. The native output of `run-range-output-check.sh` and `run-export-media-acceptance.sh` is unchanged.
  - Backpressure: a new `scripts/tests/run-mkv-export-acceptance.sh "$fixtures"` plus all existing runners.

- [x] **4.2**: Apply the measured 3.2 player fixes (added December 7, 2026: the user took all four)
  - Depends on: 3.2, 2.2
  - External gates: none
  - Owns: `Core/MKV/MKVPlaybackOptions.swift`, `Core/MKV/MKVPlaybackController.swift`, `Core/MKV/MKVPlaybackRenderer.swift` (only if needed), `scripts/tests/MKVPlaybackTests.swift`, `scripts/tests/run-mkv-playback-tests.sh`, `scripts/tests/mkv-latency/` (the probe's options copy may need to follow). Must not edit `ExtractionViewModel.swift` or any 4.1 file.
  - Work: `hwdec=no` (software decoding), `dither=ordered`, `initial-audio-sync=no`, and in `setRate` a re-seek to the presented picture before playing on at the new rate ([report](docs/validation/direct-mkv-prod/3.2-latency.md#candidate-fixes-measured)). Keys stay exact.
  - Success: `run-mkv-playback-tests.sh` gives 0 wrong keys, with pacing checks that fail on the old options: fixture B with audio, 1× from 1.0 to 3.0 s about 2,000 ms (was ~455), and 0.5× intervals doubled (F28 and B). `run-mkv-latency.sh` (1–2 runs) shows seeks and first picture at or below the report's 1+2 figures. Atlas on the app: fixture B plays with sound aligned after a seek, a rate change to 0.5× paces correctly, and the picture on fixture oriented/colour shows no visible dither pattern.
  - Backpressure: `run-mkv-playback-tests.sh`, `run-mkv-reader-tests.sh`, `run-indexed-clip-view-model-tests.sh`, a Debug build into its own DerivedData, then the Atlas check with evidence in `docs/validation/direct-mkv-prod/4.2/`.

### Wave 5 (verification — parallel)

- [ ] **5.1**: Integrated acceptance run — *evidence complete except U2; awaiting the user's three by-hand checks*
  - Depends on: 4.1, 4.2
  - External gates: U2 (added December 7, 2026: the parts Atlas cannot do)
  - Owns: `docs/validation/direct-mkv-prod/5.1/` (evidence only; failures go back to the owning task).
  - Success: every Acceptance Criteria item above is checked with retained evidence. That means headless runners for the counts and pixels, and an Atlas run for open by picker and drop (spaces and non-ASCII path), playback with audio cue alignment, seek reversals, Copy, Q, Command-click, export, recovery inputs, cancellation, and alternating MKV and MP4. Direct-file and offline checks are rerun on the Release build.
  - Backpressure: `run-mkv-export-acceptance.sh`, all `run-*.sh`, the Atlas script and the evidence README.

- [x] **5.2**: Independent review (code and security)
  - Depends on: 4.1
  - External gates: none
  - Owns: a review report. Findings return to the implementation owner.
  - Success: the review covers generation and stale-callback safety, Swift 6 concurrency at the libmpv and FFmpeg callback boundary, memory release on unload, libmpv access lockdown and malformed-file handling. Applicable findings are fixed and the affected checks rerun.
  - Backpressure: `/check code` and `/check security` scoped to the MKV diff; the affected runners rerun green.

## External checks

- [x] **U1**: User confirms the MKV player controls (UI changes protocol)
  - Depends on: none. Ask before 3.1 starts.
  - Requires: the user's decision.
  - Gates: the visible transport in 3.1 only.
  - Question: AVPlayerView supplies inline play/scrub/step chrome for MP4, and libmpv has none. Proposed: a thin transport bar under the MKV surface (play/pause, scrub, step ±1, time), built from existing house controls, so MKV and MP4 feel the same. The alternative is no bar, using the strip and keys only.
  - While unavailable: 2.2 and the non-visual parts of 3.1 continue.
  - **Decided December 7, 2026:** the user chose the thin transport bar under the MKV surface (play/pause, scrub, step ±1, time), built from existing house controls. 3.1 builds it; follow the UI changes protocol for placement.

- [ ] **U2**: By-hand acceptance checks the Atlas helper cannot do (added December 7, 2026 from 5.1)
  - Depends on: 5.1's evidence run (done).
  - Requires: the user, on the Release build (or the E2 candidate).
  - Gates: 5.1, so E2.
  - Clips: `/Users/sim/ProgrammingProjects/1-macOS/ScreenshotFromVideos/build/mkv-fixtures/run-20261207-092436-1/Prüfung clips/` (the folder name already has a space and a non-ASCII letter).
  - Steps: (1) drag `28 frames – 1 fps.mkv` from that Finder folder onto the window: it opens and plays. (2) Play `Fixture B – offset tracks.mkv` with sound on and seek a few times: the beeps land on the picture changes. (3) Turn Wi-Fi off, open an MKV and export: it works with no network prompt.

- [x] **E1**: Licence review of the distributed media stack
  - *December 7, 2026: review prepared ([evidence](docs/validation/direct-mkv-prod/E1/README.md)). libmpv has no GPL-only code (385 compiled files checked, 0 GPL); FFmpeg is LGPL; the change notice is in place; relinking tested with a one-command ad-hoc re-sign. Decided the same day ([§25](docs/decisions.md)): source archive as a GitHub Release asset, notices from the About window, the tested re-sign for relinking, the user owns security updates. Done the same day ([evidence](docs/validation/direct-mkv-prod/E1/README.md#implemented-december-7-2026)): Acknowledgements page linked from About (AppCitizenshipKit 0.1.3), complete licence texts in `build.sh`, `source-archive.sh`, release steps. AppCitizenshipKit 0.1.3 is published and `project.yml` uses it from GitHub.*
  - Depends on: 1.1
  - Requires: the user's decision, with Claude preparing the material.
  - Gates: shipping (E2) only, not development.
  - Success: a file-level review of the compiled libmpv sources under `-Dgpl=false`; the dated change notice in the modified libmpv; corresponding source and the patch shipped or offered as decided; FFmpeg/libplacebo/FriBidi LGPL notices, FreeType FTL credit and the permissive notices in the app (About or Acknowledgements); and relinking practical (separate replaceable dylibs). Owner named for security updates to the stack.

- [ ] **E2**: Signed arm64 release candidate
  - Depends on: 5.1, 5.2, E1
  - Requires: this Mac's Developer ID and notary profile (`DiskVerdict`), and Sparkle `eH6j…` key.
  - Gates: release.
  - *December 7, 2026, Intel check answered: the published 1.0 DMG (7,662,843 bytes, as in the appcast) and the current build both carry Sparkle 2.9.3, which reads `<sparkle:hardwareRequirements>arm64</sparkle:hardwareRequirements>` (added in 2.9.0). On a native Intel process the item is dropped from the candidates (`SUAppcastDriver.m:508`); a manual check says "Your Mac is too old" (`SPUBasicUpdateDriver.m:207`); Apple silicon and Rosetta pass. So the new item needs that one element, with `minimumSystemVersion` left at 15.0. Still to verify at E2: an Intel run if a machine is available, otherwise the Sparkle source citation stands.*
  - Success: [RELEASE.md](docs/RELEASE.md) is followed with the version bumped. The appcast item makes Intel Macs not offer the update (check that the installed Sparkle 2.8 supports a hardware requirement, otherwise pick another mechanism and record it as a decision). Notarized, stapled DMG; Gatekeeper accepts it; nested signatures and library validation verified from the installed copy; download size recorded; native and MKV smoke checks rerun from the installed DMG copy.

- [ ] **E3**: Real screen recording
  - Depends on: 3.1 (usable), 4.1 (export)
  - Requires: a representative MKV recording from the user (for example from OBS).
  - Gates: user acceptance only. It can't replace the numbered-fixture evidence.
  - Success: the user opens, browses, copies and exports from it and confirms that the stills match what they saw.

---

## Operational Learnings
- From task 1.1: the self-check runs only with `SFV_MEDIASTACK_SELFCHECK=1`, exits before `main()`, and is compiled into Release too; 5.2 should review it. `Sparkle.framework` stays universal (prebuilt) and is reported as INFO.
- From task 1.2: clip time is source PTS (`rebase-start-time=no`), while the spike's `reader.c` used the container start time as zero, so 2.1 must follow PTS. `MediaFrameIndex.frame(at:)` is half-open and returns nil at the endpoint, unlike `SourceFrameIndex`. Native CMTime keys compare structurally (1/2 is not 300/600). `MediaClip` was added so one open hands out several `FrameSource` instances and the player. 4.1 should pass the interval as `MediaRational(decimalSeconds:)`, not a Double.
- From task 1.3: equal-PTS was reproduced (fixture EQPTS, ordinals 4 and 5 at 160 ms). The rotation is 90° counterclockwise in Matroska Projection, so 2.2 must confirm that libmpv's demuxer applies it as FFmpeg does. CORRUPT_MID decodes 21 of 50 pictures; 2.1 decides between an error and a partial result. Non-square pixel aspect is not covered by any fixture.
- From the experiment: force a 1 ms encoder time base when authoring fixtures. Take leading gaps from packet PTS, not ffprobe's stream start. AAC priming is unsignalled, so the beeps were authored 32 ms early. Crop screenshots to the picture before verifying.
- libmpv's `time-pos` and render deadlines are not the presented frame. Only the patched drawn-frame tag is. Judge identity by `frame_id`, since a promoted dropped frame arrives as a REDRAW with a new id.
- mpv 0.42's cocoa view needs Metal/Vulkan, so the spike rendered through OpenGL with a VideoToolbox copy-back. Keep that unless 2.2 shows a measured reason to change.
- Build paths appear in the libraries' config strings, so release builds need a neutral prefix (1.1).

- From task 2.1: the clip's index comes from `MKVClip.frameIndex(progress:)`. It scans once, caches the result on the clip, and `completedIndex` returns it without waiting. The verified track is `clip.stream.track` (FFmpeg stream index plus a header fingerprint). Frame identity comes from each packet's decode index (`AV_CODEC_FLAG_COPY_OPAQUE`), never from timestamp matching. A cut-short file opens with its readable pictures and `indexReport.truncated` ([§24](docs/decisions.md)); 3.1 decides how that is shown. Mirroring and non-square pixel aspect are implemented but untested. Packets before the first keyframe are left out of the index.
- From task 2.2: `MKVPlaybackController(url:generation:metadata:)` plus `setFrameIndex(_:)`; `MKVClip.makePlaybackController()` wires both and closes the player with the clip. Equal-PTS pictures show no key. Before the index arrives, a time seek shows libmpv's "first picture at or after". **With audio on, libmpv's timing drifts while the keys stay right:** on B the final picture came about 455 ms after the previous one instead of 2,000 ms, and at 0.5× B's second picture arrived at 1× timing. Silent clips stay within 33 ms. This goes to 3.2. The Debug-only `SFV_MKV_SURFACE_TEST` window has its own small stream picker and indexer; 3.1 can switch it to the reader, and 5.2 should review it. The `MKVPlayerShim` module map sits in `MediaStack/module/`.
- From task 2.3: the view model holds `playback: (any PlaybackController)?`, created in `load()`. Native `presentedFrame` is the raw player clock (stream 0), as Q and Copy used in 1.1; index snapping happens only where it already did. `PlaybackController.pendingSeekTime` was added with a default of nil, and **the MKV controller should implement it in 3.1**, otherwise held arrows and I/O marks anchor on the clock. MKV thumbnails plug in through `ThumbnailProvider`, and `StripModel.thumbnailRequest(for:)` is where exact frames attach to cells. Command-click still queues `request.time`; 3.1 switches it to the frame key. The cell now reads the click event's own modifiers (the global flags are the fallback), so Atlas can drive Command-click. AVPlayer's clock and picture disagree after reverse play in 1.1 too (TASKS inbox).
- From task 2.4: `ExtractionPipeline.run(_:frames:labelTimes:makeSource:…)` (exact Interval and Manual), `run(_ grouped:frames:makeSource:…)` (ranges) and `SceneScan.scan(frames:makeSource:progress:)` take `[MediaFrame]` and a `FrameSourceFactory`; the old signatures remain. The range export now opens its reader at the first decode and retries a fresh reader after a failed picture; this only differs from 1.1 when AVAssetReader itself fails. Native keys use stream 0 and `MediaFrame(presentationTime:)`. For edited movies with mixed timescales, the native index time base can differ from `metadata.timeBase`.

- From task 3.1: the view model opens MKV through `IndexedMediaClip`, scans the index once (`frameIndex`), then calls `setFrameIndex` on the player and rebuilds the strip. At every-frame zoom the MKV strip density is the average picture rate, so cell i is picture i. The Manual queue is `manualCaptures` (exact keys, deduped by key, ordinal as tie-break); `manualTimes` is a compatibility view that export still reads, so **4.1 must switch Manual export to `manualCaptures[].frame`**. 4.1 gets the index from `vm.indexedFrameIndex` and readers from `indexedClip.makeFrameSource()`; `MediaFrameIndex.sourceFrames` gives the native `Frame` shape for ranges. Until 4.1, MKV export fails with its AVFoundation error and Scenes & Ranges says "doesn’t support MKV files yet". Copy uses its own reader and waits for the index scan. Every MKV callback checks `clipGeneration`; a private `NSPasteboard` is injectable for tests. Cut-short files show a caption in the right pane's export footer. Debug-only inputs `STILLS_TEST_OPEN_MOVIE` (several files separated by "|"), `STILLS_TEST_DROP` and `STILLS_TEST_PRESENTATION_HOLD` (H key) are for 5.2 to review. Not covered in Atlas, left for 5.1: paths with spaces/non-ASCII, a real Finder drag, the stale-Copy case in the GUI (headless only). In Atlas, raise the window by clicking its title bar before each action. Native MP4 B shows black in its 0–0.5 s leading gap while MKV shows the first picture (native behaviour, not a regression).
- From task 3.2 ([report](docs/validation/direct-mkv-prod/3.2-latency.md)): the experiment's ~214 ms seek and ~265 ms first picture came from its own host (property reads blocking against libmpv's render, broken by a 200 ms timeout); the app's controller doesn't hit it. App baseline: first picture 171.7 ms cold / 55.5 ms warm (VideoToolbox session setup ~100 ms cold; mpv's dither matrix ~20 ms per open), seek 20.7 ms on A, plus about 4–5 ms per decoded picture from the keyframe at 1080p (600 pictures: 3 s). Audio drift is two libmpv behaviours: (a) with audio, `initial-audio-sync` holds the audio and skips pacing for the next picture, so a long hold is shown early; (b) a rate change doesn't rescale the already-scheduled next picture. Measured candidate fixes, all in the MKV player files and not yet applied (TASKS Backlog, user decision on hardware decoding): `hwdec=no` (seeks ~2 ms, 1080p 600-picture seek 286 ms, about +0.17 CPU core during 1080p30 playback), `dither=ordered` or `dither-depth=no` (warm first picture ~31 ms), `initial-audio-sync=no` plus a re-seek after a rate change (all pacing within 13 ms). Reproduce with `scripts/tests/run-mkv-latency.sh FIXTURES OUT [RUNS]` (~25 min at 5 runs).
- From the Wave 3 merge: test runners that compare open-file paths must use physical paths (`pwd -P`); with `TMPDIR` under `/var`, the kernel reports `/private/var/…`.

- From task 4.1: MKV export builds its selection with `TimeListGenerator.selection(for:in:manual:)` (new `Core/TimeListGenerator+Indexed.swift`) over `vm.indexedFrameIndex` and runs the `[MediaFrame]` pipeline overloads; ranges use a `SourceFrameIndex` built from the clip's index (`SourceFrameIndex.init?(indexed:sourceURL:)`, plus a public initializer added to 2.4's `SourceFrameIndex.swift`). Interval Seconds labels each file with the exact sampled instant (names and overlay), so repeated samples stay distinct; `{frame}` is the true ordinal. A queued key that no longer matches the index refuses export with a message. Standard-export cancellation throws, so the real count comes from the view model's write log ("Cancelled — N of M written"). The headless runner uses `cwebp` for WebP; the app's own encoder was checked in Atlas at the Wave 4 merge. `RightPaneView`'s fps hint still shows the nominal rate for MKV, and `LeftPaneView.burnInTimestamp` in Ranges mode still looks up by clock (display only); 5.1 should look at both.
- From task 4.2: `hwdec=no`, `dither=ordered` and `initial-audio-sync=no` are the defaults; `setRate` pauses, seeks exactly to `targetOrdinal ?? presented ordinal` and resumes when that seek settles, only when the speed changes and an index exists. It briefly emits `.rate(0)`, so a transport button bound to the rate could flicker (5.1: watch for it). Pacing gates live in `run-mkv-playback-tests.sh` (case `pacing`) and fail on the old options (453 / 505 / 1,005 ms). The app's rate ladder has no 0.5×, so 0.5× stays headless; check rate changes with L in Atlas. Sound through Core Audio and gradient dithering are not verified.
- From the Wave 4 merge: in Atlas, selecting a range adds endpoint previews that push the Ranges list down about 43 points, so re-read row positions before a Command-click; raise the window by clicking its title bar first.

- From task 5.1 ([evidence](docs/validation/direct-mkv-prod/5.1/README.md)): an ad-hoc Release build compiles but won't launch, because library validation refuses the ad-hoc Sparkle (different Team IDs, as in 1.1). Release checks need the Developer ID build (team FDMSRXXN73, not notarized), which 5.1 built into `build/dd-wave5-release`. Atlas can't start a Finder drag, use the Go to Folder sheet or hear audio, and this Mac stayed online, so those three moved to U2. In the helper the outline judge can report "none fully visible" while the strip scrolls toward a pending seek target; the picture itself agrees.
- From task 5.2 ([review](docs/validation/direct-mkv-prod/5.2-review.md)) and its fixes (`66a475f`): mpv's demux_mkv counts every TrackEntry for `ff-index` while FFmpeg skips unknown types, so the player now matches the reader's track by position among moving-picture tracks (`MKVTrackMatch`, size checked only when there are several). In mpv 0.42 `vd=h264` alone doesn't restrict anything, because every other decoder is appended unless the list ends in `-`; hence `vd=h264,-` / `ad=aac,-` (deprecated, two warn lines per open). FFmpeg's `codec_whitelist` doesn't fail `find_stream_info` for other streams. The `deinit` guards on the renderer and core are assert-only: a release-mode `close()` could deadlock on the render queue.

## Blocked Tasks
None yet.

---

## Execution Log

| Wave / task IDs | Assignments or serial reason | Validation / evidence | Commits or exception | Remaining gates / next action or stop reason |
|---|---|---|---|---|
| Wave 1: 1.1, 1.2, 1.3 | Three fresh parallel agents with disjoint files. 1.1 regenerated the project. The coordinator re-ran each check. | 1.1: `check.sh` exit 0, 0 failures (308 PASS with Debug, Release and 1.0 baseline; 192 PASS on the archive). Release build exit 0, `lipo` gives `arm64`. Debug, Release and archive logged mpv 0.42.0 and FFmpeg 9.1 (libavformat 63.16.100) in the Atlas helper. The Release copy refused an ad-hoc re-signed `libass` (different Team IDs). Zipped app is 17.5 MiB, against 7.0 MiB for 1.0 (no 1.1 build exists locally). Evidence: `build/mediastack-20261207-0920/`. 1.2: `run-media-selection-tests.sh` 609 checks, 0 failures. 1.3: `check.sh` exit 0 in two runs (`build/mkv-fixtures/run-20261207-092436-1` and `-2`), 246/246 expected, 18/18 rejected, 16/16 colour patches, identical SHA-256. | 1.2 `3a2ab9d`, 1.3 `1513e12`, 1.1 and docs in the Wave 1 close-out commit | Wave 1 done, as the user scoped it. Wave 2 (2.1–2.4) is ready and needs a new request. U1 is due before 3.1. E1 can start now that 1.1 is done (`MediaStack/NOTICES-draft.md`). |
| Wave 2: 2.1, 2.2, 2.3, 2.4 | Four fresh parallel agents, each in its own git worktree, so a half-finished edit in one couldn't break another's test compile. Each worktree started before Wave 1 and was fast-forwarded to `e30c64b`. The coordinator cherry-picked the four commits, wired `MKVClip.makePlaybackController()` to 2.2's controller, fixed two runner breakages from the merge, reran everything and did the 2.3 Atlas check. | **Native** (merged `main`): seek-coalescer, strip-selection, thumbnail-viewport, thumbnail-renderer-retry, range-view-model, media-selection (609), frame-source, extraction-pipeline, range-export, range-index, scene-scan, scene-detection-probe, scene-folder, filename-containment, time-list-generator (1031 + 13), timestamp-formatter and release-preparation all exit 0. 2.4's byte-identity check: all 160 images from the existing runners hash the same before and after (`build/wave2-evidence/agents/evidence-2.4/`). `run-export-media-acceptance.sh` fails the same way before and after: its own ProRes fixture encodes 64 samples, not 60 (TASKS inbox). **MKV:** `run-mkv-reader-tests.sh` 414 checks, 0 failures (`build/wave2-evidence/reader/`); `run-mkv-playback-tests.sh` 797 presentations, **0 wrong keys**, 111 shots, 0 failures (`build/wave2-evidence/playback/`). 2.2 Atlas: 24 screenshots, 0 failures, and libmpv opened no sidecar ([evidence](docs/validation/direct-mkv-prod/2.2/README.md)). Latency: first picture 50–206 ms headless (305 ms in the app), seek 18–87 ms. **Build:** merged Debug into `build/dd-wave2` succeeded with no new warnings. **2.3 Atlas:** load, click-seek, arrows, Q, L/K, Copy (frame 173 on screen and on the clipboard) and range marking 39–79 match 1.1 behaviour. Command-click needed a one-line fix (the cell read the global modifier flags, which a posted click doesn't set); after it, Command-click, J/K and scrubbing pass too. The clock-versus-picture mismatch after reverse play also appears on the pre-Wave-2 build ([evidence](docs/validation/direct-mkv-prod/2.3/README.md)). | 2.3 `ed17a3d`, 2.4 `37f4b0e`, 2.1 `910ff32`, merge fix `a88a987`, 2.2 `a8640d1`, wiring `28d81a7`; the Command-click fix, plan and docs in the Wave 2 close-out commit | Wave 2 done, as the user scoped it. Next: ask U1 (MKV player controls), then Wave 3 (3.1 and 3.2 in parallel) on a new request. E1 can start any time. |
| Wave 3: 3.1, 3.2 | Two fresh parallel agents, each in its own git worktree under `build/worktrees/` (branched from `5899042`, media stack and fixtures symlinked). The coordinator cherry-picked both onto `main`, rebuilt, reran every runner, and fixed the playback runner's path check. | **3.1:** `run-indexed-clip-view-model-tests.sh` (new) 71 checks, 0 failures, and failed with the generation guards removed; reader 414 checks, 0 failures; playback 0 wrong keys with new `pendingSeekTime` checks; Atlas driver 0 failures on fixture A: picture, outline, counter, transport time and clipboard agree, Copy during a held seek gives the presented #12 then #13 after release, Command-click queues #14, MKV↔MP4 alternation clean, HEVC/audio-only/corrupt refused with named messages, cut-short opens with notice, rejected drop shows a message ([evidence](docs/validation/direct-mkv-prod/3.1/README.md)). **3.2:** 73 measurement steps, all exit 0 ([report](docs/validation/direct-mkv-prod/3.2-latency.md)). **Merged `main`:** Debug build into `build/dd-wave3` exit 0, no new warnings; all 22 runners exit 0 except `run-export-media-acceptance.sh` (the known 64≠60 fixture failure); `run-mkv-playback-tests.sh` first failed 2 isolation checks on `main` because `TMPDIR` under `/var` didn't match the kernel's `/private/var` paths, fixed with `pwd -P`, then 807 presentations audited, 0 wrong keys, 0 failures. `run-range-output-check.sh variable-repeat` fails the same on `5899042` (TASKS inbox). Logs: `build/wave3-evidence/`. | 3.1 `1372796` + evidence `ad59a8f`; runner fix `18ebae3`; 3.2 `c0b7ea7`; close-out commit follows | Wave 3 done, as the user scoped it. Next: decide which 3.2 player fixes to take (TASKS Backlog), then Wave 4 (4.1) on a new request. E1 can start any time. |
| Wave 4: 4.1, 4.2 | 4.2 added at the user's request (all four 3.2 fixes). Two fresh parallel agents, each in its own git worktree under `build/worktrees/` (branched from `605aa2c`, media stack and fixtures symlinked); only 4.2 used Atlas. The coordinator reviewed both diffs, accepted 4.1's small initializer in 2.4's `SourceFrameIndex.swift`, cherry-picked onto `main`, rebuilt, reran every runner and did the export check in Atlas. | **4.1:** `run-mkv-export-acceptance.sh` 127 checks, 0 failures: 28-frame Interval 10 s → 0, 10, 20 and Manual → 0, 27; offset every 1 s → 1, 1, 2 with distinct names, every 2nd frame → 0, 2; cut-at-10 scenes → 0, 4, 8 / 10, 14, 18 and range 12–18 step 3 → 12, 15, 18 in all four formats; oriented/colour 320×240 upright, 64 patch rows in tolerance; cancellation keeps files with real counts; stale clip untouched; fixture SHA-256 unchanged ([evidence](docs/validation/direct-mkv-prod/4.1/README.md)). **4.2:** pacing gates fail on the old options (453 / 505 / 1,005 ms) and pass on the new (2,001 / 1,008 / 2,008 ms); latency cold 42 ms, warm 19–22 ms, seeks 2.0–2.4 ms; Atlas: B hold ~2,011 ms, 1×→2× hold 1,067 ms, no dither pattern ([evidence](docs/validation/direct-mkv-prod/4.2/README.md)). **Merged `main`:** Debug build into `build/dd-wave4` exit 0, no new warnings; every runner exit 0 except the two known ones (export-media-acceptance 64≠60, range-output-check usage); playback 878 presentations, 0 failures; Atlas on the merged build: Interval 10 s WebP predicted 3, wrote ordinals 0, 10, 20 with the app's real WebP encoder; Scenes & Ranges on MKV detected 2 scenes and wrote 0, 4, 8 / 10, 14, 18 ([evidence](docs/validation/direct-mkv-prod/wave4/README.md)). | 4.2 `0e1f95b` + evidence `90bb25d`; 4.1 `ea163da`, runner `26030d9`, evidence `0699e9b`; plan `605aa2c`; close-out commit follows | Wave 4 done, as the user scoped it. Next: Wave 5 (5.1 integrated acceptance, 5.2 independent review) on a new request. E1 can start any time; E3 needs a real recording from the user. |
| Wave 5: 5.1, 5.2, then fixes | Two fresh parallel agents on `main` (`f7f2acf`): 5.1 built into its own DerivedData and drove Atlas; 5.2 was read-only. Then one fresh agent fixed F1, F2 (runtime), F3, F6, F7, F8; the coordinator limited F1's size check to files with several moving-picture tracks so an ordinary recording can't be refused, and reran the checks. | **5.1:** Debug and Developer ID Release builds exit 0, arm64, no new warnings; 21 runners exit 0 plus the two known (64≠60 ProRes fixture, range-output-check usage); export acceptance 127 checks, playback 870 presentations / 0 wrong keys, reader 414, indexed-clip 72; fixture SHA-256s unchanged. Atlas on Release: real picker opened `Prøve klip/28 frames – 1 fps.mkv`, Interval 0/10/20 and Manual 0/27 in PNG/JPG/HEIC, native MP4 counts as 1.1 and PNGs byte-identical to v1.0; on Debug: VFR reversals, Q during a held seek, Copy and Command-click agree, cancellation "14 of 50 written" with 14 files, HEVC/audio-only/corrupt named and recovered, MKV/MP4 alternation clean; no sockets, only the selected MKV open. **5.2:** no blockers, 2 should-fix, 7 nits. **Fixes:** Debug build into `build/dd-wave5-fix` exit 0; reader 414, playback 0 wrong keys with 16 trackmatch checks and pacing (B hold 2,000 ms, so AAC still decodes), indexed-clip 72, export 127, frame-source pass (`build/wave5-evidence/fix2/`). Not checked in the app after the fixes: they change no visible UI, and the headless playback runner uses the real controller and options. | evidence + review `adf1d55`; fixes `66a475f`; close-out commit follows | 5.2 done. 5.1 waits on U2 (Finder drag, sound by ear, offline). F2's FFmpeg slimming, F4, F5, F9 and three display notes are in TASKS Backlog. Next: U2 by the user, E1 (licence review) any time, then E2 and E3. |

---
*Keep active while required work or acceptance is incomplete. On completion, archive with execution
evidence and update incoming links before retiring the active copy.*
