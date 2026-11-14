# Wave 2 validation — November 14, 2026

Selected scope complete: tasks 2.1–2.2 of the [active plan](../../../../IMPLEMENTATION_PLAN.md), source commit `eb04c0c` on `fix/1.0.1-wave-1`. The prior user-accepted timestamp overlay expression is preserved and included in this commit because the export loop was refactored around it. No uncommitted overlay patch remains.

## Assignments and effects

Fresh contexts: `boundaries` (2.1), `ordered_decode` (2.2), then read-only `wave2_review`. Coordinator inspected integration, replaced obsolete batch-ordinal containment assertions with coverage in the pipeline suite, reran containment, and owns Git/tracking. Commands ran from `/Users/sim/ProgrammingProjects/1-macOS/ScreenshotFromVideos`.

Tests compile standalone production-code harnesses with Swift 6 complete concurrency checking and warnings-as-errors. Unique temporary caches/fixtures; no app startup, AVPlayer creation, live preferences, clipboard, UI control, network media reads or real video decoding. Manual harness uses no-op Preferences and an extraction stub that traps if called; pipeline harness injects metadata, decoding and writing while retaining the production request/preflight/retry/accounting loop. Containment writes disposable PNGs only. No full app build, project regeneration, version bump, push or publication. Remote fetch succeeded; branch was ahead 2 / behind 0 before source commit. Coordinator was sole Git driver; Codex has no reliable other-session detector.

## Executed checks

- `bash scripts/tests/run-time-list-generator-tests.sh`: original production RED exit 1 exposed one-tick undershoots at 30fps indices 11, 22, 23, 31, 44 and 46, extra endpoint and invalid Manual insertion. Final GREEN exit 0: 1,031 generator and 13 production-view-model checks. Covers all exact 30fps request values, fractional ordinal rounding, short/sub-tick clips, independent enumeration comparison, invalid/unsafe inputs, original twelve reconstructed requests and preserved sorting/deduplication. [RED](boundaries-red/TimeListGenerator.results.log), [Manual RED](boundaries-red/ManualCaptureBoundary.results.log), [GREEN](boundaries-green/TimeListGenerator.results.log), [Manual GREEN](boundaries-green/ManualCaptureBoundary.results.log), [manifest](boundaries-green/manifest.log).
- `bash scripts/tests/run-extraction-pipeline-tests.sh`: RED exit 1 against the serial-loop seam before adding retry (not against the unchanged original batch implementation); final GREEN exit 0. Covers recoverable/permanent decode errors, write failures without retries, request numbering gaps, repeated underlying samples, requested overlays/milliseconds, exact tolerance, progress/totals, late-invalid preflight with zero decoder/writer calls, and frozen names. Cancellation tests cover suspended normal/retry decoders using continuation handshakes, factory-registration races, final decode, before write, final progress and cancellation errors. [RED](pipeline-red/results.log), [GREEN](pipeline-green/results.log).
- `bash scripts/tests/run-filename-containment-tests.sh`: coordinator integration run exit 0 against final combined sources; [result](containment.log). Obsolete RequestOrdinals-specific assertions retired because production now directly indexes requests; repeated-sample/ordinal behavior is covered by the pipeline suite.
- `bash -n scripts/tests/run-time-list-generator-tests.sh scripts/tests/run-extraction-pipeline-tests.sh scripts/tests/run-filename-containment-tests.sh`: exit 0. Working-tree and staged `git diff --check`: exit 0.

Boundary harness initial sandbox compilation could not launch Observation macros; auto-reviewed escalation allowed the isolated headless test. Pipeline runner development hit a `/dev/fd` sandbox limitation and then a self-reading log trap; the agent stopped only its owned logging process, fixed the runner and retained clean RED/GREEN evidence. These harness failures are not product failures or passing evidence. No application process was controlled.

Original temporary GREEN evidence: `/var/folders/ly/b2sk443n0hq1_z9mgf4q8f4w0000gn/T/time-list-tests.OC6hgF` and `/var/folders/ly/b2sk443n0hq1_z9mgf4q8f4w0000gn/T/extraction-pipeline-tests.YvI1Wf`. Durable logs here survive temporary cleanup; [source hashes](source-sha256.txt) identify reviewed source/tests.

## Independent review and remaining scope

`wave2_review` read final production/test changes and retained logs; independently ran whitespace checking. No in-scope correctness defect found. Reviewed O(1) half-open interval count, exact ordinal grid, pre/post-conversion rejection, Manual dedup preservation, finite metadata, bounded decode-only retry, cancellation registration, terminal accounting, retained preflight names and accepted timecode overlay. Reviewer did not independently execute test suites or build the app.

Manual endpoint rejection uses the existing `statusMessage` surface; there was no existing rejection string, so concise text was added without a control or layout change. Interval times round ordinal-derived ticks to nearest, ties away from zero; Manual queue retains original CMTime values and the pre-existing exact queue / 1ms export dedup distinction. Arithmetic outside the representable half-tick range is rejected.

Task 3.1 owns late/stale view-model result delivery; it remains pending. Full candidate build/version preparation is 4.1. E1 real-media recovery, frame identity, performance and product acceptance, plus E2–E4, remain open. Controlled tests do not prove original-clip 12/12 or visual behavior.
