#!/bin/bash
set -euo pipefail
# Explicit real-media harness. No app host, preferences, UI, network or signing.
# Requires macOS AVFoundation/VideoToolbox encoder/decoder service access and a
# ProRes 4444 encoder. A sandbox denial is a blocked E1 case, never a pass.
# Retains only unique disposable output; no existing clips/artifacts are modified.
# Usage:
#   bash /Users/sim/ProgrammingProjects/1-macOS/ScreenshotFromVideos/scripts/tests/run-export-media-acceptance.sh --compile-only
#   bash /Users/sim/ProgrammingProjects/1-macOS/ScreenshotFromVideos/scripts/tests/run-export-media-acceptance.sh --run
#   bash /Users/sim/ProgrammingProjects/1-macOS/ScreenshotFromVideos/scripts/tests/run-export-media-acceptance.sh --run --fixtures-only
#   bash /Users/sim/ProgrammingProjects/1-macOS/ScreenshotFromVideos/scripts/tests/run-export-media-acceptance.sh --run --original /absolute/path.mov
mode="${1:-}"
if [[ "$mode" != --run && "$mode" != --compile-only ]]; then
    echo 'Choose --compile-only or --run (real-media execution belongs to E1).' >&2
    exit 2
fi
shift
original='/Users/sim/Desktop/Screen Recording 2026-11-14 at 01.07.17.mov'
if [[ "$#" == 1 && "$1" == --fixtures-only ]]; then
    original=--fixtures-only
elif [[ "$#" == 2 && "$1" == --original && "$2" == /* ]]; then
    original="$2"
elif [[ "$#" != 0 ]]; then
    echo 'Expected --fixtures-only or --original /absolute/path.mov' >&2
    exit 2
fi
project_root="$(cd "$(dirname "$0")/../.." && pwd)"
evidence="$(mktemp -d "${TMPDIR:-/tmp}/export-media-acceptance.XXXXXX")"
echo "Evidence (retained, disposable): $evidence"
exec 3>&1
finish() {
    local status=$?
    set +e
    trap - EXIT
    printf '%s\n' "$status" > "$evidence/exit-status"
    printf 'EXIT_STATUS=%s\n' "$status" >> "$evidence/results.log"
    cat "$evidence/results.log" >&3
    exit "$status"
}
trap finish EXIT
run_harness() {
    printf 'Mode: %s\nOriginal: %s\nSource root: %s\n' "$mode" "$original" "$project_root"
    date -u
    local src="$project_root/01_Project/ScreenshotFromVideos"
    git -C "$project_root" rev-parse HEAD
    shasum -a 256 "$src/Core/ExtractionPipeline.swift" "$src/Core/TimeListGenerator.swift" \
        "$src/Core/VideoMetadataLoader.swift" "$src/Core/FrameExtractor.swift" \
        "$src/Models/ExtractionRequest.swift" "$src/Models/RangeExportPlan.swift" "$src/Core/SourceFrameIndex.swift" "$src/Core/TimestampFormatter.swift" \
        "$src/Services/FilenameTemplater.swift" "$src/Models/ExportFormat.swift" \
        "$src/Services/ImageExportService.swift" \
        "$project_root/scripts/tests/ExportMediaFixtures.swift" \
        "$project_root/scripts/tests/ExportMediaAcceptance.swift" \
        "$project_root/scripts/tests/run-export-media-acceptance.sh"
    swiftc -target "$(uname -m)-apple-macos15.0" -swift-version 6 -strict-concurrency=complete -warnings-as-errors \
        -module-cache-path "$evidence/module-cache" \
        "$src/Core/ExtractionPipeline.swift" "$src/Core/TimeListGenerator.swift" \
        "$src/Core/VideoMetadataLoader.swift" "$src/Core/FrameExtractor.swift" \
        "$src/Models/ExtractionRequest.swift" "$src/Models/RangeExportPlan.swift" "$src/Core/SourceFrameIndex.swift" "$src/Core/TimestampFormatter.swift" \
        "$src/Services/FilenameTemplater.swift" "$src/Models/ExportFormat.swift" \
        "$src/Services/ImageExportService.swift" \
        "$project_root/scripts/tests/ExportMediaFixtures.swift" \
        "$project_root/scripts/tests/ExportMediaAcceptance.swift" \
        -o "$evidence/export-media-acceptance"
    if [[ "$mode" == --compile-only ]]; then
        echo 'COMPILE ONLY PASSED. No fixture generation or decoder/export execution; E1 unverified.'
    else
        "$evidence/export-media-acceptance" "$evidence" "$original"
    fi
}
run_harness > "$evidence/results.log" 2>&1
