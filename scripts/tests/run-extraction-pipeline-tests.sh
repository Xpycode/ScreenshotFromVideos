#!/bin/bash
set -euo pipefail
project_root="$(cd "$(dirname "$0")/../.." && pwd)"
test_dir="$(mktemp -d "${TMPDIR:-/tmp}/extraction-pipeline-tests.XXXXXX")"
echo "Evidence: $test_dir"
# Headless executable, controlled decoder/writer/metadata, no app host, network,
# defaults or UI. Production validation uses only the unique temporary fixture.
# Preserve compiler output and test results even when a command fails.
exec 3>&1
trap 'cat "$test_dir/results.log" >&3' EXIT
run_tests() {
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
    "$project_root/scripts/tests/ExtractionPipelineTests.swift" \
    -o "$test_dir/extraction-pipeline-tests"
"$test_dir/extraction-pipeline-tests"
}
run_tests > "$test_dir/results.log" 2>&1
