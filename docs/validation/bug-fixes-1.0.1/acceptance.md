# 1.0.1 finite acceptance batch — E1 remains open

Prepared for Wave 4, November 14, 2026. Every case below is **not run** for this candidate. [Wave 5 independent integration review](review.md) is complete with no unresolved in-scope correctness findings. Headless regression passes do not establish product, codec, performance or UI acceptance.

## Candidate and setup

Go to Folder: `/Users/sim/ProgrammingProjects/1-macOS/ScreenshotFromVideos/build/bug-fixes-1.0.1/DerivedData/Build/Products/Debug`, then open `Stills From Video.app` after quitting older copies when idle. Verify version 1.0.1 (1010). Artifact identity and handoff status: [Wave 4 report](wave-4/README.md).

Use fresh disposable output folders per case; never export into the source folder. Preserve the original read-only clip `/Users/sim/Desktop/Screen Recording 2026-11-14 at 01.07.17.mov`. Use PNG for frame-identity comparisons. Record artifact path, source path, format, overlay setting, mode/request list, expected/actual count, elapsed time, status text and failures/screenshots. UI actions below are user-operated; no app-hosted test or automation is authorized by this checklist.

## Cases

| ID | Setup and actions | Expected result / evidence |
|---|---|---|
| A1 | Run retained headless media acceptance runner with the original clip option (recipe below). | Twelve reconstructed Manual requests yield twelve readable chronological outputs, including all three former failures. Save run directory, logs and exit status. This does not validate user capture. |
| A2 | Open original clip; use Manual and Capture this frame to repeat the actual twelve-position workflow; export PNG. | Twelve outputs, matching queued labels/order; no lost requests. Record actual queued timestamps and readable output count. |
| B1 | Generate fixtures and run headless acceptance. Open the 2s/30fps fixture; select Interval → Frames → 1; export. Then Seconds → 1; export into another folder. | Exactly 60 distinct pixel IDs in order, request values i*20/600 and matching sample PTS in headless evidence; two frames at 0 and 1 seconds for second export, matching preview. Counts alone are insufficient. |
| B2 | In Manual, seek to the clip end and attempt Capture this frame. Open the 12s/0.25fps fixture and export Interval → Frames → 1. | No invalid endpoint queued. Low-rate clip loads, shows fractional FPS and exports three expected frames (0, 4, 8 seconds), without crash. If player cannot reach exact endpoint, record UI endpoint case as unverified; deterministic boundary checks remain separate. |
| C | Use original fractional-rate clip in Manual and Interval, Burn timestamp into image enabled; include `{timecode}` and `{seconds}` in filename Pattern. Compare preview, queue, filename and burned-in labels for matching requests. | Frame timecode agrees across surfaces. `{seconds}` retains millisecond formatting. Verify existing FPS hint, including low-rate fixture. Save matched screenshots/outputs. |
| D1 | Start export, Cancel, Unload, load another clip, start again and Cancel again. | Current job controls progress/status/cancellation; old completion cannot resurrect URLs or overwrite successor. Already written files remain. Record sequence/status. |
| D2 | Enable Number filenames sequentially; set Pattern to `../{counter}` and export into an empty disposable folder. Restore an ordinary pattern and export twice. | Unsafe pattern shows an error with zero writes inside or outside selected folder. Ordinary Unicode/token names work; second export uses contained collision suffixes. |
| D3 | Select a disposable output folder, remove that folder before exporting; capture reported error. Permanent decode and mid-write error paths retain deterministic injected coverage until a reproducible real-media failure is available. | Missing output reports failure, never Done. For any real decode/write failure record requested/written/failed counts and error; do not manufacture damage to original media or live folders. |
| P | Compare the same representative 30s–2min clip and request list on preserved pre-fix artifact and candidate, on this Mac, same format/overlay settings and fresh output folders. | Record both full app/source paths, version, request count, readable output count and elapsed seconds. Faster incomplete exports are not comparable. User assesses any material slowdown; no invented numeric threshold. |

Pre-fix artifact folder: `/Users/sim/ProgrammingProjects/1-macOS/ScreenshotFromVideos/build/timestamp-fix-20261114/DerivedData/Build/Products/Debug`, app `Stills From Video.app` (1.0/1000). Recheck existence/identity before comparison; never substitute an installed copy silently.

## Headless fixture recipe

Run from `/Users/sim/ProgrammingProjects/1-macOS/ScreenshotFromVideos`. The retained scripts `scripts/tests/ExportMediaFixtures.swift`, `scripts/tests/ExportMediaAcceptance.swift` and `scripts/tests/run-export-media-acceptance.sh` compile production request generation, metadata, pipeline and PNG writer. The decoder seam records actual AVFoundation timestamps; it does not simulate decode results. Fixture encoding and decoding require working macOS AVFoundation/VideoToolbox codec services; sandbox denial is incomplete evidence, never a pass. Compile-only validation does not generate fixtures or pass E1.

Exact copyable invocations and generated fixture paths are recorded in the [Wave 4 report](wave-4/README.md#e1-recipe-and-finite-acceptance). Retain the entire unique run directory (fixtures, source hashes, commands, compiler log, timestamp/identity records and outputs). Optional original input is only read. No live preferences, app startup, clipboard, network or publication.

## Closure

Return pass/fail/not-run per case, run directory/exit status, counts, label comparisons and timing assessment. E1 closes only when every required case passes or the user explicitly approves a scoped deferral and its effect on E2/E4 is recorded. Missing original clip, codec-service failures, unavailable comparison artifact or incomplete UI evidence remain open. E2 signed/clean-account smoke, E3 website and E4 authorized publication/update are separate, unperformed gates. No live appcast change is part of this batch.
