#!/bin/bash
set -euo pipefail
project_root="$(cd "$(dirname "$0")/../.." && pwd)"
test_dir="$(mktemp -d "${TMPDIR:-/tmp}/scene-scan-tests.XXXXXX")"
trap 'rm -rf "$test_dir"' EXIT
# Standalone decoder and authored disposable movies. No app entry point.
swiftc -O -swift-version 6 -strict-concurrency=complete -module-cache-path "$test_dir/module-cache" \
    "$project_root/01_Project/ScreenshotFromVideos/Core/SourceFrameIndex.swift" \
    "$project_root/01_Project/ScreenshotFromVideos/Core/SceneScan.swift" \
    "$project_root/01_Project/ScreenshotFromVideos/Core/Media/MediaFrame.swift" \
    "$project_root/01_Project/ScreenshotFromVideos/Core/Media/FrameSource.swift" \
    "$project_root/scripts/tests/NumberedMovieFixture.swift" \
    "$project_root/scripts/tests/SceneDetectionFixture.swift" \
    "$project_root/scripts/tests/SceneDetectionProbe.swift" \
    "$project_root/scripts/tests/SceneScanTests.swift" \
    -o "$test_dir/scene-scan-tests"
"$test_dir/scene-scan-tests" "$test_dir" "$project_root/docs/validation/scene-detection/screen-library-flash.mp4"
