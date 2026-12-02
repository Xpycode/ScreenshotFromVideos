# Wave 6 acceptance · Stills From Video

The December 2, 2026 arm64 Debug build passed E1 in the hidden Atlas login. Its four exports wrote 18 PNGs across six scene folders. The output verifier read each image's binary frame marker and checked the exact folder contents, dimensions and sequential filenames. All eight standalone regression suites passed. [Commands and results](checks.txt) · [Original exported PNGs](exports/)

## Approved acceptance criteria

| Spec row | Result and evidence |
|---|---|
| 1 · Mark frames 12–22, interval 4 | Marked 12–21 using I and O, then advanced Last one source frame. The previews showed 12 and 22. The app predicted three files and wrote frames 12, 16 and 20. [Initial endpoints](screens/flash-mark.png) · [Corrected endpoints and result](screens/flash-corrected.png) |
| 2 · Single frame, short range and interval 1 | The grouped exporter wrote only frame 5 for 5–5 and only frame 6 for 6–8 at interval 999. At interval 1, all 26 variable-rate frames and all 20 late-start frames decoded to the expected IDs, inclusive of the last. [Regression results](checks.txt) |
| 3 · Hard cut at frame 10 | The detector offered 0–9 and 10–19. At interval 4 both selected rows predicted six files. Scene 001 contained 0, 4, 8 and Scene 002 contained 10, 14, 18. Selecting only the second row wrote 10, 14, 18 to one fresh folder. [Suggestions](screens/suggestions.png) · [Preview](screens/both-preview.png) · [Both exported](screens/both-export.png) · [Second only](screens/second-export.png) |
| 4 · Overlap | Marked 0–8 and 4–12 independently, then selected both. Six predicted, six written. The folders contained 0, 4, 8 and 4, 8, 12. [App result](screens/overlap-export.png) · [Verified files](exports/overlap/) |
| 5 · Uninterrupted shot | The replacement clip produced one selectable range spanning 0–35,999. A separate shorter manual range, 0–39, predicted ten files at interval 4. [Whole clip](screens/uninterrupted.png) · [Shorter range](screens/uninterrupted-manual.png) |
| 6 · False cut during a flash | A ten-frame lighting change produced suggestions at 8 and 18. A manually marked 12–22 crossed the return to dark. Exporting just that row produced 12, 16 and 20 while the suggested rows remained available. [Source fixture](fixtures/README.md) · [Suggestions](screens/flash-suggestions.png) · [Manual result](screens/flash-corrected.png) |
| 7 · Failed, cancelled and superseded scans | Cancel displayed “Scene detection cancelled.” During a second active scan, Command-O replaced the gray clip with a blue clip of matching duration, dimensions and frame rate. The list cleared and the replacement scan reported “No cuts detected.” The scanner and view-model suites separately injected decoding failures and late completions after clear, reload and rescan. [Scanning](screens/scan-active.png) · [Cancelled](screens/scan-cancelled.png) · [Replacement](screens/replacement.png) · [Completed](screens/uninterrupted.png) |
| 8 · Unavailable export | Atlas read the Export button's disabled state with no selection and again with one selected scene and interval 0. Entering 4 and selecting both rows enabled Export. [No selection](screens/no-selection.png) · [Invalid interval](screens/invalid-interval.png) · [Valid selection](screens/both-preview.png) |
| 9 · Partial write failure | The headless grouped export test forced a write failure on frame 4 of 0, 4, 8. The result reported two written and one failed with the injected reason. The surviving PNGs decoded to 0 and 8, with a numbering gap and no partial file. The view model uses these totals for its completion message. [Regression results](checks.txt) · [Failure injection](../../../../scripts/tests/RangeExportTests.swift) |

A plain strip click sought to displayed frame 19 on the cut clip. Command-click added one capture at that position. [Seek](screens/seek.png) · [Capture](screens/capture.png)

## Reproduce the file comparison

From the repository root on macOS, run each command in the [verification transcript](checks.txt), or use this loop for the 18 exported PNGs.

```sh
evidence=docs/validation/range-export/acceptance
for run in both second manual overlap; do
  bash scripts/tests/run-range-output-check.sh \
    "$evidence/fixtures/$run.json" "$evidence/exports/$run" || exit 1
done
```

The two hard-cut exports shared a destination. Its three original folders were Scene 001, Scene 002 and Scene 001 (2). The evidence groups the files by export and stores the last folder as `exports/second/Scene 001` for the verifier. Their filenames and contents are preserved. The other exports each used an empty destination.

## Build and isolation

Built from checkout `5ecd801`, with app source last changed in `6c90a01`. Xcode used the checked-out project configuration, an empty DerivedData directory and the previously resolved packages, including the production WebP encoder.

```sh
xcodebuild -project 01_Project/ScreenshotFromVideos.xcodeproj \
  -scheme ScreenshotFromVideos -configuration Debug -destination 'platform=macOS,arch=arm64' \
  -derivedDataPath /private/tmp/stills-wave6.5YpwnI/dd \
  -clonedSourcePackagesDirPath /private/tmp/stills-wave1.Q5sSGl/dd/SourcePackages \
  -disableAutomaticPackageResolution -skipPackageUpdates 'CODE_SIGN_IDENTITY=-' build
```

Preserved artifact on this Mac: `/Users/simpro/ProgrammingProjects/1-macOS/StillsFromVideos/build/wave6/Stills From Video.app`. Version 1.0 (1000), ad-hoc signed. The adjacent build.log records the successful build. Strict signature verification passed. The running helper copy's executable and Debug code library matched the preserved artifact.

| Component | SHA-256 |
|---|---|
| Stills From Video | `e1fd46c807a6269b10400b75abfc82d55c549d4c75ddb63ce40d906fc2c84f75` |
| Stills From Video.debug.dylib | `6be4e4bf8ead7ff7bce6098dc5114995c69f18026c0ff9e5e76026d6fc4b15a4` |

Debug launch settings supplied only the fixture URLs, destination and replacement picker result. Scene detection, selection, stepping, cancellation, opening the replacement and export ran through the app controls. All fixture runs used the same build. The helper app closed, and the fixture copies and temporary export directories were removed. The separate v1.0 clean-account DMG check remains open.
