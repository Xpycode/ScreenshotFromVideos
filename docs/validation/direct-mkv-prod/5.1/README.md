# Task 5.1: integrated acceptance run (direct MKV)

December 7, 2026, M1 Max, merged `main` at `f7f2acf` (Waves 1–4). Builds went into this task's own DerivedData. Visual
checks ran only in the hidden Atlas helper. Nothing ran on the person's desktop, and no source, script or plan was edited.
Raw logs are in `build/wave5-evidence/5.1/` (Git-ignored). The small evidence files sit next to this README, and
[`atlas-transcripts.txt`](atlas-transcripts.txt) holds every Atlas driver's output.

## Builds

| Build | Command (from the repo root) | Result |
|---|---|---|
| Debug, ad hoc | `xcodebuild -project 01_Project/ScreenshotFromVideos.xcodeproj -scheme ScreenshotFromVideos -configuration Debug -derivedDataPath build/dd-wave5-debug CODE_SIGN_IDENTITY="-" build` | exit 0. The 5 known warning lines (HelpMenu `init(urlSession:)`, the `[weak self]` capture at `ExtractionViewModel.swift:945`). Nothing new |
| Release, ad hoc | same, `-configuration Release -derivedDataPath build/dd-wave5-release` | Builds with exit 0 and the same 5 warning lines, **but will not launch**: hardened runtime plus library validation refuses the ad-hoc `Sparkle.framework` ("mapping process and mapped file (non-platform) have different Team IDs", DYLD "Library missing", crash report in the helper at 12:59:27). Expected for an ad-hoc Release; not a product defect |
| Release, Developer ID | same folder, `CODE_SIGN_STYLE=Manual "CODE_SIGN_IDENTITY=Developer ID Application" DEVELOPMENT_TEAM=FDMSRXXN73 PROVISIONING_PROFILE_SPECIFIER=` (the 1.1 recipe, not notarized) | exit 0, no new warnings. `codesign --verify --deep --strict` passes, flags `runtime`, Team ID FDMSRXXN73 on the app and on `libmpv.2.dylib`. This is the build used for the Release checks |

`lipo -archs` reports `arm64` for the Debug and Release executables and for all 12 media-stack dylibs.
`Sparkle.framework` is `x86_64 arm64` (prebuilt universal, as 1.1 recorded).

## Headless runners

`bash` on every `scripts/tests/run-*.sh` except `run-mkv-latency.sh` (about 25 minutes) and `run-range-export-benchmark.sh`.
The MKV runners got the fixture run `build/mkv-fixtures/run-20261207-092436-1`, and `run-export-media-acceptance.sh` got
`--run --fixtures-only` (as in Wave 4). Exit codes are in `build/wave5-evidence/5.1/suite/exit-codes.txt`.

- **Exit 0 (20 runners):** extraction-pipeline, filename-containment, frame-source, indexed-clip-view-model (72 checks),
  media-selection, mkv-export-acceptance (`SUMMARY checks=127 failures=0`), mkv-playback (870 presentations audited,
  **0 wrong keys**, 111 shots, pacing gates included), mkv-reader (`checks=414 failures=0`), range-export, range-index,
  range-view-model, release-preparation, scene-detection-probe, scene-folder, scene-scan, seek-coalescer,
  strip-selection, thumbnail-renderer-retry, thumbnail-viewport, time-list-generator, timestamp-formatter.
- **Known, not regressions:** `run-export-media-acceptance.sh` exits 1 with `FAIL: Encoded sample count 64 != 60`
  while making its own ProRes fixture (unchanged since before Wave 2, TASKS inbox). `run-range-output-check.sh` with
  no arguments exits 2 and prints its usage. It needs a manifest and a GUI export folder.
- **Pacing gates** (`run-mkv-playback-tests.sh`, case `pacing`): B 1× #1→#2 1,999 ms (want 2,000 ±200); B 0.5× #0→#1
  1,009 ms (want 1,000); F28 0.5× #0→#1 2,009 ms (want 2,000).
