#!/bin/bash
set -euo pipefail
root="$(cd "$(dirname "$0")/../.." && pwd)"
scratch="$(mktemp -d "${TMPDIR:-/tmp}/strip-selection-tests.XXXXXX")"
trap 'rm -rf "$scratch"' EXIT
# Headless strip model with an empty in-memory asset. One small local metadata fixture, no playback, app startup or preferences.
app="$root/01_Project/ScreenshotFromVideos"
swiftc -swift-version 6 -strict-concurrency=complete -warnings-as-errors \
    -module-cache-path "$scratch/cache" \
    "$app/Thumbnail/"{ThumbnailCache,ThumbnailRenderer,ThumbnailProvider,StripModel}.swift \
    "$app/Core/Media/MediaFrame.swift" \
    "$app/Core/"{TimestampFormatter,VideoMetadataLoader}.swift \
    "$root/scripts/tests/StripSelectionTests.swift" -o "$scratch/tests"
"$scratch/tests" "$root/scripts/tests/fixtures/ntsc61.mp4"
