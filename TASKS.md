# Tasks

## Active plan

[Direct MKV support, production](IMPLEMENTATION_PLAN.md): 14 tasks in 5 waves, written December 7, 2026. Waves 1–5 have run (12/14): MKV opens, plays, browses, copies, queues and exports in the app; the review findings are fixed. 5.1 waits on U2 (three by-hand checks by the user). Then E1 (licence review), E2 (signed arm64 release) and E3 (a real recording).

## Completed plans

[1.0.1 fixes](docs/sessions/_archive/2026-11-14_1.0.1_FIXES_PLAN.md) — all eight tasks passed headless checks and independent review November 14, 2026; merged into main December 6, 2026. Real-media acceptance gates E1–E4 were never run.

[Scene detection discovery and frame selector](docs/sessions/_archive/2026-12-03_SCENE_DISCOVERY_PLAN.md) — all three tasks passed. The user confirmed the original Manual-mode gesture on December 3.

[Scene detection and range export](docs/sessions/_archive/2026-12-02_SCENE_AND_RANGE_EXPORT_PLAN.md) — all nine tasks and integrated acceptance passed December 2, 2026.

## v1.0 release closeout

**v1.0 release** (from `/check ship`, 2026-11-09). Historical verification of the published installer.
- [x] **Report export failures (#4)** — implemented 2026-11-09 (`ExtractionPipeline.Outcome` + output-folder pre-check); **user-passed 2026-11-12**: normal export, deleted folder, read-only folder (Manual mode). Partial-failure wording verified by code reading only.
- [x] **About Website link (#6).** Verified December 3, 2026. The URL shipped in v1.0 forwards to the [Stills From Video product page](https://apps.lucesumbrarum.com/apps/stillsfromvideo.html). The page returned HTTP 200, displayed the app name as its heading and linked to its GitHub repository.
- [x] **Notarized DMG (gate 1).** Released 2026-11-13 from `ef9cf50` (tag `v1.0`) on the M1 Max; notarization Accepted, stapled, app passes Gatekeeper.
- [x] **Sparkle-signed appcast item (gate 2).** Signed with `eH6j…` (key switched 2026-11-13); live on `main`.
- [ ] **Artifact smoke test (gate 3).** Install the signed DMG on a clean account/fresh prefs; run Interval and Manual exports and check frame counts. On December 3 the published 1.0 (1000) app installed and launched in the separate AppAtlas account. Both Stills From Video and QuickTime left the native Open button disabled for the same valid MP4. The v1.0 source exported the expected three Interval PNGs and two Manual PNGs in AppAtlas. Those counts remain unverified in the installed v1.0 app. This historical check is deferred. The user passed both export checks on the [signed 1.1 candidate](docs/sessions/2026-12-05.md#resume-after-signed-export-checks). [Smoke test evidence](docs/validation/v1.0-dmg-smoke/README.md)

## Standalone follow-up
- Interval Frames and Seconds, the scene interval, and First and Last frame support dragging and exact entry. The mode tabs stay visible during inspector scrolling. The user accepted the shared fields on December 3 after the range tests and helper interaction checks passed. [Acceptance](docs/sessions/2026-12-03.md#resume-after-numeric-field-acceptance)

Compact footer and native hover tooltips accepted November 6; strict build and all finite user checks passed. See [evidence](docs/validation/window-width-2026-10-29/README.md).

- [x] **Timestamp preview/export format mismatch (2026-11-14) — user-accepted.** User screenshot shows frame timecode in the preview and manual list (`HH:MM:SS:FF`). Inspected `/Users/sim/ProgrammingProjects/1-macOS/LLM-UsageStatus/03_Screenshots/Screen Recording 2026-11-14 at 01.07.17_00-00-05-33.png`: filename uses frame timecode, but burned-in text is `00:05.740` (milliseconds). Before the fix, `LeftPaneView.currentTimeString` used `TimestampFormatter.timecode`, whereas `ExtractionPipeline` burned in `TimestampFormatter.string`.
  - Implemented change: use the existing frame-timecode formatter and source nominal frame rate for the exported overlay, matching preview/manual list and `{timecode}` filenames. Preserve the explicit `{seconds}` filename token's millisecond semantics. User authorized this direction on November 14.
  - Validation: Debug build and strict signature verification passed; four headless formatter/filename cases passed (including fractional FPS and hour rollover), plus unchanged millisecond formatting. User confirmed “works” on November 14; accepted timestamp fix. Specific mode/fractional-rate coverage was not enumerated. See [session and artifact](docs/sessions/2026-11-14.md#resume).

## 1.0.1 findings — plan mapping
Planning requested and completed November 14 using three agents, repository evidence and official web documentation. The [archived plan](docs/sessions/_archive/2026-11-14_1.0.1_FIXES_PLAN.md) now owns status; these entries preserve the finding-to-task mapping. Wave 1 foundations, Wave 2 boundaries/recovery and Wave 3 job isolation are implemented and validated; all implementation/review tasks are now complete; external gates stay open. Release remains on hold. Evidence: [independent review and probes](docs/validation/release-review-2026-11-14/README.md).

- **Recover batch decode failures.** → plan 2.2. Original video reproduces exactly 9/12; fresh single-image retries recover all three. Plan bounded retry preserving requested labels/order/count and cancellation; keep failure reporting for unrecoverable frames.
- **Prevent low-FPS timecode crash.** → plan 1.1. Valid 0.25 fps clip rounds the formatter denominator to zero; reproduced trap. Define safe formatting semantics and regression coverage.
- **Exclude invalid clip endpoint.** → plan 2.1. 60-frame clip generates 61 requests; final request fails or duplicates last frame. Align generation, count preview, and manual endpoint handling.
- **Isolate export-job state.** → plan 3.1. Controlled production-view-model harness proves cancelled A can clear B's busy state and cancellation handle. Plan job identity/lifetime protection.
- **Constrain generated filenames to output folder.** → plan 1.2. Editable `../{counter}` resolves outside the selected folder. Define filename-component validation and user-visible error behavior.
- **Harden release preparation.** → plan 1.3 / 4.1; E2–E4. Preserve accepted builds in dedicated staging; propagate archive/export failure; validate version 1.0.1/build 1010; publish/verify release asset before live appcast. Do not run current script's whole-build-directory deletion.

## Backlog
- Thumbnail drag scrubbing (2026-10-29): holding the mouse button and dragging across thumbnails leaves the original selected frame active. User clarification confirms the symptom; source currently supports click-to-seek only (`ThumbnailCellView.onTapGesture`), with no drag-selection handler. Add continuous selection/seek while dragging as a future interaction improvement; preserve plain-click and Command-click capture. Not implemented or runtime-reproduced by agent.

- Video information status bar: show useful loaded-video metadata (duration, resolution, frame rate, codec); user suggested 2026-10-28. Address after thumbnail slowness; placement/content need design review.

- At every-frame zoom, playback can reach uncached thumbnails and show black cells. User accepted this as a deferred limitation on 2026-10-28; eventual fill after pausing was not explicitly confirmed in that final check. The separately promoted paused slider-zoom failure (2026-10-29) was fixed by measured demand plus bounded decode retry and user-passed on 2026-11-01 (task 4.1). Retain this older playback catch-up limitation separately; do not reopen the accepted paused-fill case.
- Continuous zoom density produces mostly distinct timestamp cache keys; consider a reusable sampling ladder only if further performance work is requested.

- [v1.1] Diagnostic logging (#5): replace the 3 production `print()` calls (`ExtractionPipeline.swift:113,124`, `ThumbnailRenderer.swift:69`) with `Logger`; no `os.Logger` exists yet.
- [v1.0] CHANGELOG / release notes (#7): **drafted 2026-11-13 in `CHANGELOG.md`** — paste the 1.0 section into the GitHub Release body on release day.
- [v1.1] Split `Thumbnail/ThumbnailStripView.swift` (720 lines, over the 500 guideline) (#8).
- [v1.1] Command-Comma opens nothing — no Settings scene; arguably correct since settings live in the inspector (#9). Decide, don't build by default.
- [v1.1] Add a justification comment to `CancellableGenerator` `@unchecked Sendable` in `Thumbnail/ThumbnailRenderer.swift:16` (pipeline copy has one) (#11).
- [v1.1] Delete the unused `Assets.xcassets/AppIcon.appiconset` — the app icon is now `02_Design/StillsFromVideos-icon.icon` (2026-11-12).
- Set the version above 1.1/1100 in `01_Project/project.yml` before the next release; 1.1 was built with one-off overrides and `main` still says 1.0/1000 (2026-12-06).

- [MKV, from the Wave 5 review, 2026-12-07] Slim the FFmpeg build to Matroska + H.264/AAC + the file protocol (`MediaStack/build.sh` has 519 decoders / 359 demuxers enabled). Runtime options already restrict libmpv and the reader (`66a475f`); this shrinks the remaining attack surface and the download. Do before or with E2 ([review F2](docs/validation/direct-mkv-prod/5.2-review.md)).
- [MKV, review F4] Each reader copies the full index (cap 8 M packets ≈ 350 MB per reader); share one immutable index or lower the cap with a typed refusal.
- [MKV, review F5] A picture over the 16,384 px GL limit leaves the player black and stuck in loading; clamp the surface or fail after repeated render failures.
- [MKV + native, review F9] A tiny typed Interval-seconds value makes export reserve an enormous array; clamp the interval or cap the planned count.
- [MKV, 5.1] The right pane's fps hint shows the nominal rate for MKV ("≈ every 250 frames at 25 fps" on a VFR clip with 30 pictures in 2.94 s); show the average picture rate or drop the frame hint for VFR. Display only.
- [MKV, 5.1] Ranges-mode burn-in preview (`LeftPaneView.burnInTimestamp`) shows the pending seek target's time (00:02.667) while picture and counter show 00:02.633; it agrees once the seek settles. Display only.
- [MKV, 5.1] L (and J/K) only act when the strip or player has keyboard focus.
- [MKV, fix note] `vd=h264,-` / `ad=aac,-` rely on mpv's deprecated trailing `-` (two warn lines per open); revisit on an mpv upgrade. A non-AAC audio track plays silent but `hasAudio` still reports true.

## Inbox
- 2026-12-07 · `run-range-output-check.sh` with the `variable-repeat` manifest fails ("Burned timestamp differs from 00:00.950") on `main` at `5899042`, before Wave 3 (task 3.1 agent run).
- 2026-12-07 · Native, existing in 1.1: after J (reverse play) and then K, the picture shows a later frame than the frame counter, so Q and Copy take a different frame from the one on screen (Wave 2 build 145 vs 140; pre-Wave-2 build 145 vs 135). Evidence: `docs/validation/direct-mkv-prod/2.3/README.md`.
- 2026-12-07 · `run-export-media-acceptance.sh --run --fixtures-only` fails while generating its own ProRes fixture on this Mac ("Encoded sample count 64 != 60"), before any export runs. It fails the same way on the pre-Wave-2 tree (task 2.4 evidence, `build/wave2-evidence/agents/evidence-2.4/`).
- Existing zoom-out redraw slowness: distinguish cache eviction from never-cached frames (see archived performance plan’s July 19 evidence).
