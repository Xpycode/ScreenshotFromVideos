#!/bin/bash
# Native AVFrameSource and the FrameSource-based export and scene-scan paths, headless.
# Authors disposable numbered movies; no app host, preferences, network or signing.
set -euo pipefail
root="$(cd "$(dirname "$0")/../.." && pwd)"
scratch="$(mktemp -d "${TMPDIR:-/tmp}/frame-source-tests.XXXXXX")"
trap 'rm -rf "$scratch"' EXIT
app="$root/01_Project/ScreenshotFromVideos"
tests="$root/scripts/tests"
swiftc -target "$(uname -m)-apple-macos15.0" -swift-version 6 -strict-concurrency=complete -warnings-as-errors \
    -module-cache-path "$scratch/cache" \
    "$app/Models/"{RangeExportPlan,ExtractionRequest,ExportFormat}.swift \
    "$app/Core/"{SourceFrameIndex,SceneScan,SequentialFrameReader,ExtractionPipeline,GroupedExtractionPipeline,FrameExtractor,TimeListGenerator,TimestampFormatter,VideoMetadataLoader,AVFrameSource}.swift \
    "$app/Core/Media/"{MediaFrame,FrameSource}.swift \
    "$app/Services/"{SceneOutputFolder,FilenameTemplater,ImageExportService}.swift \
    "$tests/"{WebPEncoderStub,NumberedMovieFixture,SceneDetectionFixture,SceneDetectionProbe,RangeExportTestSupport,FrameSourceTests}.swift \
    -o "$scratch/frame-source-tests"
"$scratch/frame-source-tests" "$scratch"
