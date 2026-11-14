#!/bin/bash
set -euo pipefail
repo_root="$(cd "$(dirname "$0")/../.." && pwd)"
run_dir="$(mktemp -d "${TMPDIR:-/tmp}/time-list-tests.XXXXXX")"
printf 'Evidence: %s\n' "$run_dir"
src="$repo_root/01_Project/ScreenshotFromVideos"
# Headless executables with no-op Preferences and a pipeline stub that traps if called.
# No app host, AVPlayer creation, defaults, media reads, network, or signing.
for file in Core/TimeListGenerator.swift Core/VideoMetadataLoader.swift Core/TimestampFormatter.swift App/ExtractionViewModel.swift Models/ExtractionRequest.swift Models/ExportFormat.swift Services/FilenameTemplater.swift; do
 cp "$src/$file" "$run_dir/"
done
cp "$repo_root/scripts/tests/TimeListGeneratorTests.swift" "$repo_root/scripts/tests/ManualCaptureBoundaryTests.swift" "$run_dir/"
# Shared model dependency for the standalone generator suite.
printf 'enum OverlayPosition: String { case bottomLeft, bottomRight, topLeft, topRight }\n' > "$run_dir/OverlayPosition.swift"
{ date -u; printf 'cwd=%s\ncommand=bash scripts/tests/run-time-list-generator-tests.sh\n' "$repo_root"; shasum -a 256 "$run_dir/"*.swift; swiftc --version; } > "$run_dir/manifest.log"
common=("$run_dir/TimeListGenerator.swift" "$run_dir/ExtractionRequest.swift" "$run_dir/ExportFormat.swift" "$run_dir/FilenameTemplater.swift" "$run_dir/TimestampFormatter.swift")
final_status=0
for suite in TimeListGenerator ManualCaptureBoundary; do
 sources=("${common[@]}" "$run_dir/${suite}Tests.swift")
 if [ "$suite" = TimeListGenerator ]; then sources+=("$run_dir/OverlayPosition.swift"); else sources+=("$run_dir/VideoMetadataLoader.swift" "$run_dir/ExtractionViewModel.swift"); fi
 set +e
 swiftc -swift-version 6 -strict-concurrency=complete -warnings-as-errors -module-cache-path "$run_dir/module-cache" "${sources[@]}" -o "$run_dir/$suite" > "$run_dir/$suite.compile.log" 2>&1
 compile_status=$?
 cat "$run_dir/$suite.compile.log"
 printf '%s compiler_exit=%s\n' "$suite" "$compile_status" >> "$run_dir/manifest.log"
 if [ "$compile_status" -ne 0 ]; then final_status=$compile_status; continue; fi
 "$run_dir/$suite" > "$run_dir/$suite.results.log" 2>&1
 result_status=$?
 cat "$run_dir/$suite.results.log"
 printf '%s test_exit=%s\n' "$suite" "$result_status" >> "$run_dir/manifest.log"
 if [ "$result_status" -ne 0 ]; then final_status=$result_status; fi
 set -e
done
exit "$final_status"
