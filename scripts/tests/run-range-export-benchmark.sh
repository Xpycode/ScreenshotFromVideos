#!/bin/bash
set -euo pipefail
root="$(cd "$(dirname "$0")/../.." && pwd)"
scratch="$(mktemp -d "${TMPDIR:-/tmp}/range-export-bench.XXXXXX")"
trap 'rm -rf "$scratch"' EXIT
core="$root/01_Project/ScreenshotFromVideos/Core"
swiftc -O -swift-version 6 -strict-concurrency=complete -module-cache-path "$scratch/cache" \
    "$core/SourceFrameIndex.swift" "$core/FrameExtractor.swift" \
    "$root/scripts/tests/RangeExportTestSupport.swift" "$root/scripts/tests/NumberedMovieFixture.swift" "$root/scripts/tests/RangeExportBenchmark.swift" \
    -o "$scratch/benchmark"
"$scratch/benchmark" "$scratch" "$@"
