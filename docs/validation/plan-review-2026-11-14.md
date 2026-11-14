# Independent implementation-plan review — 2026-11-14

User requested another agent review of the prepared 1.0.1 plan. Three fresh-context agents independently inspected the plan against production source, retained probes, release tooling and workflow constraints. Coordinator checked the evidence and revised documentation only. No implementation, build, test, app control, credential access, commit or release was performed.

## Findings and dispositions

| Priority | Finding | Evidence | Resolution |
|---|---|---|---|
| High | File-count-only interval acceptance can pass with wrong/duplicate frames. | `release-review-2026-11-14/frames.log`: 55 successes, five interior decode failures plus endpoint failure; requested 0.765s returns actual 0.733333s. Production TimeListGenerator converts floating interval values to scale 600. | Task 2.1 now requires exact ordinal/tick requests for the 30fps fixture and regression characterization of conversion undershoot. E1 requires 60 intended distinct frame identifiers and actual sample timestamps, not merely 60 files. Corrected the saved README's inaccurate “first 60 decode” summary; raw logs unchanged. Precise numerical cause is not yet experimentally isolated. |
| Medium | Fixture recreation was promised without a retained generator. | Saved Probe.swift and ProbeFrames.swift read historical temporary media; they do not generate it. | Task 4.1 explicitly owns a deterministic fixture generator and production-export acceptance runner; real decoder execution/evidence remains E1. |
| Medium | Current-job cancellation can arrive after pipeline success but before result delivery. | ExtractionViewModel.swift reports the returned outcome unconditionally; pipeline-only cancellation tests cannot close the receiving-task window. | Task 3.1 now requires a receiving-task cancellation check and a controlled delivery-window regression. |
| Medium | An “explicitly recorded” acceptance deferral did not identify who could approve it. | E2/E4 depend on E1; recording a missing case alone must not advance release. | E1 now requires a user-approved scoped deferral and explicit effect on E2/E4. Missing unapproved evidence remains open. |
| Low | Helper tests alone cannot prove all filenames are checked before any output. | Existing production pipeline calculates names after decode; preflight is planned wiring. | Task 2.2 adds an integrated late-invalid-expanded-name case with zero decoder/writer calls and verifies retained date/time expansions. |
| Low | Performance comparison had no reproducible workload or acceptance basis. | Task 2.2 previously referred only to “unusable” short clips. | Specify same Mac, clip/request list, full baseline/candidate paths, format/overlay, elapsed time and successful output counts. User assesses material slowdown; no invented numerical target. |
| Low | “Existing deduplication” masks differing queue/export policies. | View model deduplicates exact CMTime; TimeListGenerator deduplicates within 1ms before conversion. | Explicitly retain this pre-existing near-equal-request queue/count discrepancy outside the endpoint fix. Do not silently normalize the whole manual list or claim a universal queue-count match. |

## Schedule and scope result

No cycle or simultaneous shared-source ownership conflict found. Task 1.2 hands pipeline ownership to 2.2; 2.1 hands view-model ownership to 3.1. Shared Xcode resources stay coordinator-owned. Release-script stubs remain isolated from real signing/notarization/publication. E1–E4 remain open and distinct from implementation completion.

Eight task IDs and five waves are unchanged; 0/8 implemented. Wave 1 is dependency-ready, awaiting an execution request. The new fixture deliverables make existing acceptance executable; they do not add a product feature. Broader VFR/sample-index and near-equal manual deduplication changes remain excluded.

Targeted timing reviewer verification confirmed the exact-grid/identity requirements, fixture ownership, evidence correction and explicit deduplication boundary address its findings without a new timing/test-feasibility conflict. Targeted export reviewer verification confirmed the cancellation-delivery and integrated preflight findings are addressed with no introduced conflict. This review validates the plan's coverage, not the application's behavior.