- **Fixtures:** SHA-256 of all 13 files in `Prüfung clips` is the same before and after the run and equals `manifest.json`
  (`fixture-sha256-before.txt` / `-after.txt`).

## Acceptance criteria

### 1. Picker, Open Video and Finder drop open an original MKV from a path with spaces and non-ASCII characters, offline … — PASS, except the real Finder drag (NOT VERIFIED)

- **Real picker, Release build (Developer ID):** Command-O opened the native "Choose Videos" panel. Clicking
  `atlas` › `sfv-5.1` › `Prøve klip` › `28 frames – 1 fps.mkv` and then Open loaded the clip: 00:28.000, frame 0, the
  purple F28 picture ([`release-picker-nonascii-F28.png`](release-picker-nonascii-F28.png)). Clicking enabled Open
  here, unlike v1.0's keyboard-selection case. Atlas could not drive the panel's Go to Folder sheet: every input was
  refused while it was open, so the app was quit with `atlas close` and the clicks repeated.
- **Finder drop:** Atlas cannot start a file drag, so a real Finder drop is **NOT VERIFIED**. The Debug drop route
  (`STILLS_TEST_DROP`, which uses the same type rule as `.videoDropTarget`) loaded
  `~/sfv-5.1/Prøve klip/Fixture B – offset tracks.mkv` (00:00.500 / 00:04.000, frame 0).
- **Only that file is read:** `lsof -p` on the Release process (run as the helper user) while F28 played showed two
  read descriptors on `…/Prøve klip/28 frames – 1 fps.mkv` and no other media file. The other regular files were the
  executable, Sparkle, system files and the Metal shader cache. All 12 media libraries loaded from the app bundle's
  `Contents/Frameworks`. The Debug process on fixture B was the same, with 3 descriptors on the B file only.
  `fs_usage` needs root and was not used. Headless, the playback runner's `isolation-fifo-dir` / `isolation-sidecar-dir`
  cases pass (a FIFO and sidecar files next to the clip are not opened).
- **No staging copy:** after the session, the app's cache folders held 452 KB + 124 KB, all Metal shader cache
  (`functions*.data`, `archiveUsage.db`). No new file in the user temp folder. Limit: the fixtures are only 3–14 KB,
  so a copy would also be small. The method is that the only new files are named shader caches and `lsof` shows the
  original path open.
- **Checksums:** every helper copy, the two non-ASCII copies included, has the same SHA-256 after opening, playback,
  Copy and export as before.
- **Offline:** the Mac could not be taken offline. `lsof -n -a -i -p <pid>` found no sockets during F28 playback or at
  the end of the Release session, and none for the Debug process on fixture B. `nettop -p` listed no flows. Sparkle's
  `SULastCheckTime` was unchanged in the helper's defaults (no update check). libmpv's demuxer is limited to
  `protocol_whitelist=file` (`MKVPlaybackOptions.swift`).
- **Plays and seeks before the full index finishes:** not observable in the GUI, because a 30-picture fixture indexes
  in milliseconds. Covered headlessly: the playback runner's `B-index-late` case and the view-model runner's gated
  index (both exit 0).

### 2. 28-frame 1 fps MKV: Interval every 10 s → 0, 10, 20; Manual first + last → 0, 27; never 28 — PASS

- **GUI, Release build, file opened by the picker from `Prøve klip`:** Interval, Seconds, 10. The footer said
  "≈ every 10 frames at 1 fps", "3 frames will be exported", then "Done — wrote 3 PNGs". Files on disk, read by
  `marker-verifier`, were track 4, ordinals **0, 10, 20**, 320×240.
- Manual: Home, Q, End (lands on frame 27, never 28), Q. The queue was "frame 0 · 00:00.000" and "frame 27 · 00:27.000",
  with "2 frames will be exported". It was exported as **PNG, JPG and HEIC**, giving ordinals **0, 27** in each format,
  320×240. WebP went through the app's encoder at the Wave 4 merge ([wave4](../wave4/README.md)).
- Headless: `run-mkv-export-acceptance.sh`, 127 checks, 0 failures (also covers every 10 frames and the duplicate queue).

