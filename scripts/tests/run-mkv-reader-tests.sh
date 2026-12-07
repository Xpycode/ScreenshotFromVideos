#!/bin/bash
# MKV frame reader (Core/MKV, direct-MKV task 2.1), headless, against a 1.3 fixture run.
# Usage: bash scripts/tests/run-mkv-reader-tests.sh FIXTURE_RUN [evidence-parent-dir]
#   FIXTURE_RUN: a folder made by scripts/tests/mkv-fixtures/check.sh (manifest.json, bin/marker-verifier).
#   MEDIASTACK_DIR overrides the media stack (default: build/mediastack-current of this checkout).
# Steps: compile the C shim (warnings as errors), typecheck Core/Media + Core/MKV as the app compiles
# them, then build and run the tests (Swift 6, complete strict concurrency, warnings as errors).
# Pixels are judged by the fixture's own marker verifier. No app host, GUI, network or signing.
set -euo pipefail
repo_root="$(cd "$(dirname "$0")/../.." && pwd)"
fixtures="${1:?usage: run-mkv-reader-tests.sh FIXTURE_RUN [evidence-parent-dir]}"
fixtures="$(cd "$fixtures" && pwd)"
parent="${2:-${TMPDIR:-/tmp}}"
mediastack="${MEDIASTACK_DIR:-$repo_root/build/mediastack-current}"
for need in "$fixtures/manifest.json" "$fixtures/bin/marker-verifier" "$mediastack/include/libavformat/avformat.h" \
            "$mediastack/lib/libavformat.63.dylib"; do
  [ -e "$need" ] || { echo "FAIL: missing $need"; exit 2; }
done
mkdir -p "$parent"
run_dir="$(mktemp -d "$parent/mkv-reader-tests.XXXXXX")"
printf 'Evidence: %s\n' "$run_dir"
app="$repo_root/01_Project/ScreenshotFromVideos"
shim="$app/Core/MKV/ReaderShim"
media=("$app/Core/Media/"{MediaFrame,MediaBackend,PlaybackController,FrameSource,OrdinalSelection}.swift)
support=("$app/Core/SourceFrameIndex.swift")
mkv=("$app/Core/MKV/"*.swift)
target="arm64-apple-macos15.0"
flags=(-target "$target" -swift-version 6 -strict-concurrency=complete -warnings-as-errors
       -module-cache-path "$run_dir/module-cache" -I "$shim"
       -I "$repo_root/01_Project/MediaStack/module" -Xcc -isystem -Xcc "$mediastack/include")
# The stack ships only versioned dylibs (install names @rpath/...), so link them by path.
# MKVClip makes the player (task 2.2), so Core/MKV also needs libmpv and the player shim.
link=("$mediastack/lib/"{libmpv.2,libavformat.63,libavcodec.63,libavutil.61,libswscale.10}.dylib
      -framework OpenGL -framework IOSurface -Xlinker -rpath -Xlinker "$mediastack/lib")
{ date -u; printf 'cwd=%s\ncommand=bash scripts/tests/run-mkv-reader-tests.sh %s\nfixtures=%s\nmediastack=%s\n' \
    "$repo_root" "$fixtures" "$fixtures" "$(cd "$mediastack" && pwd -P)"; swiftc --version; } > "$run_dir/manifest.log" 2>&1

set +e
clang -c -std=c11 -O2 -Wall -Wextra -Werror -Wno-unused-parameter -target "$target" \
  -isystem "$mediastack/include" "$shim/MKVReaderShim.c" -o "$run_dir/MKVReaderShim.o" > "$run_dir/shim.log" 2>&1
shim_status=$?
cat "$run_dir/shim.log"
printf 'shim_exit=%s\n' "$shim_status" >> "$run_dir/manifest.log"
if [ "$shim_status" -ne 0 ]; then echo "FAIL: C shim compile"; exit "$shim_status"; fi
clang -c -std=c11 -O2 -Wall -Werror -target "$target" -isystem "$mediastack/include" \
  "$app/Core/MKV/PlayerShim/MKVPlayerShim.c" -o "$run_dir/MKVPlayerShim.o" > "$run_dir/player-shim.log" 2>&1 \
  || { cat "$run_dir/player-shim.log"; echo "FAIL: player shim compile"; exit 1; }

swiftc -typecheck "${flags[@]}" "${media[@]}" "${support[@]}" "${mkv[@]}" > "$run_dir/typecheck.log" 2>&1
typecheck_status=$?
cat "$run_dir/typecheck.log"
printf 'typecheck_exit=%s\n' "$typecheck_status" >> "$run_dir/manifest.log"
if [ "$typecheck_status" -ne 0 ]; then echo "FAIL: Core/MKV typecheck"; exit "$typecheck_status"; fi

executable="$run_dir/MKVReaderTests-$(uuidgen)"
swiftc "${flags[@]}" "${media[@]}" "${support[@]}" "${mkv[@]}" "$repo_root/scripts/tests/MKVReaderTests.swift" \
  "$run_dir/MKVReaderShim.o" "$run_dir/MKVPlayerShim.o" "${link[@]}" -o "$executable" > "$run_dir/compile.log" 2>&1
compile_status=$?
cat "$run_dir/compile.log"
printf 'compiler_exit=%s\n' "$compile_status" >> "$run_dir/manifest.log"
if [ "$compile_status" -ne 0 ]; then echo "FAIL: test compile"; exit "$compile_status"; fi

"$executable" "$fixtures" "$run_dir" > "$run_dir/results.log" 2> "$run_dir/ffmpeg-stderr.log"
result_status=$?
cat "$run_dir/results.log"
printf 'test_exit=%s\n' "$result_status" >> "$run_dir/manifest.log"
exit "$result_status"
