# PROJECT_STATE — ScreenshotFromVideos

*Last updated December 2, 2026 — scene detection and range export passed integrated acceptance. Version 1.0 was published November 13.*

## Identity
macOS app that extracts still frames from a video as PNGs — every Nth frame or hand-picked timestamps — with optional timestamp burn-in and chronological filename numbering. Built to feed Claude Code visual context from screen recordings. Also exports JPG / HEIC / WebP.

- **User-facing name:** "Stills From Video" (since 2026-05-27). Internal IDs stay `ScreenshotFromVideos` (bundle `com.lucesumbrarum.ScreenshotFromVideos`, team `FDMSRXXN73`).
- **Design target:** short clips, 30 s–2 min. Longer clips work but the strip renders slower; multi-hour optimization is explicitly out of scope.
- **Packages:** adopt MediaKit + FolderAccessKit · source for MediaKit + ImageIOKit — see `docs/PACKAGE-NOTES.md`.

## Now
- **Phase** — release follow-up. The [scene and range export plan](sessions/_archive/2026-12-02_SCENE_AND_RANGE_EXPORT_PLAN.md) passed all nine tasks and E1 on the local feature branch. <!-- Phase changed: 2026-12-02 -->
- **Next** — clean-account smoke test of the published v1.0 DMG and its Interval and Manual exports.
- **Release closeout** — see [v1.0 release tasks](../TASKS.md#v10-release-closeout). The [performance archive](sessions/_archive/2026-11-06_STRIP_PLAYER_PERFORMANCE_PLAN.md) records the prior completed performance work.
- **Blockers:** none for the completed performance and footer work.
- **Remaining for v1.0:** clean-account smoke test with an Interval export and the `stillsfromvideo` portal page in AppWebsites.
- **Done for v1.0** (proposed by `/check ship` 2026-11-09):
  - [ ] A notarized, stapled DMG built from the release commit installs and runs on a clean account *(notarized, stapled, Gatekeeper-accepted 2026-11-13; clean-account install pending)*
  - [ ] Interval and Manual exports write the expected frame count, and failures are reported to the user *(failure reporting + Manual passed 2026-11-12; Interval to confirm in the DMG smoke test)*
  - [x] The appcast has a Sparkle-signed v1.0 item, or v1.0 is explicitly released without auto-update
  - [ ] The About Website link resolves, or is removed for v1.0
  - Everything else → v1.1.
- **Current handoff:** [Resume after Wave 6](sessions/2026-12-02.md#resume-after-wave-6).

## Recent
- **2026-12-02** — [Integrated acceptance](validation/range-export/acceptance/README.md) matched the preview and all 18 exported stills, including manual corrections through a flash and overlapping ranges.
- **2026-12-02** — Detected two scenes, corrected a boundary, and verified all 12 exported frame IDs. Cancel and replacement during a scan passed.
- **2026-12-02** — Verified 39 exported files and corrected the Ranges preview to show the same timestamp as the exported held frame.
- **2026-12-02** — Verified the manual Ranges interface produced the three expected frame IDs. The production hard-cut scanner passed the fixture and recorded-window checks.
- **2026-12-02** — Verified grouped PNG exports on disk and qualified hard-cut detection on numbered clips and a recorded window.

## Backlog (none blocking)
- **Perf tuning ideas:** raise default zoom 1.0 → ~3 for a friendlier first view; re-tune prefetch pads for the grid layout; tune the 256 in-flight decode cap per hardware.
- **Polish queue:** notarized DMG for distribution; optional diagnostic logging.

## Infrastructure
- **Remote:** public GitHub `origin` → https://github.com/Xpycode/ScreenshotFromVideos (`main` tracking).
- **Signing on this Mac:** holds the Developer ID cert `GREGOR MÜLLER (FDMSRXXN73)` and the Sparkle `eH6j…` key — releases run here (notary profile `DiskVerdict`). Local dev builds need ad-hoc signing (`CODE_SIGN_IDENTITY="-"`) — no Apple Development cert here. Bump `CURRENT_PROJECT_VERSION` every release (house scheme: 1.0 → 1000, 1.1 → 1100).
- **Build:** xcodegen drives the `.xcodeproj` from `01_Project/project.yml`; run `cd 01_Project && xcodegen generate` after adding/moving any `.swift` file.

## Detail (read only if needed)
- **Decisions + rationale** → `docs/decisions.md` (§1–§8, plus a 2026-07-18 Condensed Log of three migrated entries).
- **Session-by-session history** → `docs/sessions/_index.md`.
- **Completed performance plan** → [archive](sessions/_archive/2026-11-06_STRIP_PLAYER_PERFORMANCE_PLAN.md); [evidence index](sessions/_archive/2026-11-06_STRIP_PLAYER_PERFORMANCE_EVIDENCE.md).
