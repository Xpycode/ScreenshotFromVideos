# Wave 5 · Suggested scenes

On December 2, 2026, the arm64 Debug build of Stills From Video 1.0 (1000) detected two scenes in the numbered 20-frame cut fixture. Atlas operated the Ranges controls in its hidden login. Every export used interval 4, PNG and sequential filenames. The [12 original files](exports/) were collected from one destination and read back with the Wave 4 ImageIO verifier.

| Action in the final build | Actual output folders | Decoded frame IDs |
|---|---|---|
| Detect, select both scenes and export. [Screenshot](both.png) | Scene 001 and Scene 002 | 0, 4, 8 and 10, 14, 18 |
| Plain-click the second selected row and immediately click Export. [Screenshot](second.png) | Scene 001 (2) | 10, 14, 18 |
| Move the selected first boundary one frame later and export. [Screenshot](corrected.png) | Scene 001 (3) | 11, 15, 19 |

The second check exposed a problem on the first build. AppKit deferred collapsing a multiple selection long enough for Export to take the previous selection. The final build commits a plain click on an already-selected row on mouse-down. The regression check issued the same two clicks consecutively with no intervening wait. The output verifier checked all four directories for exactly three sequentially numbered PNGs each, then read the numbered blocks from the pixels.

**Cancellation and replacement.** Two synthetic H.264 movies had matching 192 × 128 dimensions, 60 fps, ten-minute duration and 36,000 frames. One switched from gray to white halfway through. The other stayed blue. The first run showed [active detection](active.png) and then [cancellation](cancelled.png). During a second scan, Command-O opened the blue movie. [The range list cleared](replaced.png). Scanning the replacement produced [one blue range covering frames 0–35,999](uninterrupted.png). Debug fixture variables supplied the starting movie, destination and Open Video result. The ordinary scan, cancel, reload and export actions ran in the app.

**Help.** The app's Help menu opened the bundled Ranges and Scene Detection topic. Its [export instructions](help.png) were checked on the first build. Both builds contain the same Help resources.

**Standalone checks.** From the repository root, `bash scripts/tests/run-scene-scan-tests.sh` passed the production scanner fixtures and reference recording. `bash scripts/tests/run-range-view-model-tests.sh` passed the real cut workflow and the controlled late completions after cancellation, clear, same-file reload, matching-metadata replacement and a newer scan. It also checked exact endpoint preview pixels after an edit, selection, draft marks, single-shot rescan and the existing export paths. The PNG verifier used the implementation in `scripts/tests/RangeOutputCheck.swift` on a separate copy of each export, mapping suffixed collision folders back to their per-export names. The numbered cut movie comes from `NumberedMovieFixture.all`.

**Build identity.** The final build used XcodeGen, ad-hoc signing and the existing Wave 1 package checkout. The strict bundle signature passed. The executable and Debug code library of the verified running helper copy matched the preserved artifact byte-for-byte by SHA-256.

- App: `/Users/simpro/ProgrammingProjects/1-macOS/StillsFromVideos/build/wave5-final/Stills From Video.app`
- Executable: `93ff7b70a230614ed01c32de2d1d993df70b8a000fb30a692676798cd1bf9dc2`
- Debug library: `3b89d8abcb1bf7fc8c7c62ebd1b4750cc4b92932d27c46360a61cee80a559a95`

The helper app closed after both fixture runs. Atlas rolled back the movie copies, and the task's temporary export directory was removed. Wave 6 owns final product acceptance.
