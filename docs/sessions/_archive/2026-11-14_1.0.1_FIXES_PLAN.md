# 1.0.1 bug-fix implementation plan

**Status:** selected Wave 5 scope complete; awaiting external acceptance. **Progress:** 8/8 tasks complete across five waves.
**External acceptance:** E1 product/real-media acceptance, E2 clean-account release artifact, E3 About Website, E4 publication/update verification remain open.
Unchecked tasks are pending unless explicitly marked implemented-unverified or blocked. This plan owns task status and evidence; `TASKS.md` retains the finding mapping and unrelated backlog.

## Goal and scope

Fix the five reproduced export/timing/state defects and harden release preparation for Stills From Video 1.0.1 (build 1010), preserving the user-accepted timestamp overlay fix. The initial November 14 request authorized planning with agents and web research; the subsequent “Please execute wave 1” request authorized tasks 1.1–1.3 only. No implementation, build, version bump, commit, app control or publication occurred during planning.

Journey: load a valid clip → choose Interval or capture Manual requests → export into the selected folder → receive the expected chronologically named images with matching timecode overlays, or an honest partial-failure/cancellation message. Release preparation must preserve accepted artifacts and produce verifiable output without publishing it.

Source requirements/evidence: [saved review and probes](docs/validation/release-review-2026-11-14/README.md), [accepted timestamp fix](docs/sessions/2026-11-14.md#timestamp-acceptance), [captured findings](TASKS.md#101-findings--plan-mapping). The original review, not a new run, established the 9/12 failure, retry recovery, formatter crash and stale-job race. Independent plan review also found that `frames.log` records 55 successes and six failures (five interior plus endpoint), contrary to the original summary; see the corrected evidence note. File count alone is therefore insufficient interval acceptance. Probe sources are evidence, not existing regression suites.

Excluded: thumbnail performance/drag behavior, broader VFR/sample-index redesign, drop-frame timecode, new controls, settings, multi-hour optimization, portal implementation in another repository, automatic release. Preserve prior v1.0 closeout evidence and open gates.

## Acceptance criteria and design decisions

- All twelve valid original Manual requests export, even when two requests resolve to the same underlying sample. Requested timestamps determine labels; actual decode time does not replace them. Preserve accepted overlay formatting and the millisecond `{seconds}` token.
- Export processes the sorted request list serially via async `image(at:)`; at most one fresh-generator retry per failed decode. This is supported by the saved 12/12 sequential probe and avoids dependence on batch callback ordering or retaining a batch of full-resolution images. No wider tolerance or silent sample deduplication. Retry only decode failures, never cancellation or a write failure.
- Request indices are assigned before decode. Numbering uses the request ordinal (gaps remain for permanent failures), so retries/failures cannot rename subsequent requests. Progress counts each terminal request once. Noncancelled outcome satisfies written + failed = total; cancelled work never reports success.
- Valid request range is `0 <= time < duration`, including after conversion to CMTime. The count preview and generation use the same boundary rules. Exact-end Manual captures are rejected with existing status text, not queued then silently discarded. Existing requested-time deduplication remains; distinct requests mapping to the same decoded frame remain distinct. Manual insertion currently deduplicates exact CMTime while export deduplicates within 1 ms; reconciling that pre-existing near-equal queue/count discrepancy is outside this endpoint fix. Do not silently normalize the whole manual list or change that policy.
- For finite `0 < fps < 1`, timecode is elapsed whole seconds with `FF = 00`: at 0.25 fps and 4 seconds, `00:00:04:00`; absolute frame number remains 1. Preserve existing nominal non-drop labels for fps >= 1. Invalid/nonfinite/unrepresentable inputs return existing zero-form defaults without trapping. This is an explicit proposed policy, not an Apple timecode standard.
- A cancelled/unloaded job cannot change a newer job's progress, status, errors, exported URLs, busy flag or cancellation handle.
- Expanded filenames are single nonempty components. Reject slash, colon, NUL/control characters, `.` and `..`; reject rather than silently rewrite user patterns. Validate expanded results, including `{name}`, and ensure the final candidate's parent is the selected output folder. Preserve Unicode, ordinary spaces, token behavior and collision suffixing. Fail invalid patterns before image writes using the existing error/status surface. Do not claim protection against a hostile process racing filesystem changes.
- Release preparation uses unique staging, propagates producer failure, preserves logs, and verifies configured/archived/exported identity and version. Live feed publication follows public asset verification.

## Schedule, ownership and interfaces

Execute using `/Users/sim/ProgrammingProjects/0-DIRECTIONS/__DIRECTIONS/commands/execute.md`. Fresh task contexts receive this plan, project instructions, evidence and exact ownership. Wave 1 uses fresh implementation agents with exclusive ownership; coordinator owns Git and integration. At most three child agents run concurrently; more ready work can queue.

Repository root: `/Users/sim/ProgrammingProjects/1-macOS/ScreenshotFromVideos`.
Source paths below beginning `Core/`, `App/`, `Services/` or `UI/` are under `01_Project/ScreenshotFromVideos/`. All command examples run from the repository root.

Coordinator owns tracking docs, `01_Project/project.yml`, generated Xcode project, `CHANGELOG.md`, integration evidence, and shared build/package-resolution resources. Agents use distinct temporary test directories. No concurrent Xcode builds or project regeneration. No task edits another owner's file without transfer recorded here.

Stable interfaces: retain `ExtractionPipeline.run`, `Progress`, `Outcome`, and TimeListGenerator's public signatures where possible. Task 1.2 introduces a throwing validated destination helper and updates its pipeline caller before 2.2 takes pipeline ownership. Task 2.1 finishes Manual insertion changes before 3.1 takes view-model ownership. No dependency cycles; tasks within each wave have disjoint writes. Later work may start as soon as its named prerequisites are integrated, without waiting on unrelated tasks.

New test commands below are deliverables to create, not commands already present or already passed. Each harness must exercise production logic, establish a failing regression before fixing it, compile with Swift 6 strict concurrency where applicable, and isolate files/defaults. No app host, live preferences, network, signing keys or UI in unit/shell harnesses. Inspect effects before running tests under the master's `34_testing.md`.

## Tasks

### Wave 1 — independent foundations

- [x] **1.1 — Safe low-FPS formatting**
  - Dependencies / external gates: none.
  - Owns: `Core/TimestampFormatter.swift`, `UI/RightPaneView.swift` existing FPS hint only, `scripts/tests/TimestampFormatterTests.swift`, `scripts/tests/run-timestamp-formatter-tests.sh`.
  - Implement the sub-1-FPS policy above; guard nonfinite FPS, unsafe Int conversions/products and overflow in all formatter helpers. Preserve existing >=1-FPS labels. Show a fractional FPS rather than misleading “0 fps” in the existing interval hint; no control/layout changes.
  - Success: 0.25, 0.49, 0.5, 0.99, 1, 23.976, 29.97, 30, 42.31884 and 59.94 cases; minute/hour transitions; invalid times/FPS and overflow-sized inputs do not trap. Existing screenshot labels and milliseconds remain unchanged. Shared formatter serves preview, list, names and burn-in.
  - Backpressure: `bash scripts/tests/run-timestamp-formatter-tests.sh`.

- [x] **1.2 — Confine generated names to the selected folder**
  - Dependencies / external gates: none. Reads existing formatter; does not require 1.1.
  - Owns: `Services/FilenameTemplater.swift`, `Services/ImageExportService.swift`, `Core/ExtractionPipeline.swift` validation/caller wiring only, `scripts/tests/FilenameContainmentTests.swift`, `scripts/tests/run-filename-containment-tests.sh`.
  - Add typed filename-component validation at the destination boundary; preflight expanded names before decode/writes. Retain those exact expanded basenames by request ordinal for decoding/writing; do not re-expand date/time tokens later. Update caller for throwing validation while preserving the dirty accepted overlay line. Revalidate collision candidates. Keep normal suffix behavior; detect existing entries including dangling symlinks rather than treating them as unused filenames.
  - Interface: document throwing helper and errors for 2.2; public pipeline outcome shape unchanged. Existing view-model catch/status text reports invalid pattern, with no new UI.
  - Success: `../{counter}`, absolute paths, `foo/{counter}`, empty/dot names, forbidden characters and unsafe source-name expansion produce no image writes anywhere. Unicode and normal tokens work; collision suffixes stay inside the selected folder. Disposable filesystem tests cover valid symlinked output-folder selection, existing file/symlink collisions and parent containment.
  - Backpressure: `bash scripts/tests/run-filename-containment-tests.sh`; test production validation and destination construction, with all writes inside a unique disposable fixture root.

- [x] **1.3 — Make release preparation fail safely**
  - Dependencies / external gates: none; actual signing/notarization remains E2.
  - Owns: `scripts/release.sh`, `docs/RELEASE.md`, `docs/sparkle-signing.md`, `scripts/tests/run-release-preparation-tests.sh` and its isolated stubs/fixtures.
  - Use unique `build/release-staging/<version>-<build>-<unique>/` paths. Remove whole-build-directory deletion. Preserve previous staging and accepted timestamp artifact. Retain complete logs and producer exit status; do not accept a leftover directory as proof of success. Successful commands with no filtered output must still pass.
  - Version argument asserts configured marketing version; validate marketing/build/bundle identity in both archive and exported app before packaging. Gate artifact promotion on successful notarization/stapling/signing. Save a draft appcast item in staging; never publish from preparation.
  - Update runbook to publish/upload the exact asset, download its public enclosure URL, verify byte count and SHA-256 against the signed local DMG, then publish the live feed. Reconcile obsolete Mac/key/profile claims with recorded current state, without reading secrets. Avoid silently overwriting a prior release artifact.
  - Success: stubbed archive/export failure with plausible directories stops downstream actions; version/identity mismatch, notarization/signing failure and missing/wrong download fail closed. Two runs get different staging paths. A sentinel in accepted `build/` survives success/failure. Harness runs only in a disposable repository copy and uses stubs for external commands; it never invokes the current live release script against this workspace.
  - Backpressure: `bash -n scripts/release.sh`; `bash scripts/tests/run-release-preparation-tests.sh`. Public-download verification may be a separate documented command/helper covered by the stubbed harness; it must gate feed publication in the runbook.

### Wave 2 — request boundaries and ordered recovery

- [x] **2.1 — Exclude the clip endpoint consistently**
  - Dependencies: 1.1 (timing policy). External gates: none for deterministic tests; real-media proof in E1.
  - Owns: `Core/TimeListGenerator.swift`, `Core/VideoMetadataLoader.swift` finite-value validation only if needed, `App/ExtractionViewModel.swift` Manual insertion only, `scripts/tests/TimeListGeneratorTests.swift`, `scripts/tests/ManualCaptureBoundaryTests.swift`, `scripts/tests/run-time-list-generator-tests.sh`.
  - Apply half-open semantics before and after timescale conversion, guard nonfinite/unsafe arithmetic, retain O(1) interval-count calculation consistent with generated requests. Derive interval times from request ordinals with explicit rational/tick rounding semantics, avoiding floating-point undershoot at exactly representable frame boundaries; for 30 fps at scale 600, request i must equal i*20 ticks. Characterize the current conversion defect with a failing production test rather than assuming its precise floating-point cause. Do not scan all video samples or clamp the endpoint to an invented final-frame time. Reject Manual captures that are at the endpoint either before or after scale-600 conversion via existing status text. Keep finite positive fractional metadata FPS intact.
  - Success: 2s/1s => `[0,1]`; 2s/30fps/every-frame => 60; 12s/0.25fps => `[0,4,8]`; short/nonmultiple durations, just-below/exact/above endpoint, scale-600 rounding, invalid values and manual sorting/deduplication are covered. `count == times.count` across boundary cases. For the 2s/30fps fixture assert all 60 exact request values i*20/600, not only length; include the interior positions associated with saved failures (indices 11, 22, 31, 44 and 46). Fractional-rate cases must follow a documented ordinal/rounding rule without changing Manual request labels or sample deduplication. Capture path cannot visibly queue a known-invalid endpoint. All twelve original valid reconstructed requests survive.
  - Backpressure: `bash scripts/tests/run-time-list-generator-tests.sh`; the same runner must compile and run `ManualCaptureBoundaryTests.swift` against the production view model with no-op Preferences and controlled pipeline stubs, no AVPlayer/app startup.

- [x] **2.2 — Recover decodable frames in stable order**
  - Dependencies: 1.1 and 1.2; consumes validated destination interface. External gates: none for injected tests; original clip proof in E1.
  - Owns: `Core/ExtractionPipeline.swift`, `Core/FrameExtractor.swift` only if a narrow decoder seam is needed, `scripts/tests/ExtractionPipelineTests.swift`, `scripts/tests/run-extraction-pipeline-tests.sh`.
  - Replace batch iteration with sequential async single-image requests and a maximum of one fresh-generator retry on a decode failure. Reuse the normal generator only within its own job; retry generator is also job-local. Copy transform/tolerance configuration. Never widen tolerance. Keep only bounded full-resolution images in memory.
  - Register cancellation for each active generator, check cancellation before/after awaits, before each write, and before final success. Handle cancellation between generator creation and cancellation-handler registration. Do not swallow cancellation as a frame failure or retry it. Retain already written files.
  - Preserve request ordinal/time across retries, burned-in labels, `{seconds}` and filename preflight. Count failures only after retry exhaustion; preserve write failures and honest totals. Maintain the existing Progress/Outcome interface for 3.1.
  - Success: recoverable and permanent decode failures, cancellation during normal/retry decode and after final decode, write failure, repeated underlying samples, chronology/numbering, exactly-once progress and totals pass controlled tests. Add an integrated preflight test using controlled expanded names: a later invalid name yields zero decoder/writer calls, and date/time expansions retained at preflight are used unchanged when writing. No unbounded retry/reorder buffers. Original probe supports this choice but does not replace testing integrated production pipeline.
  - Backpressure: `bash scripts/tests/run-extraction-pipeline-tests.sh` with injected decoder/writer at narrow seams, retaining production loop. During E1 compare the same representative 30s–2min clip/request list on the preserved pre-fix artifact and candidate on the same Mac. Record full artifact/clip paths, request count, format/overlay settings, elapsed time and successful output count (a faster incomplete export is not equivalent). Have the user assess any material slowdown; performance acceptance remains open until that assessment, without inventing a numeric threshold or expanding concurrency speculatively.

### Wave 3 — lifecycle integration

- [x] **3.1 — Isolate export-job state**
  - Dependencies: 2.1 and 2.2 (view-model ownership released; final pipeline contract). External gates: none.
  - Owns: `App/ExtractionViewModel.swift`, `scripts/tests/ExtractionJobStateTests.swift`, `scripts/tests/run-extraction-job-state-tests.sh`.
  - Give each launch an identity; guard every progress/result/error/completion mutation by current identity. Invalidate identity before cancellation/reset on unload or replacement. Clear old handles without losing the successor's handle. Preserve normal cancellation reporting for the current job, and do not let invalidated work resurrect exported URLs. Check cancellation again on the receiving task before publishing a successful current-job outcome, covering cancellation after the pipeline’s final check but before main-actor delivery.
  - Success: promote saved continuation-controlled Harness.swift scenario into repeatable production-view-model coverage: cancel/unload A, start B, deliver A progress/success/error/cancellation, assert B state and cancel handle unchanged; then cancel B and prove it receives cancellation. Include rapid clear/start and current-job success/failure, plus current-job cancellation after the pipeline returns success but before the view model publishes it; that case must report cancellation, never Done. No sleeps for race assertions; no real preferences/player/clipboard/Finder calls.
  - Backpressure: `bash scripts/tests/run-extraction-job-state-tests.sh`.

### Wave 4 — coordinator integration

- [x] **4.1 — Validate the combined candidate and prepare version metadata**
  - Dependencies: 1.1, 1.2, 1.3, 2.1, 2.2, 3.1. External gates: none for source/headless/build checks; E1–E4 remain separate.
  - Owns: coordinator project resources above, `docs/validation/bug-fixes-1.0.1/` integration report and finite acceptance checklist; `scripts/tests/ExportMediaFixtures.swift`, `scripts/tests/ExportMediaAcceptance.swift`, and `scripts/tests/run-export-media-acceptance.sh`. These are a headless, explicitly invoked fixture-generation/real-export harness with disposable output, not app-hosted tests. Change `project.yml` to 1.0.1 / 1010 only here, regenerate project and draft CHANGELOG from actual fixes. Do not edit live appcast.
  - Backpressure: all six new focused runners; existing `bash scripts/tests/run-seek-coalescer-tests.sh`, `bash scripts/tests/run-thumbnail-viewport-tests.sh`, `bash scripts/tests/run-thumbnail-renderer-retry-tests.sh`; `(cd 01_Project && xcodegen generate)`; `xcodebuild -project 01_Project/ScreenshotFromVideos.xcodeproj -scheme ScreenshotFromVideos -configuration Debug -derivedDataPath build/bug-fixes-1.0.1/DerivedData CODE_SIGN_IDENTITY=- build`; `codesign --verify --deep --strict 'build/bug-fixes-1.0.1/DerivedData/Build/Products/Debug/Stills From Video.app'`.
  - Success: actual exit statuses/logs retained; built plist reads 1.0.1/1010 and expected bundle ID. No old artifact deleted. Inspect startup/build scripts before execution; use unique logs and serialize shared resources. Fresh runnable handoff follows current user permissions and master `reference/log/app-handoff.md`; tests do not grant UI or app-hosted-test permission. Create a reproducible fixture recipe for the 2s/30fps and 12s/0.25fps clips with deterministic per-frame pixel identifiers and known presentation timestamps; the saved probes only read historical temporary fixtures and do not generate them. The acceptance runner must invoke production request generation/export, record requested/actual timestamps and verify encoded output frame identity; retain fixture creation commands and decoder-service requirements. Harness execution and real-media evidence belong to E1; creating it does not pass E1. E1 checklist is ready and linked, not marked passed.

### Wave 5 — independent review

- [x] **5.1 — Review integrated correctness and release safeguards**
  - Dependencies: 4.1. External gates: none for code review; no substitute for E1–E4.
  - Owns: `docs/validation/bug-fixes-1.0.1/review.md`; source corrections return to original owner, coordinated serially.
  - Independent fresh-context reviewer checks final diff/evidence for timing conversion boundaries, ordering/counts, cancellation registration, stale state writes, filename path escape, destructive staging, swallowed producer status and publication order. Review preservation of the original dirty timestamp change.
  - Success/backpressure: written findings with file references/disposition, no unresolved in-scope correctness defect, affected regression checks rerun after fixes. Build rerun if source changed. No fixed speculative review loop; review closure and build evidence do not imply manual acceptance.

## External checks and release boundary

These checks do not block unrelated implementation. No release is authorized by this planning request or by a later implementation-only `/execute`.

- [ ] **E1 — Real-media and product acceptance.** Depends on 4.1/5.1; requires original read-only clip `/Users/sim/Desktop/Screen Recording 2026-11-14 at 01.07.17.mov`, regenerated low-FPS/endpoint fixtures and user availability for UI checks. If original is unavailable, deterministic tests continue but original-clip recovery stays unverified. Generate disposable fixtures using the new retained recipe, using saved probes only as diagnostic references; never modify the original. Run `bash scripts/tests/run-export-media-acceptance.sh` after inspecting its effects and obtaining any decoder-service access required by the environment; save its real exit status and logs.
  - A: original twelve reconstructed Manual requests → 12 readable images, chronological request labels/count, including all three former failures. User repeats actual Manual workflow; distinguish reconstructed headless evidence from real captured requests.
  - B: 2s/30fps fixture → 60 every-frame outputs with the 60 expected distinct frame identifiers in order, requests i*20/600 and matching decoded sample timestamps; two correct frames at 1s spacing, matching preview; no interior shifted/duplicated frame and no exact-end decode request. Sixty readable files alone do not pass. Attempt capture at clip end → no extra queued endpoint. 12s/0.25fps fixture loads/displays/exports three expected frames without crash.
  - C: Manual and Interval burn-in match preview/list/filename frame timecode, including fractional nominal rate; `{seconds}` unchanged. Check existing FPS hint.
  - D: start/cancel/unload/reload/start and cancel again → current job remains in control; permanent decode/write errors remain honest. Invalid `../{counter}` → visible error, no files outside or inside output; ordinary naming and collisions work.
  - Save actual artifact path/version, commands/results, output counts, failed-case evidence and short-clip timing. Complete only when every case passed or the user approves a scoped deferral recorded with its effect on E2/E4; unapproved missing evidence stays open; no old user “works” response closes these new cases.
- [ ] **E2 — Signed artifact and clean-account smoke.** Depends on E1 and 5.1 plus later release-preparation authorization and signing/notary availability. Run hardened preparation in dedicated staging; verify Developer ID signature, notarization acceptance and stapled ticket, version 1.0.1/1010, then install exact DMG on a clean account and run both Interval and Manual counts/error reporting. Retain existing v1.0 smoke gate until matching evidence identifies which artifact was tested.
- [ ] **E3 — About Website.** Existing independent gate: `https://apps.lucesumbrarum.com/stillsfromvideo` must resolve with intended content, or removal needs its own scoped change. Portal work lives in AppWebsites; not part of these fixes. Its current live state was not verified in this planning pass.
- [ ] **E4 — Authorized publication/update.** Depends on E1–E3 and explicit later release authorization. Record release source/artifact identity; publish asset before feed, download and verify bytes/hash, validate appcast version/length/signature against that exact DMG, then publish feed. Verify installed 1.0 can update to 1.0.1 in an authorized test account. No credential retrieval or live service changes during planning/implementation tests.

## Research and rationale

Three read-only planning agents reviewed timing, export/state/filename behavior, and release machinery against repository source and saved probes on 2026-11-14. Coordinator reconciled shared-file ownership and selected serial request decoding over appending retries to a batch.

- Apple recommends asynchronous image generation and documents single-image `image(at:)`. Zero before/after tolerances request frame-accurate generation at a decoding cost. Serial requests plus a bounded fresh retry are our evidence-based design choice, not an Apple guarantee that retries always succeed. [Creating images from a video asset](https://developer.apple.com/documentation/avfoundation/creating-images-from-a-video-asset)
- Cancellation cancels pending generation; it does not protect application state from late completions. Per-job identity guards are therefore an application responsibility. [Apple cancellation API](https://developer.apple.com/documentation/avfoundation/avassetimagegenerator/cancelallcgimagegeneration())
- Sparkle specifies signature/length for the archive and maps internal build to `sparkle:version`, marketing version to `sparkle:shortVersionString`. Asset-before-feed ordering is our reliability requirement derived from the enclosure referring to a public download, not a quoted Sparkle sequencing rule. [Sparkle publishing](https://sparkle-project.org/documentation/publishing/)
- Notarization and stapling belong to distribution validation and remain separate from ad-hoc debug validation. [Apple notarization](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution)

## Independent plan review

Three fresh-context agents reviewed timing, export/state and schedule/release contracts on November 14 at the user’s request. The coordinator verified findings against retained source/logs and repaired the plan. See [review findings and dispositions](docs/validation/plan-review-2026-11-14.md). Task IDs, eight-task count, five-wave schedule and unperformed acceptance gates remain unchanged. This is planning evidence, not implementation or test completion.

## Blocked work and next action

Waves 1–5 (tasks 1.1–5.1) are complete. The November 14 “Please execute wave 5” request selected task 5.1 only. Fresh `integrated_review` found no unresolved in-scope correctness defects; no source corrections or regression/build reruns were needed. [Independent review](docs/validation/bug-fixes-1.0.1/review.md) and [current source/artifact identity checks](docs/validation/bug-fixes-1.0.1/wave-5-evidence.json) support review closure. E1–E4 remain open, so this plan stays active. Next is the finite E1 real-media/user acceptance batch under its own scope. Candidate launch remains pending from Wave 4; no app control or publication occurred.

## Execution log

| Wave / task IDs | Assignments or serial reason | Validation / evidence | Commits or exception | Remaining gates / next action |
|---|---|---|---|---|
| 1 / 1.1–1.3 | Fresh `formatter`, `containment`, `release` in parallel; coordinator integration/Git; independent `wave1_review` | All three focused runners and shell/whitespace checks passed; [evidence and review](docs/validation/bug-fixes-1.0.1/wave-1/README.md) | `e108c2a` maps to 1.1, 1.2, 1.3; prior accepted overlay deliberately remains uncommitted | E1–E4 open; selected scope complete; 2.1/2.2 ready next |
| 2 / 2.1–2.2 | Fresh `boundaries` and `ordered_decode` in parallel; coordinator adapted obsolete containment assertions and owned Git/tracking; independent `wave2_review` | 1031 generator + 13 production-VM checks; pipeline suite and integrated containment passed; [evidence/review](docs/validation/bug-fixes-1.0.1/wave-2/README.md) | `eb04c0c` maps to 2.1 and 2.2, including preserved prior accepted overlay expression in refactored loop | E1–E4 open; selected scope complete; 3.1 ready next |
| 3 / 3.1 | Fresh `job_state` implementation, independent `wave3_review`; coordinator integration/Git | 53 lifecycle checks, 1031 generator + 13 Manual checks; review finding corrected; [evidence/review](docs/validation/bug-fixes-1.0.1/wave-3/README.md) | `1b78cec` maps to 3.1 | E1–E4 open; selected scope complete; 4.1 ready next |
| 4 / 4.1 | Fresh `media_harness`, narrow independent `harness_review`; coordinator project/version/build/checklist/Git | Nine regression runners pass; build/signature/version pass; media harness compile and failure-status control pass; [evidence](docs/validation/bug-fixes-1.0.1/wave-4/README.md), [acceptance](docs/validation/bug-fixes-1.0.1/acceptance.md) | `dc9bc23` maps to 4.1; local only | E1–E4 open; 5.1 ready; candidate launch pending blocked older-app inspection |
| 5 / 5.1 | Fresh `integrated_review`; coordinator evidence identity/tracking/Git | [Independent integrated review](docs/validation/bug-fixes-1.0.1/review.md): no unresolved in-scope findings; 39 source hashes and candidate executable match Wave 4; prior validation reused | Wave 5 review/records commit (task mapping by commit subject: `Complete Wave 5 integrated review and acceptance handoff`) | E1–E4 open; next E1 finite acceptance; no source change, build, app launch or publication |
