# Scene discovery and range export

## Inspector and keyboard

Atlas opened the December 3 inspector build from `build/2026-12-03-scenes/Stills From Video.app` in the hidden helper. Its running executable was `/Users/Shared/Atlas/Open/3d37331e2e86cbe1d99e4178912807c4e9b541498da2ee1c/Stills From Video.app/Contents/MacOS/Stills From Video`. The preserved executable has SHA-256 `0f18041d912f9f3053a4e629589637999f78577f53e6c4cd9ff63e56148e068b`. Its Debug library has SHA-256 `09e9f8e45fe40684bbafe45596c84f1d8cbbcd1f85d0e174d439457946ad9459`.

| Check | Result |
|---|---|
| Minimum width | With the divider against its right stop, the 980-point window had a 659-point left pane, a one-point divider and a 320-point inspector. The full **Scenes & Ranges** label was visible in [Interval](minimum-interval.png) and in [Scenes & Ranges](minimum-empty.png). |
| No movie | The first action was disabled. The adjacent text read “Open a video to detect scenes.” [Empty inspector](minimum-empty.png) |
| Indexing and ready | Opening a 36,000-frame movie showed a disabled button and “Indexing source frames…”. Once indexing finished, the button became available without starting a scan. [Indexing](indexing.png) · [Ready](keyboard-focus.png) |
| Keyboard | With macOS Keyboard Navigation enabled in the helper, two Shift-Tab presses from the interval field focused Mark First, then Detect scenes. Accessibility reported the focused button, and its visible ring enclosed the full control. Space started detection. The helper’s original Keyboard Navigation setting was restored. [Focus](keyboard-focus.png) · [Progress](keyboard-scan.png) |
| Cancellation | The progress spinner, Cancel, and “Detecting scenes…” occupied the first action area. Pressing Cancel restored Detect scenes and displayed “Scene detection cancelled.” [Cancelled](inspector-cancelled.png) |

## Final candidate

Atlas opened `build/2026-12-03-scene-test/Stills From Video.app`. Its running executable in the helper was `/Users/Shared/Atlas/Open/5a08fcbdb9e85db6bd6f743b2a59e68445585d4873570b99/Stills From Video.app/Contents/MacOS/Stills From Video`. The app ran in its normal window. Its Debug launch inputs supplied the long movie, the cut fixture for the Open Video picker and an empty disposable destination.

| Action | Observed result |
|---|---|
| Detect scenes on the 36,000-frame blue clip, then cancel | The first action changed to a spinner and Cancel. The status confirmed cancellation. [Scanning](candidate-scanning.png) · [Cancelled](candidate-cancelled.png) |
| Start another scan and press Command-O while Cancel is visible | The numbered 20-frame cut fixture replaced the long clip. Its range list was empty and detection was ready. The full scene mode label fit at the inspector’s minimum width with the movie loaded in Interval. [Replacement](candidate-replacement.png) · [Minimum width](candidate-minimum-loaded.png) |
| Mark First and Mark Last before scanning | The inspector showed both previews at frame 0, a selected manual range of 0–0 and a prediction of one file. [Manual range](candidate-manual.png) |
| Reopen the cut clip and activate Detect scenes | Two rows appeared, covering frames 0–9 and 10–19. Selecting both and entering 4 for Every predicted six files. [Detected rows](candidate-scenes.png) · [Selected rows and preview](candidate-preview.png) |
| Export to the empty destination | The app reported six written and zero failed. The checker decoded all six numbered markers and checked sequential filenames in the two scene folders. [App result](candidate-export.png) · [Original export](exports/) · [Verifier output](verifier.txt) |
| Select only the second row, then move its first frame one later | The first preview advanced from 10 to 11, the last frame stayed at 19 and the export prediction changed to three. [Adjusted range](candidate-adjusted.png) |

The verifier ran from the repository root and exited 0.

```sh
bash scripts/tests/run-range-output-check.sh \
  docs/validation/range-export/acceptance/fixtures/both.json \
  docs/validation/scene-discovery/workflow/exports
```

Scene 001 contained frame IDs 0, 4 and 8. Scene 002 contained 10, 14 and 18. Atlas closed the app, rolled back its two fixture copies and removed the disposable output after collection.
