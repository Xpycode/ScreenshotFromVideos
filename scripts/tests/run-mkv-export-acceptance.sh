#!/bin/bash
# Direct-MKV task 4.1: Manual, Interval and Scenes & Ranges export for MKV, headless.
# The production view model, MKV backend (FFmpeg reader, libmpv player) and export pipelines run
# against a 1.3 fixture run; every export is judged from the files on disk by the fixture's own
# marker verifier. WebP uses the cwebp stand-in (the app's encoder needs the app target).
# Usage: bash scripts/tests/run-mkv-export-acceptance.sh FIXTURE_RUN [evidence-parent-dir]
#   MEDIASTACK_DIR overrides the media stack (default: build/mediastack-current of this checkout).
# No GUI, window, desktop control or pasteboard other than a private named one. The executable's
# unique name is its private defaults domain, removed at exit.
set -euo pipefail
repo_root="$(cd "$(dirname "$0")/../.." && pwd -P)"
fixtures="${1:?usage: run-mkv-export-acceptance.sh FIXTURE_RUN [evidence-parent-dir]}"
fixtures="$(cd "$fixtures" && pwd -P)"
parent="${2:-${TMPDIR:-/tmp}}"
mediastack="${MEDIASTACK_DIR:-$repo_root/build/mediastack-current}"
for need in "$fixtures/manifest.json" "$fixtures/bin/marker-verifier" "$mediastack/include/libavformat/avformat.h" \
            "$mediastack/lib/libavformat.63.dylib" /opt/homebrew/bin/cwebp; do
  [ -e "$need" ] || { echo "FAIL: missing $need"; exit 2; }
done
mkdir -p "$parent"
run_dir="$(cd "$(mktemp -d "$parent/mkv-export-acceptance.XXXXXX")" && pwd -P)"
printf 'Evidence: %s\n' "$run_dir"
app="$repo_root/01_Project/ScreenshotFromVideos"
shim="$app/Core/MKV/ReaderShim"
tests="$repo_root/scripts/tests"
target="arm64-apple-macos15.0"
flags=(-target "$target" -swift-version 6 -strict-concurrency=complete
       -module-cache-path "$run_dir/module-cache" -I "$shim"
       -I "$repo_root/01_Project/MediaStack/module" -Xcc -isystem -Xcc "$mediastack/include")
link=("$mediastack/lib/"{libmpv.2,libavformat.63,libavcodec.63,libavutil.61,libswscale.10}.dylib
      -framework OpenGL -framework IOSurface -Xlinker -rpath -Xlinker "$mediastack/lib")
{ date -u; printf 'cwd=%s\ncommand=bash scripts/tests/run-mkv-export-acceptance.sh %s\nfixtures=%s\nmediastack=%s\n' \
    "$repo_root" "$fixtures" "$fixtures" "$(cd "$mediastack" && pwd -P)"; git -C "$repo_root" rev-parse HEAD; swiftc --version; } > "$run_dir/manifest.log" 2>&1

clang -c -std=c11 -O2 -Wall -Wextra -Werror -Wno-unused-parameter -target "$target" \
  -isystem "$mediastack/include" "$shim/MKVReaderShim.c" -o "$run_dir/MKVReaderShim.o"
clang -c -std=c11 -O2 -Wall -Werror -target "$target" -isystem "$mediastack/include" \
  "$app/Core/MKV/PlayerShim/MKVPlayerShim.c" -o "$run_dir/MKVPlayerShim.o"

executable="$run_dir/MKVExportAcceptance-$(uuidgen)"
swiftc "${flags[@]}" \
    "$app/Models/"{RangeExportPlan,ExtractionRequest,ExportFormat}.swift \
    "$app/Core/"{SourceFrameIndex,SceneScan,SequentialFrameReader,ExtractionPipeline,GroupedExtractionPipeline,FrameExtractor,TimeListGenerator,TimeListGenerator+Indexed,TimestampFormatter,VideoMetadataLoader,AVFrameSource}.swift \
    "$app/Services/"{SceneOutputFolder,FilenameTemplater,ImageExportService}.swift \
    "$app/App/"{ExtractionViewModel,Preferences}.swift \
    "$app/Thumbnail/"{SeekCoalescer,ThumbnailCache,ThumbnailRenderer,ThumbnailProvider,StripModel,ExactThumbnailProvider}.swift \
    "$app/Core/Media/"{MediaFrame,MediaBackend,PlaybackController,FrameSource,OrdinalSelection,AVPlaybackController}.swift \
    "$app/Core/MKV/"*.swift "$app/UI/FilePickers.swift" \
    "$tests/"{MKVExportWebPEncoder,RangeExportTestSupport,MKVExportAcceptance}.swift \
    "$run_dir/MKVReaderShim.o" "$run_dir/MKVPlayerShim.o" "${link[@]}" -o "$executable" > "$run_dir/compile.log" 2>&1 \
  || { grep -v DeprecatedDeclaration "$run_dir/compile.log" | grep -E "error" -A3; echo "FAIL: compile (see $run_dir/compile.log)"; exit 1; }
status=0
"$executable" "$fixtures" "$run_dir" > "$run_dir/results.log" 2> "$run_dir/stderr.log" || status=$?
cat "$run_dir/results.log"
printf 'test_exit=%s\n' "$status" >> "$run_dir/manifest.log"
defaults delete "$(basename "$executable")" >/dev/null 2>&1 || true
exit "$status"
