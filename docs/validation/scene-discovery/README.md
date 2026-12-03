# Scenes & Ranges build for user testing

On December 3, 2026 the final arm64 Debug app passed the selector and scene export checks in AppAtlas. The published v1.0 instance on the user's account then quit normally (PID 93927). The candidate launched normally from the path below and its executable and version were confirmed under PID 14835. The user subsequently passed direct acceptance on the scene-navigation build. [Final acceptance record](../../sessions/_archive/2026-12-03_SCENE_DISCOVERY_EVIDENCE.md)

## What changed

- **Discoverability.** The third mode reads Scenes & Ranges. Detect scenes appears first, with indexing, progress, cancellation and result feedback next to it. The full label fit the 320-point inspector and the button responded to Space with keyboard navigation enabled. [Inspector and workflow evidence](workflow/README.md)
- **Original report.** On the preserved development build, clicking 13, 27 and 0 moved the orange outline each time. A backward seek exposed an adjacent-frame discrepancy and scrubbing to the duration selected a cell beyond the final frame. [Baseline observations](baseline/README.md)
- **Selector correction.** At every-frame zoom the selector follows the held nominal frame until the next frame begins. Every-frame navigation ends on the last frame. An independent 61-frame 29.97 fps MP4 exposed container-duration rounding. The fixed build offers 61 cells and seeks to frame 60. The numbered 1 fps run matched the picture in both modes through clicks, scrubbing, pause and the end. An [intermediate run](candidate-selector/README.md) showed an older player picture on some pauses or jumps to the end. That observation did not recur in the [final run](final-selector/README.md).
- **End-to-end export.** The app found ranges 0–9 and 10–19, predicted six files, and wrote the expected six PNGs in two folders. The verifier decoded the frame markers from the fresh files. Manual marking, single-range adjustment, cancellation and replacement also passed. [File-verifier result](workflow/verifier.txt)

## Build identity

Folder on this Mac: `/Users/simpro/ProgrammingProjects/1-macOS/StillsFromVideos/build/2026-12-03-scene-test`. App: `Stills From Video.app`. The two movies in the adjacent `Test clips` folder match the numbered and hard-cut fixtures byte for byte.

| Item | Value |
|---|---|
| Source | Local feature branch, inspector commit `c31db64`, selector commit `4a3bbb8` |
| Identity | 1.0 (1000), arm64 Debug, ad-hoc signed. Strict signature verification passed December 3. |
| Executable SHA-256 | `9b3574e2d5215648baf1a4f601d367a96734bcc51cd3486e0e0bbe49117616de` |
| Debug library SHA-256 | `36f8a9997ec22cc88705dc013c8e3b8feb0224b1e04b306111d3973c34f01a18` |

The successful Xcode command and output are in `build.log` beside the app. It used scheme ScreenshotFromVideos, Debug arm64, a fresh DerivedData folder and previously resolved source packages.

## Regression checks

The standalone range view-model, strip selection and seek coalescer runners each exited 0 on the final source. The isolated viewport and thumbnail retry checks also passed. The selector tests cover forward/backward positions, the exact duration, a partial last frame, coarse zoom, exact 1001/30000 boundaries and the 61-frame MP4. The only build warnings were the existing HelpImageProvider deprecation and skipped AppIntents metadata.
