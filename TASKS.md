# Tasks

## Active plan
**1.0.1 bug fixes and release preparation** — [IMPLEMENTATION_PLAN.md](IMPLEMENTATION_PLAN.md), 8/8 tasks complete. Wave 5 independent integrated review found no unresolved in-scope correctness defects; external acceptance is next. The plan owns task status and evidence. E1–E4 remain open; no release authorized.

## Prior v1.0 release closeout (preserved)
**v1.0 release** (from `/check ship`, 2026-11-09). Done-for-v1.0 criteria live in `docs/PROJECT_STATE.md`.
- [x] **Report export failures (#4)** — implemented 2026-11-09 (`ExtractionPipeline.Outcome` + output-folder pre-check); **user-passed 2026-11-12**: normal export, deleted folder, read-only folder (Manual mode). Partial-failure wording verified by code reading only.
- [ ] **About Website link (#6).** `apps.lucesumbrarum.com/stillsfromvideo` 404s (`apps.json` row `portalPage: false`). Publish the portal page, or drop `websiteURL` for v1.0. Feedback, tips and `/privacy` already work.
- [x] **Notarized DMG (gate 1).** Released 2026-11-13 from `ef9cf50` (tag `v1.0`) on the M1 Max; notarization Accepted, stapled, app passes Gatekeeper.
- [x] **Sparkle-signed appcast item (gate 2).** Signed with `eH6j…` (key switched 2026-11-13); live on `main`.
- [ ] **Artifact smoke test (gate 3).** Install the signed DMG on a clean account/fresh prefs; run Interval and Manual exports and check frame counts.

## Standalone follow-up
- [x] **Timestamp preview/export format mismatch (2026-11-14) — user-accepted.** User screenshot shows frame timecode in the preview and manual list (`HH:MM:SS:FF`). Inspected `/Users/sim/ProgrammingProjects/1-macOS/LLM-UsageStatus/03_Screenshots/Screen Recording 2026-11-14 at 01.07.17_00-00-05-33.png`: filename uses frame timecode, but burned-in text is `00:05.740` (milliseconds). Before the fix, `LeftPaneView.currentTimeString` used `TimestampFormatter.timecode`, whereas `ExtractionPipeline` burned in `TimestampFormatter.string`.
  - Implemented change: use the existing frame-timecode formatter and source nominal frame rate for the exported overlay, matching preview/manual list and `{timecode}` filenames. Preserve the explicit `{seconds}` filename token's millisecond semantics. User authorized this direction on November 14.
  - Validation: Debug build and strict signature verification passed; four headless formatter/filename cases passed (including fractional FPS and hour rollover), plus unchanged millisecond formatting. User confirmed “works” on November 14; accepted timestamp fix. Specific mode/fractional-rate coverage was not enumerated. See [session and artifact](docs/sessions/2026-11-14.md#resume).

Compact footer and native hover tooltips accepted November 6; strict build and all finite user checks passed. See [evidence](docs/validation/window-width-2026-10-29/README.md).

## 1.0.1 findings — plan mapping
Planning requested and completed November 14 using three agents, repository evidence and official web documentation. The linked plan now owns status; these entries preserve the finding-to-task mapping. Wave 1 foundations, Wave 2 boundaries/recovery and Wave 3 job isolation are implemented and validated; all implementation/review tasks are now complete; external gates stay open. Release remains on hold. Evidence: [independent review and probes](docs/validation/release-review-2026-11-14/README.md).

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

## Inbox
- Existing zoom-out redraw slowness: distinguish cache eviction from never-cached frames (see archived performance plan’s July 19 evidence).
