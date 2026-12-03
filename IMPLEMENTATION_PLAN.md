# Scene detection discovery and frame selector

Approved December 3, 2026 · 0 of 3 tasks complete · User acceptance open.

## Goal and acceptance

Make scene detection visible from the mode selector and verify that the thumbnail outline follows the displayed frame. The [spec](specs/scene-detection-discovery.md) defines the UI states, exact export and selector checks. The published v1.0 export checklist is independent.

## Wave 1 — Establish the baseline and improve discovery

- [ ] **1.1 · Check the selector on the existing scene-detection build.** No task prerequisite. Use the preserved app at `/Users/simpro/ProgrammingProjects/1-macOS/StillsFromVideos/build/wave6/Stills From Video.app`. Match its executable and Debug library to the [accepted build hashes](docs/validation/range-export/acceptance/README.md). Both the release and this build report 1.0 (1000).
  - Owns the selector findings. Use the [numbered clip](docs/validation/v1.0-dmg-smoke/tagged-source/numbered.mp4) and the last two spec rows. Record the running path, mode, input gesture, target and actual footer/counter/outline values. Capture the settled state. A selector stuck on 0 with a moving footer is a reproduction.
  - Run the check in the helper when available. For direct user input, open the exact candidate on the user’s account. A user reproduction there takes precedence over a helper-only pass. If a gesture cannot be exercised, record which one is pending.
  - If reproduced, own the smallest verified correction in the thumbnail/player observation or seek path, starting with `ThumbnailStripView.swift`. Re-run the failing sequence and `bash scripts/tests/run-seek-coalescer-tests.sh`. If it passes on the baseline, retain the evidence and skip the repair. If results are inconclusive, carry the open check to user acceptance.
- [ ] **1.2 · Expose the scene workflow.** No task prerequisite or external gate after plan approval. Owns `UI/RightPaneView.swift` (mode label) and `UI/RangeInspector.swift` (first action, status and cancellation). Keep the existing mode value, controls and detection action. Verify the mode label and button at the minimum inspector width, before and after indexing, including keyboard access.
  - Build the Debug app with the project settings below. Run `bash scripts/tests/run-range-view-model-tests.sh`. Inspect the visible control states and activate Detect scenes in the helper. Capture the resulting screen.

The two tasks have independent source ownership. Use distinct build directories. Coordinate access to the shared helper and leave the baseline bundle intact.

## Wave 2 — Verify the build for handoff

- [ ] **2.1 · Test the combined candidate.** Depends on 1.2 and the recorded outcome of 1.1, including any reproduced defect and its correction. No external gate for the helper check. The coordinator owns the build, evidence and project trackers.
  - From the project root, build with `xcodebuild -project 01_Project/ScreenshotFromVideos.xcodeproj -scheme ScreenshotFromVideos -configuration Debug -destination 'platform=macOS,arch=arm64' -derivedDataPath "$candidateDD" 'CODE_SIGN_IDENTITY=-' build`, using a fresh directory for `candidateDD`. Preserve the exact app in a new project build folder. Record its path and executable and Debug library hashes.
  - Repeat the selector sequence on the candidate. Exercise Detect scenes on [cut.mov](docs/validation/range-export/acceptance/fixtures/cut.mov), verify the six-file export in an empty destination, and check manual marking and single-range adjustment. Check scan cancellation on a clip long enough to cancel. Retain the screenshot and file-verifier result. Run `bash scripts/tests/run-range-output-check.sh docs/validation/range-export/acceptance/fixtures/both.json "$outputFolder"` against the fresh export.

## User acceptance

**E1 · Direct use on the user’s account.** After 2.1, open the verified candidate for the user and confirm its running path. Starting in Interval, ask the user to find scene detection, then try the gesture that originally left the outline at frame 0. Record discovery and selector results separately. An unresolved selector mismatch keeps this gate open. E1 gates completion and can wait while independent build or helper work proceeds.

## Execution log

December 3 — Plan drafted. The preserved baseline’s two binary hashes match the December 2 acceptance record. The selector sequence on that build and the proposed UI await verification.
