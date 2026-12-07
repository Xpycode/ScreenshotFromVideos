#!/bin/bash
# MKV player (direct-MKV task 2.2), headless: the app's MKVPlaybackController rendering offscreen
# (OpenGL into IOSurfaces, no window, no app host), every presentation audited against the fixture
# markers, plus direct-file evidence, lifecycle, latency and orientation. Audio goes to ao=null.
#
# Usage: bash scripts/tests/run-mkv-playback-tests.sh FIXTURES_RUN [EVIDENCE_DIR]
#   FIXTURES_RUN  a task 1.3 fixture run (manifest.json, "Prüfung clips/", bin/marker-verifier)
#   EVIDENCE_DIR  default: a new folder under ${TMPDIR:-/tmp}
# Env: MEDIASTACK_DIR (default build/mediastack-current), MKV_PLAYBACK_CASES=a,b,playback,... to run a subset.
# Swift 6 language mode, complete strict concurrency, warnings as errors.
set -euo pipefail
repo_root="$(cd "$(dirname "$0")/../.." && pwd)"
fixtures="${1:?usage: run-mkv-playback-tests.sh FIXTURES_RUN [EVIDENCE_DIR]}"
fixtures="$(cd "$fixtures" && pwd)"
if [ $# -ge 2 ]; then run_dir="$2"; mkdir -p "$run_dir"
else run_dir="$(mktemp -d "${TMPDIR:-/tmp}/mkv-playback-tests.XXXXXX")"; fi
# Physical path: the fd sampler sees the kernel's spelling (/private/var/…, not /var/…), and the
# isolation checks compare against it.
run_dir="$(cd "$run_dir" && pwd -P)"
stack="${MEDIASTACK_DIR:-$repo_root/build/mediastack-current}"
[ -f "$stack/include/mpv/render.h" ] || { echo "FAIL: no media stack at $stack (run 01_Project/MediaStack/build.sh)"; exit 2; }
[ -x "$fixtures/bin/marker-verifier" ] || { echo "FAIL: $fixtures/bin/marker-verifier missing"; exit 2; }
printf 'Evidence: %s\n' "$run_dir"

app="$repo_root/01_Project/ScreenshotFromVideos"
module_dir="$repo_root/01_Project/MediaStack/module"
sources=("$app/Core/Media/"{MediaFrame,MediaBackend,PlaybackController,FrameSource,OrdinalSelection}.swift
         "$app/Core/SourceFrameIndex.swift" "$app/Core/MKV/"MKVPlayback{Options,Renderer,Key,Controller}.swift)
build="$run_dir/build"; mkdir -p "$build"
{ date -u; printf 'cwd=%s\ncommand=bash scripts/tests/run-mkv-playback-tests.sh %s\nstack=%s\n' "$repo_root" "$fixtures" \
  "$(readlink "$stack" 2>/dev/null || echo "$stack")"; swiftc --version; git -C "$repo_root" rev-parse HEAD; } \
  > "$run_dir/manifest.log" 2>&1

clang -c -arch arm64 -mmacosx-version-min=15.0 -O2 -Wall -Werror -isystem "$stack/include" \
  "$app/Core/MKV/PlayerShim/MKVPlayerShim.c" -o "$build/MKVPlayerShim.o" > "$build/clang.log" 2>&1 \
  || { cat "$build/clang.log"; echo "FAIL: shim compile"; exit 1; }

flags=(-target arm64-apple-macos15.0 -swift-version 6 -strict-concurrency=complete -warnings-as-errors
       -module-cache-path "$build/module-cache" -I "$module_dir" -Xcc -isystem -Xcc "$stack/include")
swiftc -typecheck "${flags[@]}" "${sources[@]}" > "$build/typecheck.log" 2>&1 \
  || { cat "$build/typecheck.log"; echo "FAIL: typecheck of the app's player sources"; exit 1; }

exe="$build/MKVPlaybackTests"
swiftc "${flags[@]}" -O "${sources[@]}" "$repo_root/scripts/tests/MKVPlaybackTests.swift" "$build/MKVPlayerShim.o" \
  "$stack/lib/"{libmpv.2,libavformat.63,libavcodec.63,libavutil.61,libswscale.10}.dylib -framework OpenGL -framework IOSurface \
  -Xlinker -rpath -Xlinker "$stack/lib" -o "$exe" > "$build/compile.log" 2>&1 \
  || { cat "$build/compile.log"; echo "FAIL: test compile"; exit 1; }

set +e
"$exe" "$fixtures" "$run_dir" 2>&1 | tee "$run_dir/results.log"
status=${PIPESTATUS[0]}
set -e
printf 'test_exit=%s\n' "$status" >> "$run_dir/manifest.log"
exit "$status"
