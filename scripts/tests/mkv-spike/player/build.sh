#!/usr/bin/env bash
# Task 2.1/2.4 build: headless adapter checker and the visible test app, both signed with Developer ID,
# hardened runtime, library validation ON (no entitlements), embedding the pinned dylibs by @rpath.
#
# Usage: build.sh RUN_DIR [stages...]      (RUN_DIR absolute; stages: cli app sign; default all)
# Inputs (override by environment):
#   DEPS_RUN  dependency run folder holding universal/include, universal/lib and the signed probe bundle.
#             Default: task 2.3's patched set (MPV_RENDER_PARAM_DRAWN_FRAME_INFO). An unpatched header fails
#             the compile (#error in mkv_player.c); an unpatched library fails mkvp_open() at run time.
#   SIGN_ID   Developer ID Application identity (default: first "(FDMSRXXN73)" one in the keychain)
# Outputs: RUN_DIR/cli/{bin/player-check,Frameworks}   RUN_DIR/bundle/MKVSpikePlayer.app
set -euo pipefail
[[ $# -ge 1 && $1 == /* ]] || { echo "usage: build.sh ABSOLUTE_RUN_DIR [cli app sign]" >&2; exit 2; }
HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/../../../.." && pwd)"
RUN="$1"; shift
STAGES=("$@"); [ ${#STAGES[@]} -eq 0 ] && STAGES=(cli app sign)
DEPS_RUN="${DEPS_RUN:-$ROOT/build/mkv-spike/run-2.3-20261207-0203}"
SDK="$(xcrun --show-sdk-path)"
MINOS=15.0
SIGN_ID="${SIGN_ID:-$(security find-identity -v -p codesigning | awk '/"Developer ID Application: .*\(FDMSRXXN73\)"/{print $2; exit}')}"
APP="$RUN/bundle/MKVSpikePlayer.app"
CLI="$RUN/cli"
mkdir -p "$RUN"
log() { printf '[player-build] %s\n' "$*"; }

LIBS=(libmpv.2.dylib libavformat.63.dylib libavcodec.63.dylib libavutil.61.dylib)
link_inputs() { for l in "${LIBS[@]}"; do printf '%s\n' "$DEPS_RUN/universal/lib/$l"; done; }
copy_frameworks() {  # $1 = destination Frameworks dir; the probe bundle already carries the full closure
  mkdir -p "$1"
  cp "$DEPS_RUN"/bundle/MKVSpikeProbe.app/Contents/Frameworks/*.dylib "$1/"
}
[ -d "$DEPS_RUN/universal/lib" ] || { echo "missing $DEPS_RUN/universal/lib (dependency run output)" >&2; exit 2; }
log "dependencies: $DEPS_RUN"
grep -q 'MPV_RENDER_HAS_DRAWN_FRAME_INFO' "$DEPS_RUN/universal/include/mpv/render.h" \
  || log "WARNING: $DEPS_RUN/universal/include/mpv/render.h has no drawn-frame patch; the compile will fail by design"

stage_cli() {
  log "build player-check (universal)"
  rm -rf "$CLI"; mkdir -p "$CLI/bin"
  copy_frameworks "$CLI/Frameworks"
  clang -arch arm64 -arch x86_64 -mmacosx-version-min=$MINOS -isysroot "$SDK" -O1 -Wall -Wextra -DGL_SILENCE_DEPRECATION \
    -I"$DEPS_RUN/universal/include" "$HERE/mkv_player.c" "$HERE/player_check.c" $(link_inputs) \
    -framework CoreFoundation -framework CoreGraphics -framework ImageIO -framework OpenGL \
    -Wl,-rpath,@executable_path/../Frameworks -o "$CLI/bin/player-check"
}

stage_app() {
  log "build MKVSpikePlayer.app (universal)"
  rm -rf "$APP"; mkdir -p "$APP/Contents/MacOS"
  copy_frameworks "$APP/Contents/Frameworks"
  cp "$HERE/Info.plist" "$APP/Contents/Info.plist"
  clang -arch arm64 -arch x86_64 -mmacosx-version-min=$MINOS -isysroot "$SDK" -O1 -Wall -Wextra -fobjc-arc -DGL_SILENCE_DEPRECATION \
    -I"$DEPS_RUN/universal/include" -I"$HERE" "$HERE/mkv_player.c" "$HERE/MKVSpikePlayer.m" $(link_inputs) \
    -framework Cocoa -framework QuartzCore -framework OpenGL \
    -Wl,-rpath,@executable_path/../Frameworks -o "$APP/Contents/MacOS/MKVSpikePlayer"
}

stage_sign() {
  [ -n "$SIGN_ID" ] || { echo "no Developer ID Application identity for FDMSRXXN73" >&2; return 1; }
  log "sign with $SIGN_ID (hardened runtime, no entitlements, library validation on)"
  if [ -d "$CLI" ]; then
    for f in "$CLI/Frameworks/"*.dylib; do codesign --force --sign "$SIGN_ID" --options runtime --timestamp=none "$f"; done
    codesign --force --sign "$SIGN_ID" --options runtime --timestamp=none --identifier com.lucesumbrarum.ScreenshotFromVideos.mkvspike.playercheck "$CLI/bin/player-check"
  fi
  if [ -d "$APP" ]; then
    for f in "$APP/Contents/Frameworks/"*.dylib; do codesign --force --sign "$SIGN_ID" --options runtime --timestamp=none "$f"; done
    codesign --force --sign "$SIGN_ID" --options runtime --timestamp=none \
      --identifier com.lucesumbrarum.ScreenshotFromVideos.mkvspike.player "$APP"
    codesign -dvv "$APP" 2>&1 | grep -E 'Authority=Developer|TeamIdentifier|flags|Identifier' || true
  fi
}

for s in "${STAGES[@]}"; do "stage_$s"; done
log "done: ${STAGES[*]}"
