# Grouped export engine measurement · December 2, 2026

Grouped export uses sequential AVAssetReader decode. Both candidates returned the exact requested presentation times and the expected pixels. The image generator exceeded the plan’s two-times-sequential limit on reordered H.264 in two runs (4.5× and 4.5×). It was slightly faster on the long screen recording.

| Source | Indexed | Requested | Zero-tolerance generator, seconds | Sequential BGRA reader, seconds | Incorrect or missing, either engine |
|---|---:|---:|---:|---:|---:|
| Cut | 20 | 20 | 0.0710 | 0.0082 | 0 |
| Uninterrupted | 20 | 20 | 0.0135 | 0.0101 | 0 |
| Variable rate | 26 | 26 | 0.0170 | 0.0093 | 0 |
| Late first frame | 20 | 20 | 0.0162 | 0.0099 | 0 |
| Reordered H.264 | 60 | 60 | 0.0876 | 0.0195 | 0 |
| Native library window recording | 1,495 | 374 | 0.5227 | 0.5641 | 0 |

From the repository root, run `bash scripts/tests/run-range-export-benchmark.sh build/wave2-recordings/screen-library.mp4` with system video codec access. Omitting the recording argument runs the five generated fixtures. The standalone Swift executable creates movies and compile products under a unique temporary directory and exits without launching the app. It measures extraction, conversion to CGImage and identical image sampling with one engine followed by the other. The first fixture includes cold generator startup. Timings exclude indexing and writing PNG files.

The fixture oracle checked all 146 authored timestamps and decoded binary IDs. The 124.935-second, 960 × 560 H.264 recording came from a ScreenCaptureKit capture of a disposable sample library window with scrolling, selection and appearance changes. Each engine resolved every fourth indexed frame from ordinal 0 through 1492. Across both engines, all 374 returned timestamps and the 16 × 11 grayscale sample grids matched. Recording SHA-256 `bca16840e3b01818762069b3648ffe4a1551f8fd257c152b5009eb59c9efaf23`.

**Integration verification.** The final benchmark rerun returned zero errors and matching grayscale grids for every input. Reordered H.264 took 0.0970 s with the generator and 0.0211 s with the reader. The window recording took 0.5198 s and 0.5646 s, respectively.

`bash scripts/tests/run-range-export-tests.sh` passed against the grouped pipeline’s actual PNG files. The suite compares decoded IDs for the two six-image examples, the single-scene export, variable-rate and late-start footage, and a range beginning at H.264 frame 13 between keyframes. A 90-degree rotated fixture matches an independently generated frame with its original-time overlay. Duplicate and unsafe template text, existing scene folders, a writer that leaves partial bytes and throws, and cancellation following both successes and a failure are covered. Replacing a disposable source after planning tests rejection of unavailable timestamps, including the first requested timestamp. Source provenance at matching timestamps is outside that test.
