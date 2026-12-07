#!/bin/bash
set -euo pipefail
repo_root="$(cd "$(dirname "$0")/../.." && pwd)"
run_dir="$(mktemp -d "${TMPDIR:-/tmp}/time-list-tests.XXXXXX")"
printf 'Evidence: %s\n' "$run_dir"
app="$repo_root/01_Project/ScreenshotFromVideos"
tests="$repo_root/scripts/tests"
# Headless executables: no app host, AVPlayer creation, media reads, network, or signing.
# ManualCaptureBoundary uses the production view model; its defaults domain is the
# uniquely named test executable, so the app's own preferences are never touched.
{ date -u; printf 'cwd=%s\ncommand=bash scripts/tests/run-time-list-generator-tests.sh\n' "$repo_root"; swiftc --version; } > "$run_dir/manifest.log"
models=("$app/Models/"{RangeExportPlan,ExtractionRequest,ExportFormat}.swift)
core=("$app/Core/"{SourceFrameIndex,SceneScan,SequentialFrameReader,ExtractionPipeline,GroupedExtractionPipeline,FrameExtractor,TimeListGenerator,TimestampFormatter,VideoMetadataLoader,AVFrameSource}.swift "$app/Core/Media/"{MediaFrame,FrameSource}.swift)
services=("$app/Services/"{SceneOutputFolder,FilenameTemplater,ImageExportService}.swift)
final_status=0
for suite in TimeListGenerator ManualCaptureBoundary; do
 sources=("${models[@]}" "${core[@]}" "${services[@]}" "$tests/WebPEncoderStub.swift" "$tests/RangeExportTestSupport.swift" "$tests/${suite}Tests.swift")
 if [ "$suite" = ManualCaptureBoundary ]; then sources+=("$app/Core/TimeListGenerator+Indexed.swift" "$app/App/"{ExtractionViewModel,Preferences}.swift "$app/Thumbnail/SeekCoalescer.swift" "$app/Core/Media/"{MediaBackend,PlaybackController,OrdinalSelection,AVPlaybackController}.swift); fi
 executable="$run_dir/$suite-$(uuidgen)"
 set +e
 swiftc -target "$(uname -m)-apple-macos15.0" -swift-version 6 -strict-concurrency=complete -module-cache-path "$run_dir/module-cache" "${sources[@]}" -o "$executable" > "$run_dir/$suite.compile.log" 2>&1
 compile_status=$?
 cat "$run_dir/$suite.compile.log"
 printf '%s compiler_exit=%s\n' "$suite" "$compile_status" >> "$run_dir/manifest.log"
 if [ "$compile_status" -ne 0 ]; then final_status=$compile_status; set -e; continue; fi
 "$executable" > "$run_dir/$suite.results.log" 2>&1
 result_status=$?
 cat "$run_dir/$suite.results.log"
 printf '%s test_exit=%s\n' "$suite" "$result_status" >> "$run_dir/manifest.log"
 if [ "$result_status" -ne 0 ]; then final_status=$result_status; fi
 set -e
 defaults delete "$(basename "$executable")" >/dev/null 2>&1 || true
done
exit "$final_status"
