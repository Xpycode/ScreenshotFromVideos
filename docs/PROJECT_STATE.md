# PROJECT_STATE — ScreenshotFromVideos

*Last updated December 3, 2026 — the user accepted the Manual frame selector. Next-release planning is the focus.*

## Identity
macOS app that extracts still frames from a video as PNGs — every Nth frame or hand-picked timestamps — with optional timestamp burn-in and chronological filename numbering. Built to feed Claude Code visual context from screen recordings. Also exports JPG / HEIC / WebP.

- **User-facing name:** "Stills From Video" (since 2026-05-27). Internal IDs stay `ScreenshotFromVideos` (bundle `com.lucesumbrarum.ScreenshotFromVideos`, team `FDMSRXXN73`).
- **Design target:** short clips, 30 s–2 min. Longer clips work but the strip renders slower; multi-hour optimization is explicitly out of scope.
- **Packages:** adopt MediaKit + FolderAccessKit · source for MediaKit + ImageIOKit — see `docs/PACKAGE-NOTES.md`.

## Now
- **Phase** — next-release planning. <!-- Phase changed: 2026-12-03 -->
- **Next** — consider CropBatch-style drag input for manual frame values. [Backlog](../TASKS.md#backlog)
- **Release verification** — run the Interval and Manual export checks on the next signed installer. Counts from the installed v1.0 app remain unverified in the [historical checklist](../TASKS.md#v10-release-closeout).
- **Current handoff** — [Resume for the next release](sessions/2026-12-03.md#resume-for-the-next-release).

## Recent
- **2026-12-03** — The user passed the original Manual selector gesture, completing [scene discovery and navigation acceptance](sessions/_archive/2026-12-03_SCENE_DISCOVERY_PLAN.md).
- **2026-12-03** — Scene detection is the first action under Scenes & Ranges. The final test build tracked the displayed frame in both modes and exported all six expected stills. [Evidence](validation/scene-discovery/README.md)
- **2026-12-03** — The published app installed in AppAtlas and its Website link resolved. The v1.0 source exported all five expected frames. The installed app’s counts are recorded as unverified.
- **2026-12-02** — [Integrated acceptance](validation/range-export/acceptance/README.md) matched the preview and all 18 exported stills, including manual corrections through a flash and overlapping ranges.
- **2026-12-02** — Detected two scenes, corrected a boundary, and verified all 12 exported frame IDs. Cancel and replacement during a scan passed.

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
