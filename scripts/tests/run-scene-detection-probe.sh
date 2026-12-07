#!/bin/bash
set -euo pipefail
project_root="$(cd "$(dirname "$0")/../.." && pwd)"
test_dir="$(mktemp -d "${TMPDIR:-/tmp}/scene-detection-probe.XXXXXX")"
trap 'rm -rf "$test_dir"' EXIT
# Standalone AVFoundation executables touch only the temporary movies and the
# optional evidence folder. The selected screen recording is opened read-only.
evidence="${SCENE_PROBE_EVIDENCE:-$test_dir/evidence}"
mkdir -p "$evidence"
swiftc -O -swift-version 6 -strict-concurrency=complete -module-cache-path "$test_dir/module-cache" \
    "$project_root/01_Project/ScreenshotFromVideos/Core/SourceFrameIndex.swift" \
    "$project_root/01_Project/ScreenshotFromVideos/Core/SceneScan.swift" \
    "$project_root/01_Project/ScreenshotFromVideos/Core/Media/MediaFrame.swift" \
    "$project_root/01_Project/ScreenshotFromVideos/Core/Media/FrameSource.swift" \
    "$project_root/scripts/tests/NumberedMovieFixture.swift" \
    "$project_root/scripts/tests/SceneDetectionFixture.swift" \
    "$project_root/scripts/tests/SceneDetectionProbe.swift" \
    "$project_root/scripts/tests/SceneDetectionProbeTests.swift" \
    -o "$test_dir/probe"
reference="$project_root/docs/validation/scene-detection/screen-library-flash.mp4"
recording="${SCENE_PROBE_RECORDING:-$reference}"
args=("$test_dir" "$evidence" "$recording")
if [[ "$recording" == "$reference" ]]; then args+=("--reference"); fi
"$test_dir/probe" "${args[@]}"
