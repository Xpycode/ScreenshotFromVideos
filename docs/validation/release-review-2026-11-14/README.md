# 1.0.1 pre-release review — 2026-11-14

User accepted the timestamp overlay fix and requested agent bug review before release.
Three fresh-context agents reviewed export/state, timing, and release machinery read-only.
No release was published and versions remain 1.0 / 1000. Proposed 1.0.1 build is 1010.

## Findings

| Priority | Finding | Evidence / disposition |
| --- | --- | --- |
| Blocker | Manual exports lose decodable frames | Exact original clip 9/12 reproduced; individual retries succeed 12/12. See original-clip evidence below. |
| Blocker | Valid low-frame-rate video crashes timecode display | `TimestampFormatter.swift:35–37` rounds 0.25 fps to zero and computes remainder by zero. Timing agent loaded generated 12s H.264 0.25-fps clip with production metadata loader, then reproduced SIGTRAP from production formatter. `Crash.swift`, `crash.log`; fix before release. |
| Should fix | End-of-clip request included in exports/counts | `TimeListGenerator.swift:22,28,34,55,59` includes exact duration. Two-second clip requests 0, 1, 2 seconds at one-second interval. Confirmed with real headless AVFoundation: a 60-frame, 2s/30fps fixture produces 61 every-frame requests; **Correction from plan review:** retained `frames.log` records 55 successes and six Cannot Decode failures: five interior requests plus the endpoint. It also records a shifted decode (requested 0.765s → actual 0.733333s). The original “first 60 decode” summary was inaccurate. At one-second spacing the endpoint returns actual 1.966667s (duplicate last frame). See `frames.log` / `ProbeFrames.swift`. This does not establish the cause of the user's three manual decode failures. |
| Should fix | Old export can overwrite new job state | `ExtractionViewModel.swift:193–202,275–287`: Unload cancels but immediately marks idle; old callbacks/completion can overwrite status and clear a subsequent job handle. Unload remains enabled. Reproduced in isolated harness compiling unchanged production view model with no-op preferences and continuation-controlled pipeline: cancelled A finishes while B suspended, resets busy/status, and subsequent cancel does not cancel B. See `Harness.swift`. UI not exercised. |
| Should fix | Filename pattern interpreted as a path | `ImageExportService.swift:42`, `FilenameTemplater.swift:65`: editable `../{counter}` can target parent directory; `foo/{counter}` may fail on missing subdirectory. Foundation URL resolution in `Harness.swift` confirms parent-folder escape; no image writes performed. |
| Release preparation | Release script destroys accepted build/evidence | `scripts/release.sh:64` removes whole `build/`, including accepted timestamp artifact. Use isolated release staging before running. |
| Release preparation | Version argument is not a version bump | `scripts/release.sh:22–25` only affects labels/names; bump `project.yml` to 1.0.1 / 1010 and validate built version. |
| Release preparation | Archive/export failure status swallowed | `scripts/release.sh:75–76,98–99` uses `|| true` and directory existence; require producer success. |
| Release preparation | Publish asset before appcast | Existing runbook pushes feed first, risking a temporary unavailable download. Publish/verify asset before live feed. |

## Validation

Existing inspected headless test scripts all exited 0:
- `bash scripts/tests/run-seek-coalescer-tests.sh`
- `bash scripts/tests/run-thumbnail-viewport-tests.sh`
- `bash scripts/tests/run-thumbnail-renderer-retry-tests.sh` (injected errors are expected assertions)

These suites do not cover the reproduced formatter crash or constitute release-artifact acceptance.
No app launch, desktop input, preference changes, signing-key access or production writes during review.
Website check unavailable through web tool; sandbox curl could not resolve host. Existing website and clean-account release gates are not closed by this review.
## Original clip: exact partial-export reproduction

User supplied `/Users/sim/Desktop/Screen Recording 2026-11-14 at 01.07.17.mov` (read-only). Production metadata: 8.608333s, nominal FPS 42.31884; 368 variable-rate samples. Reconstructed max-zoom requests from the twelve screenshot timecodes via frame indices / nominal FPS, then production TimeListGenerator: exactly 9 successes and the same 3 failures (03:07, 04:33, 05:34).

`results.log` and `followup.log` show fresh single-image retries recover all three with zero tolerance. Each failed request resolves to the same underlying sample as a preceding request. Minimal pair reproduces batch failure; sequential image(at:) calls on one generator succeed 12/12. Actual sample timestamps decode successfully; timescale conversion is not the cause of these three failures. Original in-memory request times were not preserved; reconstruction matches screenshot identities and exact failures.

**Release fix recommended:** bounded per-failure single-image retry, preserving requested labels, count/order and cancellation; or sequential image(at:) export. Do not silently deduplicate twelve queued timestamps into fewer outputs. This is now a reproduced export defect, separate from timestamp formatting and endpoint inclusion. No user source/image changes made.

Probes are evidence, not committed regression infrastructure. AVFoundation needed approved decoder-service access outside the sandbox. No app-hosted tests were used.

## Evidence correction — independent plan review

On November 14 the plan review compared the endpoint summary against the retained raw log. `frames.log` contains five interior failures (0.365, 0.731666…, 1.031666…, 1.465 and 1.531666… seconds) plus the 2.0s endpoint, not 60 successful interior decodes. Raw probe sources/logs are unchanged. This establishes the need to verify exact interval requests and intended sample identity, not just output count; the precise numerical mechanism remains to be characterized by regression tests. The original Manual 9/12 reproduction/recovery evidence remains separate. The one-second endpoint-duplicate observation above was reported by the original reviewer; its corresponding output is not in `frames.log` and must be revalidated by the new fixture runner.
