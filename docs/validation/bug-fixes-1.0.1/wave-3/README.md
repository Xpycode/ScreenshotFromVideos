# Wave 3 validation — November 14, 2026

Task 3.1 complete in source commit `1b78cec` on `fix/1.0.1-wave-1`. [Active plan](../../../../IMPLEMENTATION_PLAN.md) now has 6/8 tasks complete; E1–E4 remain open.

## Implementation and effects

Fresh implementation context `job_state` owned the view model and new harness; coordinator inspected integration, ran existing boundary coverage, and owns tracking/Git. Independent fresh context `wave3_review` reviewed the final diff and evidence.

Export UUIDs guard progress, success, error and final cleanup. Clear/replacement detach identity before cancelling and cannot resurrect exported URLs or clear a successor handle. Current-job success checks cancellation on the receiving task. Progress consults the owning job's cancellation state, including callbacks delivered from another task. Internal read-only task access lets tests await exact completion without sleeps or changing ownership.

Independent review found that replacement loading could permit export of the old source and later clobber its status. The correction uses an observed load identity: export is blocked while loading; clear/replacement invalidate pending results; only the current load may publish or release the loading gate. No controls or layout changed.

All commands ran from `/Users/sim/ProgrammingProjects/1-macOS/ScreenshotFromVideos`. Harnesses are standalone headless Swift 6 executables with strict concurrency and warnings-as-errors. Unique temporary copied sources/caches and no-op preferences; controlled pipeline and metadata continuations. No app host, AVPlayer startup, real media decoding, clipboard, Finder, network service or live profile writes. The new runner retains producer compile/test exit statuses. Observation macro compilation required auto-reviewed sandbox escalation; initial sandbox compiler failure is not product failure evidence. Coordinator fetched remote history (ahead 4 / behind 0 before this wave); no push. Codex has no reliable other-session detector; coordinator was sole Git driver.

## Checks and retained evidence

- `TMPDIR=/tmp bash scripts/tests/run-extraction-job-state-tests.sh`: original behavior with only the read-only task observation seam failed 18/37 checks, compiler exit 0/test exit 1: [RED](job-red/results.log), [manifest](job-red/manifest.log).
- Expanded suspended-loading cases reproduced the review finding: 4/53 failures, compiler exit 0/test exit 1: [loading RED](loading-red/results.log).
- Final same command: 53 checks passed, compiler/test exit 0: [GREEN](job-green/results.log), [manifest](job-green/manifest.log). Covers stale A progress/success/error/cancellation after B starts, preserved B cancellation, clear without successor, repeated rapid clear/start, cancelled current progress, normal/partial/total failure, receiver cancellation after the pipeline's final-check boundary, suspended replacement load, stale cleared loads, and competing loads. Continuations establish order; exact task handles establish completion; no race sleeps or polling.
- `bash scripts/tests/run-time-list-generator-tests.sh`: coordinator reran after final correction, exit 0, 1,031 generator + 13 production-VM Manual checks: [generator](boundaries-green/TimeListGenerator.results.log), [Manual](boundaries-green/ManualCaptureBoundary.results.log), [manifest](boundaries-green/manifest.log).
- `bash -n scripts/tests/run-extraction-job-state-tests.sh` and working/staged `git diff --check`: exit 0.
- [Source hashes](source-sha256.txt) identify final reviewed source/tests. Temporary final job evidence: `/tmp/extraction-job-state-tests.lSH4nE`; baseline `/tmp/extraction-job-state-tests.VIn0xS`; loading regression `/tmp/extraction-job-state-tests.urofbK`.

## Independent review disposition and limits

Reviewer closed the loading interleaving finding after inspecting corrected guards, deterministic tests and final hash-matched evidence; no remaining in-scope correctness finding. Reviewer did not independently rerun tests. Metadata tests deliberately return controlled failures to avoid AVPlayer creation; successful-load guards were reviewed statically. Pipeline return hook cancels after its final-check boundary before receiver publication; no real decoder timing is inferred.

No full app build, project regeneration, version bump, app launch, merge or release. Wave 4 task 4.1 is ready for a later execution request. Original-clip recovery/performance, successful real-media loading, UI acceptance and E1–E4 remain unverified. Prior accepted timestamp overlay remains preserved.
