# Wave 1 validation — November 14, 2026

Selected scope complete: tasks 1.1–1.3 of the [active plan](../../../../IMPLEMENTATION_PLAN.md). Source commit `e108c2a` on `fix/1.0.1-wave-1`. The prior accepted overlay edit remains in the working tree intentionally; it was preserved during testing and excluded from the new source commit.

## Assignments and effects

Fresh contexts: `formatter` (1.1), `containment` (1.2), `release` (1.3), followed by independent `wave1_review`. Coordinator reviewed diffs, integrated fixes, checked shell syntax/whitespace, and owns Git/tracking. All commands ran from `/Users/sim/ProgrammingProjects/1-macOS/ScreenshotFromVideos`.

Tests were headless, with unique temporary compiler caches/filesystem fixtures. No app startup, defaults, clipboard, desktop control, credentials, real signing/notarization or release network calls. Release scripts ran exclusively in disposable repository copies, with external tools stubbed. The original accepted build was not touched. No full Xcode build, version bump, push or publication occurred.

## Executed checks

- `bash scripts/tests/run-timestamp-formatter-tests.sh`: RED exit 1 on original production 0.5 FPS/4s behavior; GREEN exit 0, 93 checks, Swift 6 strict concurrency/warnings-as-errors. Includes sub-1 rates, invalid/overflow inputs, nominal rates, transitions, original twelve screenshot labels and unchanged milliseconds. [RED logs](formatter-red/results.log), [GREEN logs](formatter-green/results.log), [manifest](formatter-green/manifest.log).
- `bash scripts/tests/run-filename-containment-tests.sh`: RED exit 1, ten failed assertions including an actual traversal PNG in the disposable root; GREEN exit 0 with strict Swift 6/warnings-as-errors. Tests production validation, image writer, collisions, dangling symlinks, selected symlink folder, Unicode/tokens, and duplicate request-ordinal consumption. Production pipeline/collaborators compile. [RED](containment/red.log), [GREEN](containment/green.log), [effects](containment/effects.txt).
- `bash scripts/tests/run-release-preparation-tests.sh`: RED failed after original script deleted its disposable accepted-artifact sentinel. GREEN harness passed archive/export exact exit propagation (37/38), code-sign/notary/staple/sign failures, four archive/export identity mismatches, version mismatch, rejected notary status, malformed/wrong-length signature, successful silent producers, unique staging and no-overwrite including dangling symlink, missing/wrong/valid public download. Full per-case output retained in `release-red/` and `release-green/`; fixtures and stage logs remain in the temporary directories below.
- `bash -n scripts/release.sh scripts/verify-release-download.sh scripts/tests/run-release-preparation-tests.sh`: exit 0. `git diff --check` and staged whitespace check: exit 0.

Temporary original evidence: `/var/folders/ly/b2sk443n0hq1_z9mgf4q8f4w0000gn/T/timestamp-formatter-tests.qNI3K7` (RED), sibling `timestamp-formatter-tests.tkzNf1` (GREEN); `/tmp/filename-containment-evidence-5tvh4d0p`; `/var/folders/ly/b2sk443n0hq1_z9mgf4q8f4w0000gn/T/release-preparation-tests-iuyjqctc` (RED), sibling `release-preparation-tests-we00e7qz` (GREEN). Durable logs above do not depend on those temporary directories surviving.

## Independent review and dispositions

Read-only reviewer checked formatter arithmetic/nominal labels, preserved overlay, preflight retention, containment/symlink behavior, producer status, identity/notary/signature checks, exclusive promotion, download verification and publication order. No unresolved in-scope correctness findings.

- P2: equal requested timestamps initially reused the first ordinal's basename. Fixed with `ExtractionPipeline.RequestOrdinals`, consuming a distinct matching ordinal on either success or failure; deterministic regression added and containment suite rerun successfully.
- P3: `hashlib.file_digest` required undeclared Python 3.11. Replaced with streaming SHA-256; final release harness passed.

## Interface and limits

`FilenameTemplater.validateComponent(_:)` throws `FilenameValidationError`. `ImageExportService.validatedURL(folder:basename:ext:)` validates component and canonical parent; `nextAvailableURL` now throws and uses `lstat` to reserve existing entries logically, including dangling symlinks. This is not protection against a hostile concurrent filesystem mutation.

Pipeline preflights all names and retains `basenames` by request ordinal before generator creation. Task 2.2 should use `basenames[ordinal]` directly in the sequential loop and retire the temporary batch `RequestOrdinals` adapter. Integrated zero-decoder/writer preflight proof and frozen date/time test belong to 2.2.

UI hint appearance is not visually tested; full app build/integration is task 4.1. Real-media/product acceptance and all E1–E4 gates remain open. No headless/stub result establishes real service or product acceptance. Next authorized scope ended at Wave 1; Wave 2 tasks 2.1 and 2.2 are ready for a later request.
