#!/bin/bash
set -euo pipefail

usage() {
    echo 'Usage: run-range-output-check.sh <manifest.json> <export-folder> [--save-receipt <new-file.json>]' >&2
    echo '       run-range-output-check.sh --make-fixtures <empty-folder>' >&2
    exit 2
}
[[ $# == 2 || ( $# == 4 && $3 == --save-receipt ) ]] || usage
root="$(cd "$(dirname "$0")/../.." && pwd)"
scratch="$(mktemp -d "${TMPDIR:-/tmp}/range-output-check.XXXXXX")"
trap 'rm -rf "$scratch"' EXIT
tests="$root/scripts/tests"
app="$root/01_Project/ScreenshotFromVideos"
compiler=(swiftc -swift-version 6 -strict-concurrency=complete -module-cache-path "$scratch/cache")
if [[ $1 == --make-fixtures ]]; then
    [[ $# == 2 ]] || usage
    "${compiler[@]}" "$tests/"{NumberedMovieFixture,RangeOutputManifest,RangeOutputFixtures}.swift -o "$scratch/make"
    "$scratch/make" "$2"
else
    # Link just the production compositor and its model dependencies. The checker
    # reads images written by the GUI. It never invokes an export pipeline.
    "${compiler[@]}" "$tests/"{RangeOutputManifest,RangeOutputCheck,RangeExportTestSupport,WebPEncoderStub}.swift \
        "$app/Models/"{RangeExportPlan,ExtractionRequest,ExportFormat}.swift \
        "$app/Core/SourceFrameIndex.swift" "$app/Services/ImageExportService.swift" \
        "$app/Services/FilenameTemplater.swift" "$app/Core/TimestampFormatter.swift" -o "$scratch/check"
    "$scratch/check" "$@"
fi
