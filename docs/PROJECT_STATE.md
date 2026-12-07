# PROJECT_STATE — ScreenshotFromVideos

*Last updated December 7, 2026 — Waves 1–3 of the direct MKV production plan are complete; Wave 4 is ready.*

## Identity
macOS app that extracts still frames from a video as PNGs — every Nth frame or hand-picked timestamps — with optional timestamp burn-in and chronological filename numbering. Built to feed Claude Code visual context from screen recordings. Also exports JPG / HEIC / WebP.

- **User-facing name:** "Stills From Video" (since 2026-05-27). Internal IDs stay `ScreenshotFromVideos` (bundle `com.lucesumbrarum.ScreenshotFromVideos`, team `FDMSRXXN73`).
- **Design target:** short clips, 30 s–2 min. Longer clips work but the strip renders slower; multi-hour optimization is explicitly out of scope.
- **Packages:** adopt MediaKit + FolderAccessKit · source for MediaKit + ImageIOKit — see `docs/PACKAGE-NOTES.md`.

## Now
- **Phase** — build: the direct MKV production plan is being built (Waves 1–3 done). <!-- Phase changed: 2026-12-07 -->
- **Execution** — [Direct MKV production plan](../IMPLEMENTATION_PLAN.md), 9/13. Scope: H.264 only, and the app becomes arm64 only ([§22](decisions.md)). **Wave 3 complete**: MKV opens, plays, browses, copies and queues in the app with the transport bar (U1), and latency is explained. **Ready:** Wave 4 (4.1, MKV export), waiting for a new request because the user authorized Wave 3 only. **Decision waiting:** which measured 3.2 player fixes to take (TASKS Backlog; `hwdec=no` trades some CPU for ~10× faster seeks). A fresh checkout must run `01_Project/MediaStack/build.sh` before the app builds. **Gates:** E1 (licence review, can start now), E2 (signed arm64 release) and E3 (a real recording).
- **Release verification** — the user passed Interval and Manual exports in the app copied from the notarized 1.1 (1100) disk image. Counts from the installed v1.0 app remain unverified in the [historical checklist](../TASKS.md#v10-release-closeout).
- **Current handoff** — [December 7, Wave 3 complete](sessions/2026-12-07.md#resume).

## Recent
- **2026-12-07** — MKV Wave 3 done: MKV opens, plays, browses, copies and queues in the app, with a transport bar under the picture; Atlas shows picture, outline, counter and clipboard agreeing, including Copy during a held seek. Latency explained: the experiment's slow seeks came from its own host; the app seeks in ~21 ms, and `hwdec=no`, dither and audio-sync fixes are measured but not applied.
- **2026-12-07** — MKV Wave 2 done: exact MKV reader (414 checks), libmpv player surface wired to it (0 wrong keys in 797 presentations), and native playback, strip, export and scene scan behind the shared interfaces with byte-identical output. Cut-short MKVs open with their readable pictures ([§24](decisions.md)). With audio on, libmpv's playback timing drifts; that goes to 3.2.
- **2026-12-07** — MKV Wave 1 done: the arm64 media stack is built into the app (Release keeps library validation; Debug uses an entitlement, [§23](decisions.md)), plus neutral media types and 11 deterministic fixtures.
- **2026-12-07** — The user scoped MKV support to H.264 only and the app to arm64 only. The production plan has 13 tasks in 5 waves.
- **2026-12-07** — Finished the MKV experiment: a small libmpv patch lets the player prove which frame is on screen, and Copy and Save write exactly that frame. All 7 tasks passed.
- **2026-12-07** — MKV Wave 2: the exact FFmpeg frame reader works; libmpv can't prove which frame is on screen, so the experiment needs a route choice.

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
