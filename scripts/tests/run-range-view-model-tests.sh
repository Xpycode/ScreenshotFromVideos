#!/bin/bash
set -euo pipefail
root="$(cd "$(dirname "$0")/../.." && pwd)"
scratch="$(mktemp -d "${TMPDIR:-/tmp}/range-view-model-tests.XXXXXX")"
trap 'rm -rf "$scratch"' EXIT
# The CLI name is also its private defaults domain. Each run cleans its own domain and files.
# No app startup or windows. The test pauses a stub WebP writer inside a synchronous export.
app="$root/01_Project/ScreenshotFromVideos"
tests="$root/scripts/tests"
executable="$scratch/RangeViewModelTests-$(uuidgen)"
swiftc -swift-version 6 -strict-concurrency=complete -module-cache-path "$scratch/cache" \
    "$app/Models/"{RangeExportPlan,ExtractionRequest,ExportFormat}.swift \
    "$app/Core/"{SourceFrameIndex,SceneScan,SequentialFrameReader,ExtractionPipeline,GroupedExtractionPipeline,FrameExtractor,TimeListGenerator,TimestampFormatter,VideoMetadataLoader,AVFrameSource}.swift \
    "$app/Core/Media/"{MediaFrame,FrameSource}.swift \
    "$app/Services/"{SceneOutputFolder,FilenameTemplater,ImageExportService}.swift \
    "$app/App/"{ExtractionViewModel,Preferences}.swift "$app/Thumbnail/SeekCoalescer.swift" \
    "$app/Core/Media/"{MediaFrame,MediaBackend,PlaybackController,FrameSource,OrdinalSelection,AVPlaybackController}.swift \
    "$tests/"{NumberedMovieFixture,RangeExportTestSupport,RangeViewModelTests,RangeSceneWorkflowTests}.swift -o "$executable"
mkdir "$scratch/output"
"$executable" "$scratch/output"