### 3. VFR clip (long hold, B-frames): rapid seeks both ways, pause, step, Command-click, capture during a pending seek, Copy while paused — PASS

Debug build, Fixture A. Each step reads the picture's own marker from a full-resolution capture, the strip outline
(`MKVInAppAtlasJudge`), every text, and the helper's pasteboard (through `pbsave`).

- **3.1 driver rerun on the merged build** (`MKVInAppTests-atlas.sh` with only the helper folder and title-bar point
  changed): **driver failures=0**. Home, Right ×12 to the hold, Q, H-held pending seek, release, Command-click, bar
  step ±1, scrub into the hold, and play to the end all passed. Picture, outline, counter and transport agreed at every
  step. The clipboard read #12, **#12 during the pending seek**, #13, #29 (320×240), and the native MP4 gave track 3 #1.
- **Added in 5.1:**
  - A key burst `→×8 ←×5 →×3 ←×1` landed on frame 5.
  - End, then `←×3 →` landed on 27, and Copy gave #27.
  - `←×15` back across the 2 s hold landed on #12 (00:00.400), and `→` gave #13 (00:02.400).
  - Play, then pause: the picture paused on #12 inside the hold. Counter, outline and picture agreed, and Copy gave #12.
  - Pending seek: at #20, H held the picture, and → requested #21. The picture and counter stayed on #20. **Q queued
    "frame 20 · 00:02.633"** (the presented picture), and Copy during the pending seek gave **#20**. On release the
    player showed #21 ([`q-during-pending-seek-held-20.png`](q-during-pending-seek-held-20.png)).
  - Command-click on the next cell queued "frame 22 · 00:02.700" and left the playhead on #21. Q at End and Q at Home
    were added after it.
- **Queued export:** the queue was 0, 20, 22, 29 ("4 frames will be exported"). After "Done — wrote 4 PNGs", the files
  read as ordinals **0, 20, 22, 29**, 320×240.
- During the held seek the outline judge reported "none fully visible" twice (R07/R08). The strip scrolls toward the
  pending target (#21, next row), leaving the outlined #20 cell partly cut off at the top. Visually the outlined cell
  is still #20, and its bar position matches the picture. This is a limit of the judge, not a disagreement.

### 4. Offset clip (pictures at 0.5, 1 and 3 s, end 4 s): every second → 1, 1, 2 with distinct names; every 2nd frame → 0, 2 — PASS (headless)

`run-mkv-export-acceptance.sh`, 127 checks, 0 failures: B every 1 s gives ordinals 1, 1, 2 with distinct names (with the
`{frame}` pattern and the default pattern), preview 3. Every 2nd frame gives 0, 2, preview 2. Nothing is written for the
leading gap or the endpoint. This was not repeated in the GUI.

### 5. Cover art, two video tracks and audio: the same picture track everywhere; audio aligned after seeking; a silent MKV works — PASS for picture track, silent and pacing; sound NOT VERIFIED

- **Track:** fixture B's picture track is the same everywhere. Headless: the reader, the playback runner (`B-audio`,
  mpv `vid` mapped to the FFmpeg stream) and export (track 3 markers) all use it. In the GUI, B's MP4 Copy gave track 3.
- **Audio after a seek (GUI, Debug, B opened via the drop route from `Prøve klip`):**
  - Scrubbing the slider to 0.8 s left frame 0 on screen. After Play, the counter went #1 → #2 in **1,850 ms**, against
    2,000 ms of PTS distance; the poll's resolution is about 200 ms per side. Before 4.2 this was about 455 ms.
  - A rate change with L right after #1 brought #2 1,183 ms after the key: 2× pacing from the presented picture.
  - Each run showed a fresh `coreaudiod` audio-output assertion (`BuiltInSpeakerDevice`, age 00:00:00) next to Atlas's
    mute context, so the process was producing audio output.
  - Limit: sound through Core Audio cannot be heard or captured in the helper, so audio cue alignment is **NOT
    VERIFIED** beyond the picture-side pacing. The headless pacing gates above use `ao=null`.
