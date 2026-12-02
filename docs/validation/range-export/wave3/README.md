# Manual range export in Stills From Video

Verified December 2, 2026 on the arm64 Debug build, version 1.0 (1000). The helper ran a copy of the preserved app. Both executables had SHA-256 `78095411dd7471b37b1221f3711ef3ea123211ff25a91c8bb8876c1e69d516d3`. Strict signature verification passed.

The fixture was a 192 × 128 movie with 28 numbered frames, one per second. Its authored timestamps and decoded IDs were checked before the run. A Debug-only launch setting supplied the disposable movie and empty output folder because Atlas cannot reliably operate native file panels. Seek, mark, step, interval entry, export and Show in Finder all used the app controls.

1. With the Ranges tab open and no marked range, Export, Mark Last and endpoint stepping were disabled.
2. Clicked frame 12 and pressed I. Navigated the strip to frame 21 and pressed O, then moved Last one source frame later. Both the playhead and the exact endpoint preview read frame 22.
3. Entering 0 disabled Export. Entering 4 enabled it and showed three image files. [Invalid interval screenshot](invalid-interval.png)
4. Clicked Export. The app reported three written and zero failed. Show in Finder opened the parent containing one folder, `Scene 001`. [Completed export screenshot](export.png)

The three PNGs below are the original files collected from the helper. The verifier decoded each image to RGB, checked its dimensions, and read eight binary marker blocks along the top row. Pixel identity is independent of the filename.

| Collected image | Decoded frame |
|---|---:|
| [final_00-00-12-00.png](Scene%20001/final_00-00-12-00.png) | 12 |
| [final_00-00-16-00.png](Scene%20001/final_00-00-16-00.png) | 16 |
| [final_00-00-20-00.png](Scene%20001/final_00-00-20-00.png) | 20 |

The app and its Finder window were closed in the helper. Wave 4 covers broader exports and legacy format checks. The Detect scenes interface and integrated product acceptance remain in later waves.
