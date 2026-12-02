#!/bin/bash
set -euo pipefail
project_root="$(cd "$(dirname "$0")/../.." && pwd)"
test_dir="$(mktemp -d "${TMPDIR:-/tmp}/range-index-tests.XXXXXX")"
trap 'rm -rf "$test_dir"' EXIT
# Standalone AVFoundation test process. All numbered movies and compiler output
# are disposable. No application startup, preferences or user media.
swiftc -swift-version 6 -strict-concurrency=complete -module-cache-path "$test_dir/module-cache" \
    "$project_root/01_Project/ScreenshotFromVideos/Core/SourceFrameIndex.swift" \
    "$project_root/01_Project/ScreenshotFromVideos/Models/RangeExportPlan.swift" \
    "$project_root/scripts/tests/NumberedMovieFixture.swift" \
    "$project_root/scripts/tests/RangeIndexTests.swift" \
    -o "$test_dir/range-index-tests"
"$test_dir/range-index-tests" "$test_dir"
