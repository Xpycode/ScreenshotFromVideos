# Wave 4 — combined candidate and acceptance preparation

Task 4.1; November 14, 2026. Coordinator owns integration, project generation, candidate and records. Fresh `media_harness` owns the three new harness files; fresh `harness_review` independently reviewed their readiness. This focused review is not Wave 5/task 5.1.

## Changes and validation

- Version metadata changed to **1.0.1 / 1010** in project.yml; Xcode project regenerated (generated project/Info.plist are ignored). CHANGELOG drafted from implemented fixes. No live appcast edit, release preparation, signing-key access or publication.
- All six focused runners and three existing regressions passed. [Initial commands/PIDs/statuses](checks-20261114T035925Z/results.json) retain every attempt. Formatter, containment, release stubs, pipeline, seek coalescer, viewport and renderer retry exited 0. Observation macro compiler restrictions blocked initial time-list/VM and job-state compilation; [approved retries](checks-authorized-20261114T040033Z/results.json) exited 0 (1,031 generator + 13 Manual assertions, 53 lifecycle assertions).
- [Initial build](build-20261114T035935Z/result.json) exited 74 because sandbox blocked system Swift package/compiler caches. [Approved build](build-authorized-20261114T040012Z/result.json) exited 0, BUILD SUCCEEDED. Raw logs and actual producer statuses retained. Only existing HelpMenu deprecated initializer and AppIntents metadata warnings remain.
- Strict deep codesign verification exited 0; [verification](codesign-verify.log), [signature](codesign-details.log), [artifact identity](artifact.json).
- Media harness compile-only passes Swift 6 strict concurrency with warnings as errors targeting macOS 15.0. Real codec/fixture/export execution was deliberately not run; that evidence belongs to E1.

## Effects and reproducibility

All regression suites inspected before running: standalone Swift executables, unique disposable compiler/filesystem roots, controlled decoders/metadata and no-op preferences for VM suites. Seek checks create empty players/in-memory composition with injected seeks; no media playback, app host, live preferences, clipboard or desktop controls. Release preparation suite copies scripts into unique temporary repositories and stubs external commands, including network/signing/notary tools. Only those copies run release.sh. No existing artifact removed.

XcodeGen/project.yml and generated project inspected: no custom build/startup hooks or app-hosted test targets. Build uses `build`, not `test`; app startup itself reads live preferences and initializes Sparkle, so it is excluded from headless checks. Only one Xcode build writer; all test runners use distinct scratch directories. Commands run from `/Users/sim/ProgrammingProjects/1-macOS/ScreenshotFromVideos`; exact build arguments and PIDs are in result JSON. Source base was `a47da57` plus this wave's version/changelog changes. Application Swift sources unchanged since Wave 3; accepted timestamp expression preserved.

## Candidate

Folder for Finder Go to Folder:
`/Users/sim/ProgrammingProjects/1-macOS/ScreenshotFromVideos/build/bug-fixes-1.0.1/DerivedData/Build/Products/Debug`

Open `Stills From Video.app`. Verified 2026-11-14T04:01:59.015674+00:00 on `MacBookPro.fritz.box`: version 1.0.1, build 1010, bundle ID `com.lucesumbrarum.ScreenshotFromVideos`, ad-hoc signature. Executable SHA-256 `c568384f06a5377e85bd366242ffe9f96320b003b2a216d4fe61ce28b12959f2`.

Candidate is persistent and Git-ignored, not transferred by Git. Preserved pre-fix artifact remains in `/Users/sim/ProgrammingProjects/1-macOS/ScreenshotFromVideos/build/timestamp-fix-20261114/DerivedData/Build/Products/Debug`.

Read-only process identification found PID 13296 running the pre-fix timestamp artifact. Automatic approval review rejected CUA inspection of that older instance, citing the project desktop-control boundary; no app inspection, quit or launch occurred. Fresh candidate launch remains pending. Approval question offered inspection, graceful idle-only replacement and exact executable verification; no answer is assumed. Manual alternative: quit older Stills From Video when idle, then open the exact candidate above. No session-owned app or live-state restoration obligation.

## E1 recipe and finite acceptance

[Acceptance checklist](../acceptance.md) covers original reconstruction versus actual Manual capture, fixture identity/timestamps, low-FPS UI, burn-in, cancellation/replacement, unsafe naming/error behavior and comparative short-clip performance. All E1 product/real-media cases remain not run; E2–E4 remain open.

Compile only (no encoder/decoder execution):

```bash
bash /Users/sim/ProgrammingProjects/1-macOS/ScreenshotFromVideos/scripts/tests/run-export-media-acceptance.sh --compile-only
```

Later E1 full headless batch (requires original clip at saved Desktop path):

```bash
bash /Users/sim/ProgrammingProjects/1-macOS/ScreenshotFromVideos/scripts/tests/run-export-media-acceptance.sh --run
```

Optional explicit fixture-only subset (does not waive original clip acceptance):

```bash
bash /Users/sim/ProgrammingProjects/1-macOS/ScreenshotFromVideos/scripts/tests/run-export-media-acceptance.sh --run --fixtures-only
```

Runner prints a unique absolute evidence directory under TMPDIR. Retain it before temporary cleanup. Fixtures are `two-seconds-30fps.mov` and `twelve-seconds-quarter-fps.mov` in that directory, with expected sample PTS manifests. Case folders contain exported PNGs and `frames.tsv` with requested/actual timestamps, frame IDs and pixel digests. `--original /absolute/path.mov` selects a different read-only original input; use the recorded clip for historical recovery acceptance.

Fixture pixels encode ordinal+1 in eight full-height black/white cells; presentation times are exact 20/600 or 2400/600 steps. ProRes 4444 encoding requires macOS encoder service access; real frame extraction requires AVFoundation/VideoToolbox decoder services. Sample tables and metadata are validated before export. Production TimeListGenerator, metadata, pipeline preflight/serial retry and ImageIO PNG writer execute unchanged. A real decoder wrapper around the production generator factory records actual PTS and decoded pixel digest. Exported PNGs must match decoded pixels; fixtures additionally require the expected distinct ordinal and exact actual PTS. Original images have no independent known pixel oracle: their digest comparison proves decoder-to-PNG fidelity only. User capture, burn-in, other output codecs and performance assessment are separate cases.

## Focused review

`harness_review` found missing durable numeric exit status in the new shell harness. The implementation agent was assigned to capture incoming EXIT status in a retained file/log while preserving producer failure and shell errexit. The coordinator also requested safe FPS bounds for optional original-clip reconstruction. Final disposition/compile evidence is recorded below. No review finding justifies passing unperformed E1 or Wave 5.

Final disposition: reviewer closed both exit-status and documentation findings after reading final files. Safe original FPS bounds also reviewed. [Compile log](harness-compile.log) and [retained zero exit](harness-compile-exit-status) match current source hashes. Coordinator injected a failing compiler stub in disposable PATH: runner and retained status both preserved 37 ([negative control](harness-status-negative.log)); no media executed. Shell syntax and whitespace checks passed. [Source SHA-256 manifest](source-sha256.json) identifies the final candidate inputs and harness. Task 4.1 complete; task 5.1 and E1–E4 remain open.
