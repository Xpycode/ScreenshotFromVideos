# Wave 4 merge: MKV export (4.1) and player fixes (4.2)

December 7, 2026, M1 Max. 4.1 and 4.2 were cherry-picked onto `main` (`0e1f95b`…`0699e9b`), the project regenerated,
and everything below run on the merged tree. Raw logs: `build/wave4-evidence/` (Git-ignored).

## Build and runners
- Debug build into `build/dd-wave4` (ad hoc): exit 0. Warnings are the 5 known ones (HelpMenu `init(urlSession:)`,
  the `[weak self]` capture in `startExtraction`); none new.
- Every `scripts/tests/run-*.sh` except `run-mkv-latency.sh` and the benchmark: exit 0, with two known exceptions:
  - `run-export-media-acceptance.sh --run --fixtures-only`: exit 1, `Encoded sample count 64 != 60` while generating
    its own ProRes fixture (same since before Wave 2, TASKS inbox).
  - `run-range-output-check.sh`: exit 2, usage. It needs a manifest and a GUI export folder, so a bare run checks nothing
    (same as Wave 3).
- Key counts: `run-mkv-export-acceptance.sh` 127 checks, 0 failures (verifier `patches-expect` 64 rows);
  `run-mkv-playback-tests.sh` 878 presentations audited, 0 failures, pacing gates included;
  `run-mkv-reader-tests.sh` 414 checks; `run-indexed-clip-view-model-tests.sh` 72 checks.

## Atlas (hidden helper, merged Debug build)
Fixtures `28 frames – 1 fps.mkv` and `20 frames – cut at 10.mkv` copied in as `F28.mkv` / `Cut20.mkv`; markers read by
the 1.3 `marker-verifier` from the files the app wrote with its **real WebP encoder** (closing 4.1's `cwebp` gap).
- Interval, every 10 s, WebP on F28: footer predicted "3 frames will be exported"
  ([`interval-prediction-mkv.png`](interval-prediction-mkv.png)); disk held 3 files, ordinals **0, 10, 20**, 320×240.
- Scenes & Ranges on Cut20 (previously "doesn't support MKV files yet"): Detect scenes found Frames 0–9 and 10–19.
  One scene selected shows exact endpoint previews and Frame 0 / 9. Both scenes at every 4 frames: "6 image files will
  be exported", then "Done — 6 written, 0 failed of 6 planned"; `Scene 001` = ordinals **0, 4, 8**, `Scene 002` =
  **10, 14, 18** ([`scenes-export-mkv.png`](scenes-export-mkv.png)).
- Atlas note: selecting a range adds endpoint previews that push the Ranges list down ~43 pt, so re-read row positions
  before a Command-click.
- Cleanup: app closed, fixture copy rolled back, helper output folder removed. A Problem Reporter window for Stills
  From Video in the helper dates from 09:29–09:31 (task 1.1's deliberate library-validation refusal) and was left alone.

Not covered here (left for 5.1): Manual export in the GUI, HEIC/JPG/PNG in the GUI (headless covers them), cancellation
in the GUI, sound through Core Audio.
