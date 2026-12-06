#!/bin/bash
set -euo pipefail
project_root="$(cd "$(dirname "$0")/../.." && pwd)"
test_dir="$(mktemp -d "${TMPDIR:-/tmp}/scene-folder-tests.XXXXXX")"
trap 'rm -rf "$test_dir"' EXIT
# Only compile the folder allocator and run it against fixtures in this directory.
swiftc -swift-version 6 -strict-concurrency=complete -module-cache-path "$test_dir/module-cache" \
    "$project_root/01_Project/ScreenshotFromVideos/Services/SceneOutputFolder.swift" \
    "$project_root/scripts/tests/SceneOutputFolderTests.swift" \
    -o "$test_dir/scene-folder-tests"
"$test_dir/scene-folder-tests" "$test_dir"
