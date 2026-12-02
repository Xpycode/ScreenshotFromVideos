# PROJECT_STATE — ScreenshotFromVideos

*Last updated December 2, 2026 — grouped still export verified and hard-cut detection qualified. Version 1.0 was published November 13.*

## Identity
macOS app that extracts still frames from a video as PNGs — every Nth frame or hand-picked timestamps — with optional timestamp burn-in and chronological filename numbering. Built to feed Claude Code visual context from screen recordings. Also exports JPG / HEIC / WebP.

- **User-facing name:** "Stills From Video" (since 2026-05-27). Internal IDs stay `ScreenshotFromVideos` (bundle `com.lucesumbrarum.ScreenshotFromVideos`, team `FDMSRXXN73`).
- **Design target:** short clips, 30 s–2 min. Longer clips work but the strip renders slower; multi-hour optimization is explicitly out of scope.
- **Packages:** adopt MediaKit + FolderAccessKit · source for MediaKit + ImageIOKit — see `docs/PACKAGE-NOTES.md`.

## Now
- **Phase** — implementing [scene detection and range export](../specs/scene-and-range-export.md). <!-- Phase changed: 2026-12-02 -->
- **Execution** — the [implementation plan](../IMPLEMENTATION_PLAN.md) has 4 of 9 tasks complete on `feature/range-export`. Wave 3 is ready for the manual Ranges interface (3.1) and production scene scan (3.2). The visible 3.1 export needs a helper slot. The Detect scenes controls (5.1) and product acceptance (E1) remain open.
- **Release closeout** — see [v1.0 release tasks](../TASKS.md#v10-release-closeout). The [performance archive](sessions/_archive/2026-11-06_STRIP_PLAYER_PERFORMANCE_PLAN.md) records the prior completed performance work.
- **Blockers:** none for the completed performance and footer work.
- **Remaining for v1.0:** clean-account smoke test with an Interval export and the `stillsfromvideo` portal page in AppWebsites.
- **Done for v1.0** (proposed by `/check ship` 2026-11-09):
  - [ ] A notarized, stapled DMG built from the release commit installs and runs on a clean account *(notarized, stapled, Gatekeeper-accepted 2026-11-13; clean-account install pending)*
  - [ ] Interval and Manual exports write the expected frame count, and failures are reported to the user *(failure reporting + Manual passed 2026-11-12; Interval to confirm in the DMG smoke test)*
  - [x] The appcast has a Sparkle-signed v1.0 item, or v1.0 is explicitly released without auto-update
  - [ ] The About Website link resolves, or is removed for v1.0
  - Everything else → v1.1.
- **Current handoff:** [Resume after Wave 1](sessions/2026-12-02.md#resume-after-wave-1).

## Recent
- **2026-12-02** — Verified grouped PNG exports on disk and qualified hard-cut detection on numbered clips and a recorded window.
- **2026-12-02** — Verified source frame identity against five numbered videos and verified repeat exports allocate fresh scene folders.
- **2026-12-02** — Approved the scene and range export spec and planned the work. Each selected scene will export its own folder of stills. A review then tightened the plan: export is tested without the interface first, and cut detection is built into the app.
- **2026-11-13** — Released Stills From Video 1.0: notarized DMG on GitHub and a signed update feed. Switched the app to the update-signing key this Mac holds so it could ship from here.
- **2026-11-12/13** — Ship check: no code blockers, release steps still to run. Built a fix so failed or missing-folder exports are reported honestly (user-passed), and switched the app icon to an Icon Composer file so the Dock no longer shows it on a grey tile. Both user-passed; first release renumbered 1.0 (build 1000).
- **2026-11-09** — Appearance menu (Match System / Light / Dark) with a full light theme, user-accepted. Found feedback and tips already working; published a shared privacy page the apps' About panels link to, and fixed Magpie's wrong feedback-privacy claim.
- **2026-11-08** — App-citizenship pass: Feedback/Tip/About (AppCitizenshipKit), Help menu (vendored HelpMenu + 9 topics, Command-?), `.app` renamed to "Stills From Video.app" (internal IDs kept). Merged the performance branch into main and pushed. Installed the v3 stacked app icon, scaled to match sibling icons in the Dock (835 px body on a 1024 px canvas), all 10 sizes; build verified.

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
