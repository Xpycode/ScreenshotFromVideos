#!/bin/bash
set -euo pipefail
repo_root="$(cd "$(dirname "$0")/../.." && pwd)"
run_dir="$(mktemp -d "${TMPDIR:-/tmp}/timestamp-formatter-tests.XXXXXX")"
# Headless production-source executable; no app host, defaults, network, or signing.
# Keep source snapshots, compiler cache and raw results for both red and green evidence.
printf 'Evidence: %s\n' "$run_dir"
cp "$repo_root/01_Project/ScreenshotFromVideos/Core/TimestampFormatter.swift" "$run_dir/"
cp "$repo_root/scripts/tests/TimestampFormatterTests.swift" "$run_dir/"
{
    date -u
    printf 'cwd=%s\ncommand=bash scripts/tests/run-timestamp-formatter-tests.sh\n' "$repo_root"
    shasum -a 256 "$run_dir/"*.swift
    swiftc --version
} > "$run_dir/manifest.log"
set +e
swiftc -swift-version 6 -strict-concurrency=complete -warnings-as-errors \
    -module-cache-path "$run_dir/module-cache" \
    "$run_dir/TimestampFormatter.swift" "$run_dir/TimestampFormatterTests.swift" \
    -o "$run_dir/tests" > "$run_dir/compile.log" 2>&1
compile_status=$?
cat "$run_dir/compile.log"
printf 'compiler_exit=%s\n' "$compile_status" >> "$run_dir/manifest.log"
if [ "$compile_status" -ne 0 ]; then exit "$compile_status"; fi
"$run_dir/tests" > "$run_dir/results.log" 2>&1
result_status=$?
cat "$run_dir/results.log"
printf 'test_exit=%s\n' "$result_status" >> "$run_dir/manifest.log"
exit "$result_status"
