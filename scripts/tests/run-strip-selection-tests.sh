#!/bin/bash
set -euo pipefail
root="$(cd "$(dirname "$0")/../.." && pwd)"
scratch="$(mktemp -d "${TMPDIR:-/tmp}/strip-selection-tests.XXXXXX")"
trap 'rm -rf "$scratch"' EXIT
# Headless strip model (MediaFrameIndex for exact MKV cells comes from FrameSource.swift) with an empty in-memory asset. One small local metadata fixture, no playback, app startup or preferences.
app="$root/01_Project/ScreenshotFromVideos"
swiftc -target "$(uname -m)-apple-macos15.0" -swift-version 6 -strict-concurrency=complete -warnings-as-errors \
    -module-cache-path "$scratch/cache" \
    "$app/Thumbnail/"{ThumbnailCache,ThumbnailRenderer,ThumbnailProvider,StripModel}.swift \
    "$app/Core/Media/"{MediaFrame,FrameSource}.swift \
    "$app/Core/"{TimestampFormatter,VideoMetadataLoader,SourceFrameIndex}.swift \
    "$root/scripts/tests/StripSelectionTests.swift" -o "$scratch/tests"
"$scratch/tests" "$root/scripts/tests/fixtures/ntsc61.mp4"
