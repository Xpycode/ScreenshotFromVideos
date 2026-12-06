# Hard-cut probe

**Qualified for the app scan implementation on December 2, 2026.** The standalone probe placed all seven authored boundaries on the first frame of the new shot. Across 13 movies, the timing index and an independent full-size decode agreed with all 332 authored rational timestamps and visible binary frame IDs. The probe returned zero cuts for the five white-flash fixtures, scroll, cursor movement and uninterrupted control. It found both appearance changes on a separate recorded window and matched the image generator at all 117 indexed frames. [Raw test output](probe-output.txt)

## Authored results

Results from an optimized Swift 6 build on arm64 macOS 15.8.1. Timing starts before reader setup and ends at the terminal outcome. It covers the 96 × 64 decode and comparison of every source frame. Fixture writing, index preparation, reference decoding and evidence capture run outside this measurement.

| Movie | Frames scanned / indexed | Expected and observed first frames | Seconds | Frames/s | Adjacent source images |
|---|---:|---|---:|---:|---|
| Cut | 20/20 | 10 | 0.0085 | 2358.7 | [9](images/cut-cut-0010-frame-0009.png) → [10](images/cut-cut-0010-frame-0010.png) |
| Uninterrupted | 26/26 | None | 0.0125 | 2085.8 | |
| Same background, different content | 26/26 | 10 | 0.0124 | 2104.3 | [9](images/sameBackground-cut-0010-frame-0009.png) → [10](images/sameBackground-cut-0010-frame-0010.png) |
| Continuous scroll | 26/26 | None | 0.0117 | 2221.1 | |
| Cursor only | 26/26 | None | 0.0101 | 2563.3 | |
| Three-frame middle shot | 26/26 | 8, 11 | 0.0101 | 2574.1 | [7](images/shortShot-cut-0008-frame-0007.png) → [8](images/shortShot-cut-0008-frame-0008.png), [10](images/shortShot-cut-0011-frame-0010.png) → [11](images/shortShot-cut-0011-frame-0011.png) |
| Variable rate with holds | 26/26 | 13 | 0.0099 | 2619.7 | [12](images/variable-cut-0013-frame-0012.png) → [13](images/variable-cut-0013-frame-0013.png) |
| One-frame white flash | 26/26 | None | 0.0127 | 2043.0 | |
| Three-frame white flash at 30 fps | 26/26 | None | 0.0099 | 2616.5 | |
| Three-frame white flash at 29.97 fps | 26/26 | None | 0.0100 | 2610.8 | |
| Three-frame white flash at 24 fps | 26/26 | None | 0.0117 | 2227.1 | |
| Three-frame white flash at variable rate (115 ms) | 26/26 | None | 0.0100 | 2590.0 | |
| Bright shot held for 300 ms | 26/26 | 10, 13 | 0.0123 | 2113.1 | [9](images/heldBrightShot-cut-0010-frame-0009.png) → [10](images/heldBrightShot-cut-0010-frame-0010.png), [12](images/heldBrightShot-cut-0013-frame-0012.png) → [13](images/heldBrightShot-cut-0013-frame-0013.png) |

The same-background movie mirrors an equal-area panel of dark rows on a light screen. Only their location and the small frame-ID marker change. The scroll shifts a document by three pixels every frame. In the variable-rate movie, frames 6 and 12 are each held for 300 ms. A playhead 200 ms into each hold resolved to the authored ordinal.

## Comparison and flash rejection

The decoder produces BGRA pixels at 96 × 64. Each grid cell averages the luminance of a 4 × 4 pixel square. Across successive 24 × 16 grids, a candidate needs both a mean absolute difference of at least 40 (on a 0–255 scale) and at least 22% of cells changing by 32 levels or more. An earlier mean threshold of 23 suggested 13 spurious cuts during the same scroll. The largest adjacent scroll mean was 32.81. The smallest mean at an authored cut in the original nine-movie calibration was 67.29. The final threshold was chosen using these fixtures.

Keep the pre-candidate grid until the first observation at or beyond 100 ms of presentation time. At that observation allow up to 25 ms of overshoot. A strict 100 ms cutoff produced two false cuts for a three-frame flash at 29.97 fps (100.1 ms), 24 fps (125 ms) and variable rate (115 ms). All three regressions now pass. A 300 ms held bright screen still produces both boundaries. If the screen returns to the pre-candidate grid within the window (mean difference at most 9 and at most 10% changed cells), drop the outgoing and returning changes. If a distinct third screen arrives first, keep the first cut and track the second one. This preserved both boundaries of the three-frame shot and suppressed both sides of the three-frame flash at 30 fps. A very short genuine cutaway that returns to the same picture is ambiguous with a flash under this rule. Subtle cuts with little luminance change may also be missed.

A clean end of stream publishes cuts only after every decoded timestamp matched the corresponding index entry. Cancelling the reader after 12/20 frames and cancelling the task after the next in-flight frame returned cancellation. An early nil after 12/20 decoded frames and a damaged disposable movie with a previously valid index (0/20) returned failure. None of those terminal states carried a cut list.

## Recorded window

The bundled H.264 excerpt came from a ScreenCaptureKit window capture of a disposable recording-library table with fictional entries. It contains changing rows, scrolling, a brief white flash and two appearance changes. The 117 displayed frames took 0.0803 s to scan (1,456.4 fps). A separate zero-tolerance image-generator request for every indexed presentation timestamp returned the exact requested time, including the first and last. The asset duration reported by AVFoundation is 10.32 s. The excerpt’s SHA-256 is `dd3a4401373b605cf012c5e1feb705d45d8a74bf37a22de004709e2a8391b1d9`. [Recording](screen-library-flash.mp4)

| Event | Visual evidence | Suggested cut |
|---|---|---|
| Table clears to white at frame 23 (1.993 s) and returns at frame 25 (2.192 s) | [Before](images/recording-flash-boundary-cut-0023-frame-0022.png) → [white](images/recording-flash-boundary-cut-0023-frame-0023.png), [white](images/recording-flash-boundary-cut-0025-frame-0024.png) → [restored](images/recording-flash-boundary-cut-0025-frame-0025.png) | None |
| Light library changes to dark selection review | [44](images/recording-cut-0045-frame-0044.png) → [45](images/recording-cut-0045-frame-0045.png) | 45 at 4.030 s |
| Dark review returns to the light library | [101](images/recording-cut-0102-frame-0101.png) → [102](images/recording-cut-0102-frame-0102.png) | 102 at 9.018333 s |

## Reproduce

From the repository root, run `bash scripts/tests/run-scene-detection-probe.sh`. This compiles and runs a standalone AVFoundation program, with temporary movies and compiler output. The default run checks the bundled recording as well as the authored movies. To try another recording, set `SCENE_PROBE_RECORDING` to its path. Set `SCENE_PROBE_EVIDENCE` to an empty directory to retain PNGs of both sides of every expected or suggested cut.
