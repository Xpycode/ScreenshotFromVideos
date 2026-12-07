#!/usr/bin/env bash
# Task 3.1 build: headless harness driver, pasteboard readback tool, AVFoundation timing tool and the visible
# harness app. Player adapter (player/mkv_player.c, task 2.4) and reader (reader/reader.c, task 2.2) are compiled
# into one process against ONE pinned library set (task 2.3's patched build), so both paths resolve the same
# bundled libavformat. Everything is signed with Developer ID, hardened runtime, no entitlements (library
# validation stays on), frameworks embedded and loaded by @rpath.
#
# Usage: build.sh ABSOLUTE_RUN_DIR [cli app sign]       (default: all stages)
# Inputs: DEPS_RUN (default task 2.3's run-2.3-20261207-0203), SIGN_ID (default first Developer ID for FDMSRXXN73)
# Outputs: RUN/cli/{bin/hx-cli,bin/pbread,bin/native-bench,Frameworks}  RUN/bundle/MKVSpikeHarness.app
set -euo pipefail
[[ $# -ge 1 && $1 == /* ]] || { echo "usage: build.sh ABSOLUTE_RUN_DIR [cli app sign]" >&2; exit 2; }
HERE="$(cd "$(dirname "$0")" && pwd)"
SPIKE="$(cd "$HERE/.." && pwd)"
ROOT="$(cd "$HERE/../../../.." && pwd)"
RUN="$1"; shift
STAGES=("$@"); [ ${#STAGES[@]} -eq 0 ] && STAGES=(cli app sign)
DEPS_RUN="${DEPS_RUN:-$ROOT/build/mkv-spike/run-2.3-20261207-0203}"
SDK="$(xcrun --show-sdk-path)"
MINOS=15.0
SIGN_ID="${SIGN_ID:-$(security find-identity -v -p codesigning | awk '/"Developer ID Application: .*\(FDMSRXXN73\)"/{print $2; exit}')}"
APP="$RUN/bundle/MKVSpikeHarness.app"
CLI="$RUN/cli"
mkdir -p "$RUN"
log() { printf '[harness-build] %s\n' "$*"; }
[ -d "$DEPS_RUN/universal/lib" ] || { echo "missing $DEPS_RUN/universal/lib" >&2; exit 2; }

LIBS=(libmpv.2.dylib libavformat.63.dylib libavcodec.63.dylib libavutil.61.dylib libswscale.10.dylib)
link_inputs() { for l in "${LIBS[@]}"; do printf '%s\n' "$DEPS_RUN/universal/lib/$l"; done; }
copy_frameworks() { mkdir -p "$1"; cp "$DEPS_RUN"/bundle/MKVSpikeProbe.app/Contents/Frameworks/*.dylib "$1/"; }
CFLAGS=(-arch arm64 -arch x86_64 -mmacosx-version-min=$MINOS -isysroot "$SDK" -O1 -Wall -Wextra -Wno-unused-parameter
        -DGL_SILENCE_DEPRECATION -I"$DEPS_RUN/universal/include" -I"$SPIKE/player" -I"$SPIKE/reader" -I"$HERE")
CORE=("$SPIKE/player/mkv_player.c" "$SPIKE/reader/reader.c" "$HERE/hx_core.m")
FWKS=(-framework AppKit -framework CoreGraphics -framework ImageIO -framework OpenGL -framework UniformTypeIdentifiers)

stage_cli() {
  log "build hx-cli, pbread, native-bench (universal)"
  rm -rf "$CLI"; mkdir -p "$CLI/bin"
  copy_frameworks "$CLI/Frameworks"
  clang "${CFLAGS[@]}" -fobjc-arc "${CORE[@]}" "$HERE/hx_cli.m" $(link_inputs) "${FWKS[@]}" \
    -Wl,-rpath,@executable_path/../Frameworks -o "$CLI/bin/hx-cli"
  clang -arch arm64 -arch x86_64 -mmacosx-version-min=$MINOS -isysroot "$SDK" -O1 -Wall -fobjc-arc "$HERE/pbread.m" \
    -framework AppKit -framework ImageIO -framework UniformTypeIdentifiers -o "$CLI/bin/pbread"
  clang -arch arm64 -arch x86_64 -mmacosx-version-min=$MINOS -isysroot "$SDK" -O1 -Wall -fobjc-arc "$HERE/native_bench.m" \
    -framework AVFoundation -framework CoreMedia -framework CoreVideo -framework CoreGraphics -framework QuartzCore -o "$CLI/bin/native-bench"
}

stage_app() {
  log "build MKVSpikeHarness.app (universal)"
  rm -rf "$APP"; mkdir -p "$APP/Contents/MacOS"
  copy_frameworks "$APP/Contents/Frameworks"
  cp "$HERE/Info.plist" "$APP/Contents/Info.plist"
  clang "${CFLAGS[@]}" -fobjc-arc "${CORE[@]}" "$HERE/MKVSpikeHarness.m" $(link_inputs) "${FWKS[@]}" -framework QuartzCore \
    -Wl,-rpath,@executable_path/../Frameworks -o "$APP/Contents/MacOS/MKVSpikeHarness"
}

stage_sign() {
  [ -n "$SIGN_ID" ] || { echo "no Developer ID Application identity for FDMSRXXN73" >&2; return 1; }
  log "sign with $SIGN_ID (hardened runtime, no entitlements, library validation on)"
  if [ -d "$CLI" ]; then
    for f in "$CLI/Frameworks/"*.dylib; do codesign --force --sign "$SIGN_ID" --options runtime --timestamp=none "$f"; done
    codesign --force --sign "$SIGN_ID" --options runtime --timestamp=none --identifier com.lucesumbrarum.ScreenshotFromVideos.mkvspike.hxcli "$CLI/bin/hx-cli"
    codesign --force --sign "$SIGN_ID" --options runtime --timestamp=none --identifier com.lucesumbrarum.ScreenshotFromVideos.mkvspike.pbread "$CLI/bin/pbread"
    codesign --force --sign "$SIGN_ID" --options runtime --timestamp=none --identifier com.lucesumbrarum.ScreenshotFromVideos.mkvspike.nativebench "$CLI/bin/native-bench"
  fi
  if [ -d "$APP" ]; then
    for f in "$APP/Contents/Frameworks/"*.dylib; do codesign --force --sign "$SIGN_ID" --options runtime --timestamp=none "$f"; done
    codesign --force --sign "$SIGN_ID" --options runtime --timestamp=none \
      --identifier com.lucesumbrarum.ScreenshotFromVideos.mkvspike.harness "$APP"
  fi
}

for s in "${STAGES[@]}"; do "stage_$s"; done
log "done: ${STAGES[*]}"
