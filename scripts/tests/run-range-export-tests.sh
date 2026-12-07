#!/bin/bash
set -euo pipefail
root="$(cd "$(dirname "$0")/../.." && pwd)"
scratch="$(mktemp -d "${TMPDIR:-/tmp}/range-export-tests.XXXXXX")"
trap 'rm -rf "$scratch"' EXIT
# Standalone process with disposable fixtures and output. No app startup or preferences.
app="$root/01_Project/ScreenshotFromVideos"
tests="$root/scripts/tests"
swiftc -swift-version 6 -strict-concurrency=complete -module-cache-path "$scratch/cache" \
    "$app/Models/"{RangeExportPlan,ExtractionRequest,ExportFormat}.swift \
    "$app/Core/"{SourceFrameIndex,SceneScan,SequentialFrameReader,ExtractionPipeline,GroupedExtractionPipeline,FrameExtractor,TimeListGenerator,TimestampFormatter,VideoMetadataLoader,AVFrameSource}.swift \
    "$app/Core/Media/"{MediaFrame,FrameSource}.swift \
    "$app/Services/"{SceneOutputFolder,FilenameTemplater,ImageExportService}.swift \
    "$tests/"{WebPEncoderStub,NumberedMovieFixture,RangeExportTestSupport,RangeExportTests}.swift \
    -o "$scratch/export-tests"
"$scratch/export-tests" "$scratch"
