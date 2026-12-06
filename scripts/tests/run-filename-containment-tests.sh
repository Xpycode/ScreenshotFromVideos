#!/bin/bash
set -euo pipefail
project_root="$(cd "$(dirname "$0")/../.." && pwd)"
test_dir="$(mktemp -d "${TMPDIR:-/tmp}/filename-containment-tests.XXXXXX")"
trap 'rm -rf "$test_dir"' EXIT
# Headless Swift executable: no app host, defaults, network, or desktop control.
# All filesystem fixtures and compiler caches live in unique disposable roots.
swiftc -target "$(uname -m)-apple-macos15.0" -swift-version 6 -strict-concurrency=complete -warnings-as-errors \
    -module-cache-path "$test_dir/module-cache" \
    "$project_root/01_Project/ScreenshotFromVideos/Core/ExtractionPipeline.swift" \
    "$project_root/01_Project/ScreenshotFromVideos/Core/TimeListGenerator.swift" \
    "$project_root/01_Project/ScreenshotFromVideos/Core/VideoMetadataLoader.swift" \
    "$project_root/01_Project/ScreenshotFromVideos/Core/FrameExtractor.swift" \
    "$project_root/01_Project/ScreenshotFromVideos/Models/ExtractionRequest.swift" \
    "$project_root/01_Project/ScreenshotFromVideos/Models/RangeExportPlan.swift" \
    "$project_root/01_Project/ScreenshotFromVideos/Core/SourceFrameIndex.swift" \
    "$project_root/01_Project/ScreenshotFromVideos/Core/TimestampFormatter.swift" \
    "$project_root/01_Project/ScreenshotFromVideos/Services/FilenameTemplater.swift" \
    "$project_root/01_Project/ScreenshotFromVideos/Models/ExportFormat.swift" \
    "$project_root/01_Project/ScreenshotFromVideos/Services/ImageExportService.swift" \
    "$project_root/scripts/tests/FilenameContainmentTests.swift" \
    -o "$test_dir/filename-containment-tests"
"$test_dir/filename-containment-tests"