- **Silent MKV:** opened by Command-O. Picture marker track 7 #0. Space, then Space after about 0.8 s, paused on frame
  49 (00:01.960), and the picture marker read #49. Cancellation export (below) also ran on it.

### 6. Oriented H.264 with display size and colour patches: thumbnail, Copy and four export formats have the expected size, orientation and colours — PASS

- **GUI Copy, Debug:** Copy on the oriented fixture produced a 320×240 upright image with marker track 6 #0. All 8
  patches are within the manifest tolerance (`marker-verifier patches-expect`: largest Δ3.1 of 16).
- Exports in PNG, JPG, HEIC and WebP: headless `patches-expect` 64 rows, exit 0 (`run-mkv-export-acceptance.sh`).
  Thumbnail orientation: the strip cells in the alternation run show the upright picture. There is no separate pixel
  check for it.

### 7. 20-frame MKV cut at 10: scenes 0, 4, 8 / 10, 14, 18; range 12–18 step 3 → 12, 15, 18; four formats keep their options — PASS (headless plus earlier GUI)

Headless rerun: `run-mkv-export-acceptance.sh`, 127/0. Scenes give 0, 4, 8 / 10, 14, 18. The range gives 12, 15, 18 in
PNG, JPG, HEIC and WebP, and overlay and numbering names are checked. GUI: the Wave 4 merge evidence on the same code
(Scenes & Ranges detected 2 scenes and wrote 0, 4, 8 / 10, 14, 18 with the real WebP encoder,
[wave4](../wave4/README.md)) still applies. It was not repeated here.

### 8. Corrupt, audio-only, HEVC, or an active seek, scan or export: named failure, the next clip opens, stale callbacks can't reach the new clip; completed files survive cancellation and counts are real — PASS (stale-callback proof headless)

- **GUI, Debug build** (driver run plus a second Command-O sequence):
  - "Couldn’t open “HEVC.mkv”: Video encoded as HEVC isn't supported yet."
  - "Couldn’t open “AudioOnly.mkv”: The file contains only audio."
  - "Couldn’t open “CorruptHeader.mkv”: The file can't be read: it isn't a readable Matroska file"
  - The cut-short file opened at 00:00.840 with its notice.
  - The next clip opened after every failure: A after the corrupt header, numbered.mp4 after the audio-only file, and
    Oriented after HEVC.
