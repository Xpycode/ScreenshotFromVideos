# PROJECT_STATE — ScreenshotFromVideos

*Last updated: 2026-11-14 — Wave 1 validated and independently reviewed; 3/8 plan tasks complete; hold 1.0.1.*

## Identity
macOS app that extracts still frames from a video as PNGs — every Nth frame or hand-picked timestamps — with optional timestamp burn-in and chronological filename numbering. Built to feed Claude Code visual context from screen recordings. Also exports JPG / HEIC / WebP.

- **User-facing name:** "Stills From Video" (since 2026-05-27). Internal IDs stay `ScreenshotFromVideos` (bundle `com.lucesumbrarum.ScreenshotFromVideos`, team `FDMSRXXN73`).
- **Design target:** short clips, 30 s–2 min. Longer clips work but the strip renders slower; multi-hour optimization is explicitly out of scope.
- **Packages:** adopt MediaKit + FolderAccessKit · source for MediaKit + ImageIOKit — see `docs/PACKAGE-NOTES.md`.

## Now
- **Phase:** implementation — 1.0.1 fixes after published v1.0. <!-- Phase changed: 2026-11-14 -->
- **Focus:** Wave 2 endpoint handling and ordered decode recovery are ready; Wave 1 foundations validated.
- **Plan:** [1.0.1 fixes](../IMPLEMENTATION_PLAN.md), 3/8 tasks across five waves; external gates E1–E4 open. Prior v1.0 closeout remains in `TASKS.md`; performance plan remains archived.
- **Blockers:** original 9/12 export failure and endpoint defect remain; low-FPS formatter fix passes headless checks, real-media acceptance remains open. See [release review](validation/release-review-2026-11-14/README.md).
- **Next:** execute Wave 2 (2.1 endpoint boundaries, 2.2 ordered decode/retry) when requested. Product/real-media acceptance, clean-account artifact smoke, website and publication checks stay open.
- **Done for v1.0** (proposed by `/check ship` 2026-11-09):
  - [ ] A notarized, stapled DMG built from the release commit installs and runs on a clean account *(notarized, stapled, Gatekeeper-accepted 2026-11-13; clean-account install pending)*
  - [ ] Interval and Manual exports write the expected frame count, and failures are reported to the user *(failure reporting + Manual passed 2026-11-12; Interval to confirm in the DMG smoke test)*
  - [x] The appcast has a Sparkle-signed v1.0 item, or v1.0 is explicitly released without auto-update
  - [ ] The About Website link resolves, or is removed for v1.0
  - Everything else → v1.1.
- **Execution:** [plan](../IMPLEMENTATION_PLAN.md), Wave 2 tasks 2.1–2.2 dependency-ready; selected Wave 1 scope complete, awaiting next execution request. E1–E4 remain open.
- **Current handoff:** [2026-11-14 Wave 1 Resume](sessions/2026-11-14.md#wave-1-resume).

## Recent
- **2026-11-14 Wave 1** — Safe low-FPS formatting, filename containment and release safeguards passed focused tests and independent review. No full app build or release; Wave 2 ready.
- **2026-11-14 planning** — Three agents prepared the eight-task plan; three fresh reviewers then checked it. Repaired timing-identity, cancellation-delivery and fixture gaps; corrected an inaccurate saved evidence summary. See [plan review](validation/plan-review-2026-11-14.md). No implementation/build/test/release performed.
- **2026-11-14** — Fixed exported burn-in to use preview frame timecode. Debug build, signing verification and formatter checks passed; user accepted the fix. Two existing app instances preserved because busy-state inspection timed out. Decode failures remain a separate Inbox item.
- **2026-11-13** — Released Stills From Video 1.0: notarized DMG on GitHub and a signed update feed. Switched the app to the update-signing key this Mac holds so it could ship from here.
- **2026-11-12/13** — Ship check: no code blockers, release steps still to run. Built a fix so failed or missing-folder exports are reported honestly (user-passed), and switched the app icon to an Icon Composer file so the Dock no longer shows it on a grey tile. Both user-passed; first release renumbered 1.0 (build 1000).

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
