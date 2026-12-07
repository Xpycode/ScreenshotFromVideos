# PROJECT_STATE — ScreenshotFromVideos

*Last updated December 7, 2026 — Wave 5 of the direct MKV production plan ran; acceptance waits on three by-hand checks (U2).*

## Identity
macOS app that extracts still frames from a video as PNGs — every Nth frame or hand-picked timestamps — with optional timestamp burn-in and chronological filename numbering. Built to feed Claude Code visual context from screen recordings. Also exports JPG / HEIC / WebP.

- **User-facing name:** "Stills From Video" (since 2026-05-27). Internal IDs stay `ScreenshotFromVideos` (bundle `com.lucesumbrarum.ScreenshotFromVideos`, team `FDMSRXXN73`).
- **Design target:** short clips, 30 s–2 min. Longer clips work but the strip renders slower; multi-hour optimization is explicitly out of scope.
- **Packages:** adopt MediaKit + FolderAccessKit · source for MediaKit + ImageIOKit — see `docs/PACKAGE-NOTES.md`.

## Now
- **Phase** — build: the direct MKV production plan is in acceptance (Waves 1–5 run). <!-- Phase changed: 2026-12-07 -->
- **Execution** — [Direct MKV production plan](../IMPLEMENTATION_PLAN.md), 12/14. Scope: H.264 only, and the app becomes arm64 only ([§22](decisions.md)). **Wave 5 run:** 5.2 review done and its findings fixed; 5.1 acceptance passed everything Atlas can do and **awaits U2** (a real Finder drag, sound by ear, offline), done by the user on the Release candidate named in the handoff. Nothing is ready for `/execute` until then. A fresh checkout must run `01_Project/MediaStack/build.sh` before the app builds. **Gates:** U2, E2 (signed arm64 release) and E3 (a real recording). E1 (licence review) is done ([§25](decisions.md)); before E2, push the AppCitizenshipKit 0.1.3 tag and point `project.yml` back at its GitHub URL.
- **Release verification** — the user passed Interval and Manual exports in the app copied from the notarized 1.1 (1100) disk image. Counts from the installed v1.0 app remain unverified in the [historical checklist](../TASKS.md#v10-release-closeout).
- **Current handoff** — [December 7, Wave 5 run](sessions/2026-12-07.md#resume).

## Recent
- **2026-12-07** — E1 licence review done: libmpv has no GPL-only code (385 files), FFmpeg is LGPL, relinking tested. The app now has an Acknowledgements page linked from About (AppCitizenshipKit 0.1.3), and each release carries a media source archive ([§25](decisions.md)).
- **2026-12-07** — MKV Wave 5: the acceptance run found no new failures, and the independent review found no blockers; its two should-fix items (the player and export could pick different tracks in odd files; the media libraries accept too many formats) and four nits are fixed. Three checks need the user by hand.
- **2026-12-07** — MKV Wave 4 done: MKV exports Manual, Interval and Scenes & Ranges with the exact frames, checked from the files on disk and in the app; the player now uses software decoding (seeks ~2 ms) and keeps correct pace with audio and after speed changes.
- **2026-12-07** — MKV Wave 3 done: MKV opens, plays, browses, copies and queues in the app, with a transport bar under the picture; Atlas shows picture, outline, counter and clipboard agreeing, including Copy during a held seek. Latency explained: the experiment's slow seeks came from its own host; the app seeks in ~21 ms, and `hwdec=no`, dither and audio-sync fixes are measured but not applied.
- **2026-12-07** — MKV Wave 2 done: exact MKV reader (414 checks), libmpv player surface wired to it (0 wrong keys in 797 presentations), and native playback, strip, export and scene scan behind the shared interfaces with byte-identical output. Cut-short MKVs open with their readable pictures ([§24](decisions.md)). With audio on, libmpv's playback timing drifts; that goes to 3.2.
- **2026-12-07** — MKV Wave 1 done: the arm64 media stack is built into the app (Release keeps library validation; Debug uses an entitlement, [§23](decisions.md)), plus neutral media types and 11 deterministic fixtures.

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
