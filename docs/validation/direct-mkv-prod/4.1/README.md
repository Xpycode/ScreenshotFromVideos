# Task 4.1 evidence: Manual, Interval and Scenes & Ranges export for MKV

Headless only (no app launch, no Atlas, no desktop control). Fixture run:
`build/mkv-fixtures/run-20261207-092436-1` (1.3 manifest and `bin/marker-verifier`).

## Command

```bash
bash scripts/tests/run-mkv-export-acceptance.sh build/mkv-fixtures/run-20261207-092436-1 build/4.1-evidence
```

Exit 0, `SUMMARY checks=127 failures=0`. The runner compiles the production `ExtractionViewModel`,
the real `MKVBackend` (FFmpeg reader, libmpv player) and the real pipelines, drives them over the
fixtures, then judges every exported file with the fixture's own `marker-verifier`:

- `expect`: 54 files read as the expected track and ordinal and the expected width and height (exit 0).
- `reject`: the same 54 files claimed as ordinal+1 are rejected (negative control, exit 0).
- `patches-expect`: 64 colour-patch checks on the oriented fixture in PNG, JPG, HEIC and WebP (exit 0).

## What was verified from the files on disk

| Case | Result on disk |
|---|---|
| 28-frame 1 fps, Interval every 10 s | ordinals 0, 10, 20; preview 3. Every 10 frames: the same. Frame 28 never produced |
| 28-frame, Manual last+first+duplicate | queue `[0, 27]`; files 0 and 27 |
| Offset clip B, every 1 s | ordinals 1, 1, 2; names distinct with `{frame}` pattern and with the default pattern; preview 3 |
| B every 2nd frame | 0, 2; preview 2. Nothing for the leading gap or the endpoint |
| B, overlay on, numbering off | names `00-01.000`, `00-02.000`, `00-03.000` (source-relative sample times) |
| Cut at 10: Detect scenes, both selected, every 4th | `Scene 001` 0, 4, 8; `Scene 002` 10, 14, 18; preview 6 |
| Cut at 10: range marked from the presented pictures 12 to 18, step 3 | 12, 15, 18 in PNG, JPG, HEIC and WebP; preview 3 |
| Oriented/colour fixture, Manual first and last, four formats | 320x240, upright, marker read, 8 patches within the manifest tolerance each |
| Fixture A every 0.5 s (2 s hold on ordinal 12) | held picture repeats; every file distinct; prediction equals files |
| Cancel mid-export (Silent, 50 pictures, WebP) | stopped after the first completed files; files on disk equal `lastExportedURLs`; status "Cancelled — N of 50 written; completed files remain on disk"; files are ordinals 0..N-1 |
| Export running, another clip opened | no stale status, no stale files in the new clip's state |
| Source files | SHA-256 unchanged for every fixture |

WebP: the app's encoder (SDWebImageWebPCoder) needs the app target, so this runner substitutes
`scripts/tests/MKVExportWebPEncoder.swift` (sRGB conversion, then Homebrew `cwebp`). The real
encoder's pixels are therefore not exercised here; the app target builds with it unchanged.

## Backpressure

All exit 0 (logs under `build/4.1-evidence/suite/`, not committed): extraction-pipeline, filename-containment,
frame-source, indexed-clip-view-model (72 checks), media-selection, mkv-playback (0 wrong keys), mkv-reader
(414 checks), range-export, range-index, range-view-model, release-preparation, scene-detection-probe,
scene-folder, scene-scan, seek-coalescer, strip-selection, thumbnail-renderer-retry, thumbnail-viewport,
time-list-generator, timestamp-formatter.

Native output unchanged, compared with the main checkout (base `605aa2c`):
- `run-export-media-acceptance.sh --run --fixtures-only`: exit 1 on both with the same single failure
  (`Encoded sample count 64 != 60`, its ProRes fixture). Same before and after.
- `run-range-output-check.sh --make-fixtures` then each manifest (rotated, variable, variable-repeat)
  against an empty folder: identical output on both. That checker reads files from a GUI export, so this
  only shows it compiles and behaves as before. The native range, scene and pipeline pixel tests above
  cover the byte-for-byte output.

Debug build: `xcodebuild -project 01_Project/ScreenshotFromVideos.xcodeproj -scheme ScreenshotFromVideos -configuration Debug -derivedDataPath build/dd-4.1 CODE_SIGN_IDENTITY="-" build` exit 0.
The two warnings (HelpMenu `init(urlSession:)`, `ExtractionViewModel` `[weak self]` capture in `startExtraction`) are the same as the Wave 3 build.

## Not covered

- Partial write failures were not forced on MKV; they use the unchanged `Outcome` accounting from 2.4.
- Atlas/GUI checks (Export button, footer text, strip) are left to the coordinator.
