# PROJECT_STATE — ScreenshotFromVideos

*Last updated December 7, 2026 — User chose route (a) for the MKV experiment: patch libmpv to report the drawn frame. Tasks 2.3 and 2.4 are ready to dispatch.*

## Identity
macOS app that extracts still frames from a video as PNGs — every Nth frame or hand-picked timestamps — with optional timestamp burn-in and chronological filename numbering. Built to feed Claude Code visual context from screen recordings. Also exports JPG / HEIC / WebP.

- **User-facing name:** "Stills From Video" (since 2026-05-27). Internal IDs stay `ScreenshotFromVideos` (bundle `com.lucesumbrarum.ScreenshotFromVideos`, team `FDMSRXXN73`).
- **Design target:** short clips, 30 s–2 min. Longer clips work but the strip renders slower; multi-hour optimization is explicitly out of scope.
- **Packages:** adopt MediaKit + FolderAccessKit · source for MediaKit + ImageIOKit — see `docs/PACKAGE-NOTES.md`.

## Now
- **Phase** — feasibility experiment for direct MKV support. <!-- Phase changed: 2026-12-06 -->
- **Execution** — [direct MKV feasibility experiment](../IMPLEMENTATION_PLAN.md), 3/7 complete (1.1, 1.2, 2.2), about 2 hours used of the two engineer-day limit. 2.1 showed that unpatched libmpv 0.42 cannot say which frame it presents. The user chose route (a) ([decision §21](decisions.md)). **Next:** 2.3 patches libmpv to return the drawn frame's PTS and id, then 2.4 reruns 2.1 on the patched build. 3.1 follows. Open gates: x86_64 runtime load and a libmpv licence review. The [feature spec](../specs/direct-mkv-support.md) retains the full release criteria.
- **Release verification** — the user passed Interval and Manual exports in the app copied from the notarized 1.1 (1100) disk image. Counts from the installed v1.0 app remain unverified in the [historical checklist](../TASKS.md#v10-release-closeout).
- **Current handoff** — [December 7, after MKV Wave 2](sessions/2026-12-07.md#resume).

## Recent
- **2026-12-07** — MKV Wave 2: the exact FFmpeg frame reader works; libmpv can't prove which frame is on screen, so the experiment needs a route choice.
- **2026-12-06** — Started the MKV experiment: numbered test MKVs and a signed libmpv + FFmpeg library set both pass on Apple silicon. Intel runtime and the licence review remain open.
- **2026-12-06** — Merged the leftover 1.0.1 fixes into main and pushed; tidied old branches and test builds. A fresh test build is open for informal checks.
- **2026-12-05** — The MKV plan defines how to check which picture gets copied and exported while a seek is pending.
- **2026-12-05** — The user accepted the Appearance slider after reviewing dark and pale grey settings. Earlier helper tests verified dragging with the menu open and restoring the saved shade on launch.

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
