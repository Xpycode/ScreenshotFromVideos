#!/bin/bash
# Backend-neutral frame keys and MKV ordinal selection (Core/Media), headless.
# Usage: bash scripts/tests/run-media-selection-tests.sh [evidence-parent-dir]
# Steps: typecheck all Core/Media files as the app compiles them, then build and run the tests.
# Both use Swift 6 language mode, complete strict concurrency and warnings as errors.
# No app host, media reads, AVPlayer, network or signing.
set -euo pipefail
repo_root="$(cd "$(dirname "$0")/../.." && pwd)"
parent="${1:-${TMPDIR:-/tmp}}"
mkdir -p "$parent"
run_dir="$(mktemp -d "$parent/media-selection-tests.XXXXXX")"
printf 'Evidence: %s\n' "$run_dir"
app="$repo_root/01_Project/ScreenshotFromVideos"
tests="$repo_root/scripts/tests"
media=("$app/Core/Media/"{MediaFrame,MediaBackend,PlaybackController,FrameSource,OrdinalSelection}.swift)
# FrameSource converts to the native index shape, so the existing SourceFrameIndex compiles alongside.
support=("$app/Core/SourceFrameIndex.swift")
flags=(-target "$(uname -m)-apple-macos15.0" -swift-version 6 -strict-concurrency=complete -warnings-as-errors
       -module-cache-path "$run_dir/module-cache")
{ date -u; printf 'cwd=%s\ncommand=bash scripts/tests/run-media-selection-tests.sh\n' "$repo_root"; swiftc --version; } \
  > "$run_dir/manifest.log" 2>&1

# Core/Media must stay free of AVFoundation (CoreMedia only for the CMTime bridge).
if grep -n '^import AVFoundation\|^import AVKit' "${media[@]}" > "$run_dir/imports.log"; then
  cat "$run_dir/imports.log"; echo "FAIL: AVFoundation imported in Core/Media"; exit 1
fi

set +e
swiftc -typecheck "${flags[@]}" "${media[@]}" "${support[@]}" > "$run_dir/typecheck.log" 2>&1
typecheck_status=$?
cat "$run_dir/typecheck.log"
printf 'typecheck_exit=%s\n' "$typecheck_status" >> "$run_dir/manifest.log"
if [ "$typecheck_status" -ne 0 ]; then echo "FAIL: Core/Media typecheck"; exit "$typecheck_status"; fi

executable="$run_dir/MediaSelectionTests-$(uuidgen)"
swiftc "${flags[@]}" "${media[@]}" "${support[@]}" "$tests/MediaSelectionTests.swift" -o "$executable" \
  > "$run_dir/compile.log" 2>&1
compile_status=$?
cat "$run_dir/compile.log"
printf 'compiler_exit=%s\n' "$compile_status" >> "$run_dir/manifest.log"
if [ "$compile_status" -ne 0 ]; then echo "FAIL: test compile"; exit "$compile_status"; fi

"$executable" > "$run_dir/results.log" 2>&1
result_status=$?
cat "$run_dir/results.log"
printf 'test_exit=%s\n' "$result_status" >> "$run_dir/manifest.log"
exit "$result_status"
