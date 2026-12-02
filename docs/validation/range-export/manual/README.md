# Wave 4 · Manual range export

On December 2, 2026, Stills From Video wrote 39 files across the four cases below in the hidden Atlas login. ImageIO decoded the collected files. The expected frame IDs came from the numbered blocks authored into the movies. Each grouped sequence used a stride of 4 and the filename pattern `{counter}`, starting at 0001 in each folder.

| Actual app export | Collected result |
|---|---|
| Rotated constant-rate movie, frames 0–19 | Five 128 × 192 PNGs in Scene 001. The rotated marker positions decoded to 0, 4, 8, 12 and 16. [Screenshot](rotated-export.png) |
| Variable-rate movie, ranges 0–25 and 8–25 | The preview predicted 12 files and the app reported 12 written, zero failed. Scene 001 contained 0, 4, 8, 12, 16, 20 and 24. Scene 002 contained 8, 12, 16, 20 and 24. [Screenshot](overlap-export.png) |
| Repeat into the same occupied destination | Twelve more PNGs in Scene 001 (2) and Scene 002 (2), each starting at 0001. All 12 original file hashes still matched the [receipt taken before the repeat](outputs/first.sha256). |
| Legacy Interval and Manual on a 28-second, one-frame-per-second movie | Interval at 10 seconds produced IDs 0, 10 and 20 in both PNG and WebP. Manual capture at frames 0 and 27 produced those two IDs in both formats. All ten images were 192 × 128. [Interval](interval-webp.png) · [Manual](manual-webp.png) |

**Held-frame timestamp.** Frame 8 began at tick 19030/60000 and remained displayed until tick 49030/60000. Seeking inside the hold and pressing I marked frame 8 at `00:00.317`. The initial player overlay displayed nominal timecode while the exported PNG used the correct source timestamp. The corrected build resolves the displayed frame through the index. Its player preview and marked endpoint both showed `00:00.317`, and the same timestamp was burned into both sequences. For every variable-rate PNG the verifier generated the expected timestamp from authored ticks and compared the glyph pixels against a separate exact-time source decode. The export used the bottom-left position at 8% of image height. [Held frame](held-frame.png) · [Exported frame 8](outputs/variable/Scene%20002/0001.png) · [Settings](timestamp-settings.png)

**Reload.** With both ranges marked, Command-O reopened the same movie in the same running app. The range list and both endpoints cleared, the planned output dropped to zero and Export was disabled. The Debug fixture variables supplied the movie and destination in place of native panels, including the result of Open Video on reload. Marking, selection, format and filename settings, capture and Export used the ordinary app controls. [Reload screenshot](same-file-reload.png)

## Reproduce the file checks

From the repository root on macOS, with access to the system media codecs:

```sh
evidence=docs/validation/range-export/manual
bash scripts/tests/run-range-output-check.sh "$evidence/fixtures/rotated.json" "$evidence/outputs/rotated"
bash scripts/tests/run-range-output-check.sh "$evidence/fixtures/variable-repeat.json" "$evidence/outputs/variable"
swift scripts/tests/LegacyOutputCheck.swift "$evidence/outputs"
```

The two numbered source movies, manifests and all 39 original images are included here. For another live run, verify the first variable export with `variable.json` and the optional `--save-receipt <new-file.json>` argument before clicking Export again. The repeat manifest expects the resulting receipt beside it as `first-export-sha256.json`. To regenerate the grouped inputs, run `bash scripts/tests/run-range-output-check.sh --make-fixtures <empty-folder>`.

The verifier rejected a missing image, an extra file, a wrong ordinal with a correct filename, a transplanted timestamp and a blank substitute for frame zero. The seek coalescer, thumbnail viewport and thumbnail renderer retry runners also passed.

## Build and evidence provenance

Both arm64 Debug builds were version 1.0 (1000), ad-hoc signed with strict signature verification. The first build produced the rotated and legacy outputs and the initial variable-rate exports. After the preview correction, the second build repeated both variable-rate exports and the same-file reload. All 24 PNGs and the pre-repeat hash receipt were byte-identical across builds.

The final build is in `/Users/simpro/ProgrammingProjects/1-macOS/StillsFromVideos/build/wave4-final/Stills From Video.app`. Its executable SHA-256 was `27783922ae2c1d2210bd65eb6cef2beffc42d364ac89a4de6807dfb23e6e97de` and its Debug code library SHA-256 was `9fcd25954ad12b9fba5bb0a9bd04ff5c2603261cf477af5727a25d83fe0ce390`. Both matched the identified running helper copy. The app closed, Atlas rolled back the fixture copies and the session removed its temporary export folders.
