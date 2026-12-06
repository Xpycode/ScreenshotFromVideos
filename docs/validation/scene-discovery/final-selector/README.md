# Final frame selector check

The December 3, 2026 Debug candidate passed the numbered-clip selector sequence in Interval and Scenes & Ranges inside the hidden AppAtlas login. Frame 27 was the last selectable cell. At the 28-second duration endpoint the player showed picture 27, the counter read frame 27 and its thumbnail stayed outlined.

| Gesture | Picture, strip counter and outline | Footer time | Interval | Scenes & Ranges |
| --- | --- | --- | --- | --- |
| Click thumbnail 13 | 13 | 00:00:13:00 | [Screenshot](interval-click13.png) | [Screenshot](ranges-click13.png) |
| Click thumbnail 27 | 27 | 00:00:27:00 | [Screenshot](interval-click27.png) | [Screenshot](ranges-click27.png) |
| Click thumbnail 0 | 0 | 00:00:00:00 | [Screenshot](interval-click0.png) | [Screenshot](ranges-click0.png) |
| Drag native playhead to 13 seconds | 13 | 00:00:13:00 | [Screenshot](interval-scrub13.png) | [Screenshot](ranges-scrub13.png) |
| Play briefly and pause | 16 | 00:00:16:00 | [Screenshot](interval-play-pause.png) | [Screenshot](ranges-play-pause.png) |
| Observe the same pause again without further input | 16 | 00:00:16:00 | [Screenshot](interval-pause-settled.png) | [Screenshot](ranges-pause-settled.png) |
| Seek backward into frame 5, between 5 and 6 seconds | 5 | 00:00:05:00 | [Screenshot](interval-backward.png) | [Screenshot](ranges-backward.png) |
| Jump from frame 5 to the end of the native timeline | 27 | 00:00:28:00 | [Screenshot](interval-end28.png) | [Screenshot](ranges-end28.png) |

The clip's binary picture ID was read from the eight black-and-white blocks in each screenshot. The strip's timecode matched the footer throughout. Atlas used the [same gestures and coordinates](../baseline/README.md) as the Wave 6 check and waited for the expected counter, then allowed another 750 ms for the player image to settle. In an [intermediate run](../candidate-selector/README.md), the helper showed an earlier picture on one pause and two direct jumps to the endpoint. These observations did not recur on the final run. Direct user acceptance remains open.

The local app was `/Users/simpro/ProgrammingProjects/1-macOS/StillsFromVideos/build/2026-12-03-scene-test/Stills From Video.app`. Atlas reported PID 14125 at `/Users/Shared/Atlas/Open/55fe2f1bb303070b2fbe2c2d6cf5ac5a2ba101dc122ce022/Stills From Video.app/Contents/MacOS/Stills From Video`. The running executable and Debug library SHA-256 values were `9b3574e2d5215648baf1a4f601d367a96734bcc51cd3486e0e0bbe49117616de` and `36f8a9997ec22cc88705dc013c8e3b8feb0224b1e04b306111d3973c34f01a18`. Both matched the original artifact. Atlas closed the app and removed the copied fixture.

The headless `bash scripts/tests/run-strip-selection-tests.sh` and `bash scripts/tests/run-seek-coalescer-tests.sh` suites passed. The selector suite covers held frames, backward seeks, coarse zoom, exact and just-before NTSC boundaries, a partial last frame and a real 61-frame H.264 movie with a rounded container duration.
