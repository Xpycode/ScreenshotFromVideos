#!/bin/bash
set -euo pipefail
repo_root="$(cd "$(dirname "$0")/../.." && pwd)"
run_dir="$(mktemp -d "${TMPDIR:-/tmp}/extraction-job-state-tests.XXXXXX")"
printf 'Evidence: %s\n' "$run_dir"
src="$repo_root/01_Project/ScreenshotFromVideos"
# Headless, production VM with no-op Preferences, failing metadata stub and controlled pipeline.
# No app host, AVPlayer startup, defaults, clipboard, Finder, media or image IO.
for file in Core/TimeListGenerator.swift Core/TimestampFormatter.swift App/ExtractionViewModel.swift Models/ExtractionRequest.swift Models/ExportFormat.swift Services/FilenameTemplater.swift; do
 cp "$src/$file" "$run_dir/"
done
cp "$repo_root/scripts/tests/ExtractionJobStateTests.swift" "$run_dir/"
{ date -u; printf 'cwd=%s\ncommand=bash scripts/tests/run-extraction-job-state-tests.sh\n' "$repo_root"; shasum -a 256 "$run_dir/"*.swift; swiftc --version; } > "$run_dir/manifest.log"
set +e
swiftc -swift-version 6 -strict-concurrency=complete -warnings-as-errors -module-cache-path "$run_dir/module-cache" "$run_dir/"*.swift -o "$run_dir/ExtractionJobStateTests" > "$run_dir/compile.log" 2>&1
compile_status=$?
cat "$run_dir/compile.log"
printf 'compiler_exit=%s\n' "$compile_status" >> "$run_dir/manifest.log"
if [ "$compile_status" -ne 0 ]; then exit "$compile_status"; fi
"$run_dir/ExtractionJobStateTests" > "$run_dir/results.log" 2>&1
result_status=$?
cat "$run_dir/results.log"
printf 'test_exit=%s\n' "$result_status" >> "$run_dir/manifest.log"
exit "$result_status"
