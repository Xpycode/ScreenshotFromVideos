#!/bin/bash
# Direct-MKV task 3.1: the view model, strip model, exact thumbnail provider and file-type rules
# for indexed (MKV) clips, driven by in-memory fakes. Headless: no media stack, window or app
# startup. Copy writes a private named pasteboard (released at exit), never the general one.
# The executable's unique name is its private defaults domain, removed at exit.
set -euo pipefail
root="$(cd "$(dirname "$0")/../.." && pwd)"
scratch="$(mktemp -d "${TMPDIR:-/tmp}/indexed-clip-view-model-tests.XXXXXX")"
trap 'rm -rf "$scratch"' EXIT
app="$root/01_Project/ScreenshotFromVideos"
tests="$root/scripts/tests"
executable="$scratch/IndexedClipViewModelTests-$(uuidgen)"
swiftc -target "$(uname -m)-apple-macos15.0" -swift-version 6 -strict-concurrency=complete \
    -module-cache-path "$scratch/cache" \
    "$app/Models/"{RangeExportPlan,ExtractionRequest,ExportFormat}.swift \
    "$app/Core/"{SourceFrameIndex,SceneScan,SequentialFrameReader,ExtractionPipeline,GroupedExtractionPipeline,FrameExtractor,TimeListGenerator,TimeListGenerator+Indexed,TimestampFormatter,VideoMetadataLoader,AVFrameSource}.swift \
    "$app/Services/"{SceneOutputFolder,FilenameTemplater,ImageExportService}.swift \
    "$app/App/"{ExtractionViewModel,Preferences}.swift \
    "$app/Thumbnail/"{SeekCoalescer,ThumbnailCache,ThumbnailRenderer,ThumbnailProvider,StripModel,ExactThumbnailProvider}.swift \
    "$app/Core/Media/"{MediaFrame,MediaBackend,PlaybackController,FrameSource,OrdinalSelection,AVPlaybackController}.swift \
    "$app/UI/FilePickers.swift" \
    "$tests/"{WebPEncoderStub,RangeExportTestSupport,IndexedClipViewModelTests}.swift -o "$executable" \
    2> "$scratch/compile.log" || { grep -v DeprecatedDeclaration "$scratch/compile.log" | grep -E "error" -A3; echo "FAIL: compile"; exit 1; }
status=0
"$executable" || status=$?
defaults delete "$(basename "$executable")" >/dev/null 2>&1 || true
exit "$status"