- **Alternation** (Command-O through 12 inputs, plus the driver's MKV↔MP4 switch with play and Copy pending):
  F28 (non-ASCII path) → B.mp4 → A.mkv → numbered.mp4 → Silent.mkv → B.mp4 → corrupt → A.mkv → audio-only →
  numbered.mp4 → HEVC → Oriented → F28. Each MKV showed its own #0 picture marker, and each MP4 loaded with "0 captured"
  and a clean counter.
- **Cancellation in the GUI:** Silent, Interval every 1 frame, HEIC: "50 frames will be exported". Export was pressed,
  then Cancel at once. The status read **"Cancelled — 14 of 50 written; completed files remain on disk"**
  ([`cancel-silent-heic.png`](cancel-silent-heic.png)). The disk held exactly 14 HEICs, ordinals 0–13, 320×240.
- Stale callbacks (late open, index, progress, player failure, Copy, export from the previous clip) are proven
  headlessly: `run-indexed-clip-view-model-tests.sh` (72 checks) and the `SILENT-stale` case of the export runner. The
  GUI cannot hold one in flight across a switch, as 3.1 also found.
- Partial write failures were not forced on MKV, here or in 4.1. They use the unchanged 2.4 `Outcome` accounting.

### 9. Native MOV/MP4 regression: every existing runner passes, and the release fixtures export the same counts as 1.1 — PASS (with the two known runner exceptions)

- Runners: see above. Every pre-MKV runner exits 0 except the two known, unchanged exceptions.
- **1.1 counts:** the reference is the 28-frame, 1 fps numbered MP4 from
  [`v1.0-dmg-smoke/tagged-source`](../../v1.0-dmg-smoke/README.md): Interval 10 s → 3 (0, 10, 20), Manual 0 and 27 → 2.
  PROJECT_STATE records that the user passed Interval and Manual from the notarized 1.1 copy. This build is the
  **Release (Developer ID) build**, with the MP4 opened by the real picker:
  - Interval 10 s predicted 3 and wrote 3 PNG + 3 WebP.
  - Manual Home/Q, End (frame 27)/Q predicted 2 and wrote 2 PNG + 2 WebP.
  - `swift scripts/tests/LegacyOutputCheck.swift <folder>` gives PASS for all four (PNG and WebP, pixel IDs
    [0, 10, 20] and [0, 27], 192×128).
  - The five PNGs are **byte-identical** to the v1.0 reference files of the same names.

## Plan notes for 5.1 (observations, not fixes)

- **`RightPaneView` fps hint (MKV):** on Fixture A (VFR, 30 pictures in 2.94 s), Interval Seconds 10 shows
  **"≈ every 250 frames at 25 fps"**, and Frames 60 shows "≈ every 2.40s at 25 fps"
  ([`fps-hint-fixtureA.png`](fps-hint-fixtureA.png)). The clip has 30 pictures, and its every-frame strip and export use the
  real index, so the hint misleads on VFR MKV. On F28 (true 1 fps) it reads correctly ("≈ every 10 frames at 1 fps").
  Display only; export counts and the footer prediction are right.
- **`LeftPaneView.burnInTimestamp` in Ranges mode:** with burn-in on, at a held pending seek (picture and counter on
  #20 at 00:02.633, #21 requested), the overlay preview shows **00:02.667**, the pending target, while the transport,
  counter and picture show 00:02.633 ([`ranges-burnin-pending-seek.png`](ranges-burnin-pending-seek.png)). It agrees
  again once the seek settles, and in the 2 s hold (#12 shows 00:00.400). Display only. A normal user sees it only
  briefly during a slow seek; the H hold is a Debug hook.
- **Rate change (L) and the transport button:** sampled the bar's Play/Pause button name every 170–200 ms around three
  L presses during MKV playback: always "Pause", no flicker seen. The 4.2 `.rate(0)` window is shorter than the
  sampling, so a single-frame flicker can't be ruled out this way.
- L needs keyboard focus in the strip (or the player). A press after only accessibility clicks on the bar did nothing.
  This is a focus matter, not new in 5.1.

## Not covered or not verified

- A real Finder drag-and-drop: Atlas can't start a file drag. The drop routing was exercised on Debug only.
- Sound output and audio cue alignment by ear (helper is muted; picture pacing and the Core Audio output assertion only).
- First picture and seeking before the full index completes, in the GUI (tiny fixtures). Headless only.
- Offline with the network actually disabled. Shown only as no sockets, no Sparkle check and `protocol_whitelist=file`.
- `fs_usage` (needs root). `lsof` snapshots were used instead.
- The ad-hoc Release build can't launch with library validation on, so the Release checks used a Developer ID signed,
  non-notarized build of the same tree. The installed, notarized DMG is E2's job.
- `run-mkv-latency.sh` and the range-export benchmark were not rerun.
- Stale callbacks crossing a clip switch in the GUI (headless only), and forced partial write failures on MKV.

## Cleanup

- Both app instances were closed with `atlas close`. The two `atlas environment` plans (fixture copies and `pbsave`)
  were rolled back with `atlas cleanup --apply` (`state: complete`), and `~/sfv-5.1` and `.local/bin/pbsave` are gone.
- The helper's `com.lucesumbrarum.ScreenshotFromVideos` defaults were exported before the run and restored afterwards
  (identical `plutil -p` output).
- Left in the helper: the crash report from the ad-hoc Release launch attempt (`~/Library/Logs/DiagnosticReports/Stills
  From Video-2026-12-07-125927.ips`) and the app's Metal shader cache. The pre-existing "Problem Report for Stills From
  Video" window, Magpie and TextEdit belong to others and were left alone.
