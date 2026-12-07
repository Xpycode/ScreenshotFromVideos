#!/usr/bin/env bash
# Check the production media stack (direct-MKV plan, task 1.1).
#
# Usage: check.sh RUN_DIR [--debug APP] [--release APP] [--baseline APP]
#
#   RUN_DIR      a build.sh run (RUN/dist is checked; RUN/build and RUN/src give licence and patch facts)
#   --debug APP  a Debug build of Stills From Video: static checks, then the app's own headless
#                self-check in the Atlas helper (loaded-image receipt)
#   --release APP  the same for a Release build, plus the stricter Release signing rules and the
#                library-validation negative control (one dylib re-signed ad hoc must be refused)
#   --baseline APP  an earlier release app (for example 1.0) for the compressed-size comparison
#
# Static checks on every media-stack dylib (RUN/dist/lib and each app's Contents/Frameworks copy):
#   lipo arm64 only; vtool platform MACOS, minos 15.0; install id @rpath/<file>; every non-system
#   dependency is @rpath/<file> and resolves inside the set; system dependencies from an allowlist
#   known on macOS 15; no LC_RPATH; no host or build path in load commands or strings (neutral
#   prefix); codesign --strict (dist: Developer ID, team FDMSRXXN73, hardened runtime, no
#   entitlements).
# Build facts: FFmpeg config.h CONFIG_GPL/VERSION3/NONFREE 0, mpv HAVE_GPL 0 and -Dgpl=false;
#   patch SHA-256 equals sources.lock and the build log recorded it applied; patched render.h
#   (DRAWN_FRAME_INFO = 23, struct, marker) in RUN/dist/include; dated change notice in both
#   patched source files; libmpv's compiled-in config dir is the explicit sysconfdir.
# App runtime (no local launch: everything runs in the Atlas helper as a finite command):
#   the app executable runs with SFV_MEDIASTACK_SELFCHECK=1, which exits before main(); its
#   receipt must show every required RESULT ok, libmpv and libavformat versions, each media
#   library loaded exactly once from the app's own Contents/Frameworks, and the app's FFmpeg and
#   libmpv entry points resolving to those same images.
# Writes evidence to RUN/evidence/ (or CHECK_EVIDENCE). Exits nonzero if any check fails.
set -uo pipefail

RUN="${1:?usage: check.sh RUN_DIR [--debug APP] [--release APP] [--baseline APP]}"
RUN="$(cd "$RUN" && pwd)" || exit 2
shift
DEBUG_APP="" RELEASE_APP="" BASELINE_APP=""
while [ $# -gt 0 ]; do
  case "$1" in
    --debug) DEBUG_APP="$(cd "$(dirname "$2")" && pwd)/$(basename "$2")"; shift 2 ;;
    --release) RELEASE_APP="$(cd "$(dirname "$2")" && pwd)/$(basename "$2")"; shift 2 ;;
    --baseline) BASELINE_APP="$(cd "$(dirname "$2")" && pwd)/$(basename "$2")"; shift 2 ;;
    *) echo "unknown argument: $1" >&2; exit 2 ;;
  esac
done

HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
DIST="$RUN/dist"
EV="${CHECK_EVIDENCE:-$RUN/evidence}"   # CHECK_EVIDENCE=DIR keeps a second run apart
TEAM="FDMSRXXN73"
MINOS_WANT="15.0"
PREFIX=/opt/sfv-mediastack
SYSCONFDIR=/var/empty
APP_EXE_NAME="Stills From Video"
export ATLAS_TASK="${ATLAS_TASK:-mediastack-1.1}"
mkdir -p "$EV"
SUMMARY="$EV/check-summary.txt"
: > "$SUMMARY"

FAILS=0
pass() { printf 'PASS  %s\n' "$*" | tee -a "$SUMMARY"; }
fail() { printf 'FAIL  %s\n' "$*" | tee -a "$SUMMARY"; FAILS=$((FAILS + 1)); }
note() { printf 'INFO  %s\n' "$*" | tee -a "$SUMMARY"; }

note "check.sh started $(date '+%Y-%m-%d %H:%M:%S %Z') host=$(uname -m) macOS=$(sw_vers -productVersion) run=$RUN"
[ -d "$DIST/lib" ] || { fail "no $DIST/lib (run build.sh first)"; echo "FAILURES=$FAILS"; exit 1; }

DIST_LIBS=()
while IFS= read -r f; do DIST_LIBS+=("$(basename "$f")"); done < <(ls "$DIST"/lib/*.dylib)
note "media-stack dylibs in dist: ${#DIST_LIBS[@]} (${DIST_LIBS[*]})"
[ ${#DIST_LIBS[@]} -ge 5 ] || fail "expected libmpv plus the FFmpeg libraries, found ${#DIST_LIBS[@]}"
for want in libmpv libavformat libavcodec libavutil libswscale; do
  ls "$DIST"/lib/$want.[0-9]*.dylib >/dev/null 2>&1 || fail "dist lacks $want"
done
# The manifest written by build.sh dist names exactly this set.
if [ "$(tail -n +2 "$DIST/MANIFEST.tsv" | cut -f1 | sort | tr '\n' ' ')" = "$(printf '%s\n' "${DIST_LIBS[@]}" | sort | tr '\n' ' ')" ]; then
  pass "MANIFEST.tsv names exactly the dist set"
else
  fail "MANIFEST.tsv and dist/lib differ"
fi

ver_eq() { [ "$(printf '%s' "$1" | awk -F. '{printf "%d.%d", $1, $2}')" = "$2" ]; }

# check_dylib FILE LABEL SETDIR SIGNMODE(devid|any)
check_dylib() {
  local f="$1" rel="$2" setdir="$3" mode="$4" bad="" archs build platform minos deps id d rpaths
  archs="$(lipo -archs "$f" 2>&1)"
  if [ "$archs" = "arm64" ]; then pass "lipo $rel: arm64"; else fail "lipo $rel: '$archs' (want arm64 only)"; fi
  build="$(vtool -arch arm64 -show-build "$f" 2>&1)"
  platform="$(printf '%s\n' "$build" | awk '$1=="platform"{print $2; exit}')"
  minos="$(printf '%s\n' "$build" | awk '$1=="minos"{print $2; exit}')"
  if [ "$platform" = MACOS ] && ver_eq "$minos" "$MINOS_WANT"; then pass "vtool $rel: platform=$platform minos=$minos"
  else fail "vtool $rel: platform='$platform' minos='$minos' (want MACOS $MINOS_WANT)"; fi
  deps="$(otool -arch arm64 -L "$f" | tail -n +2 | awk '{print $1}')"
  id="$(otool -arch arm64 -D "$f" | tail -n +2 | head -1)"
  [ "$id" = "@rpath/$(basename "$f")" ] || bad="$bad id:$id"
  while IFS= read -r d; do
    [ -z "$d" ] && continue
    [ "$d" = "$id" ] && continue
    case "$d" in
      @rpath/*) [ -f "$setdir/${d#@rpath/}" ] || bad="$bad unresolved:$d" ;;
      /usr/lib/*|/System/Library/*)
        case "${d##*/}" in
          libSystem.B.dylib|libc++.1.dylib|libz.1.dylib|libiconv.2.dylib|ApplicationServices|\
          AudioToolbox|AudioUnit|CoreAudio|CoreFoundation|CoreMedia|CoreServices|CoreText|\
          CoreVideo|CoreGraphics|OpenGL|VideoToolbox|Security|Foundation|IOKit|IOSurface|QuartzCore|Metal) ;;
          *) bad="$bad unexpected-system-dep:$d" ;;
        esac ;;
      *) bad="$bad $d" ;;
    esac
  done <<< "$deps"
  rpaths="$(otool -arch arm64 -l "$f" | awk '/cmd LC_RPATH/{getline; getline; print $2}')"
  [ -z "$rpaths" ] || bad="$bad LC_RPATH:[$(printf '%s' "$rpaths" | tr '\n' ' ')]"
  if [ -z "$bad" ]; then pass "otool $rel: id @rpath, $(printf '%s\n' "$deps" | grep -c .) load paths ok, no LC_RPATH"
  else fail "otool $rel:$bad"; fi
  # Neutral build path: no host or build-tree path anywhere in the file.
  local leaks
  strings -a "$f" > "$EV/strings.tmp"
  leaks="$(grep -E "/Users/|/opt/homebrew|/usr/local/|$RUN|$ROOT|/private/tmp/|/build/mediastack-" "$EV/strings.tmp" | head -3)"
  rm -f "$EV/strings.tmp"
  if [ -z "$leaks" ]; then pass "strings $rel: no host, Homebrew or build-tree path"
  else fail "strings $rel: host/build path embedded: $(printf '%s' "$leaks" | tr '\n' '|' | cut -c1-300)"; fi
  if codesign --verify --strict --verbose=1 "$f" >/dev/null 2>"$EV/cs.tmp"; then
    local info auth team flags ents problems=""
    info="$(codesign -dvv "$f" 2>&1)"
    auth="$(printf '%s\n' "$info" | awk -F= '/^Authority=/{print $2; exit}')"
    team="$(printf '%s\n' "$info" | awk -F= '/^TeamIdentifier=/{print $2; exit}')"
    flags="$(printf '%s\n' "$info" | awk '/^CodeDirectory/{for(i=1;i<=NF;i++) if($i ~ /^flags=/) print $i}' | head -1)"
    ents="$(codesign -d --entitlements - --xml "$f" 2>/dev/null | tr -d '\0')"
    if [ "$mode" = devid ]; then
      case "$auth" in "Developer ID Application:"*) ;; *) problems="$problems authority='$auth'" ;; esac
      [ "$team" = "$TEAM" ] || problems="$problems team='$team'"
      printf '%s' "$flags" | grep -q runtime || problems="$problems flags='$flags'(no runtime)"
    fi
    printf '%s' "$ents" | grep -q '<key>' && problems="$problems has-entitlements"
    if [ -z "$problems" ]; then pass "codesign $rel: strict ok, '${auth:-adhoc}', team=${team:-none}, $flags"
    else fail "codesign $rel:$problems"; fi
  else
    fail "codesign $rel: strict verify failed: $(tr '\n' ' ' < "$EV/cs.tmp")"
  fi
  rm -f "$EV/cs.tmp"
}

uuid_of() { otool -arch arm64 -l "$1" | awk '/cmd LC_UUID/{getline; getline; print $2; exit}'; }

# ---- dist ----------------------------------------------------------------------------------
for lib in "${DIST_LIBS[@]}"; do check_dylib "$DIST/lib/$lib" "dist/lib/$lib" "$DIST/lib" devid; done

# ---- build facts: licence configuration, neutral prefix, sysconfdir -------------------------
FCONF="$RUN/build/ffmpeg/config.h"
if grep -qx '#define CONFIG_GPL 0' "$FCONF" 2>/dev/null && grep -qx '#define CONFIG_VERSION3 0' "$FCONF" && grep -qx '#define CONFIG_NONFREE 0' "$FCONF"; then
  pass "FFmpeg config.h: CONFIG_GPL 0, CONFIG_VERSION3 0, CONFIG_NONFREE 0"
else
  fail "FFmpeg config.h licence flags not all 0 (or $FCONF missing)"
fi
MCONF="$RUN/build/mpv/config.h"
MPVLIB="$(ls "$DIST"/lib/libmpv.*.dylib 2>/dev/null | head -1)"
AVFLIB="$(ls "$DIST"/lib/libavformat.*.dylib 2>/dev/null | head -1)"
# (strings output is saved first: grep -q on a pipe would SIGPIPE strings under pipefail)
strings -a "$MPVLIB" > "$EV/libmpv-strings.txt"; strings -a "$AVFLIB" > "$EV/libavformat-strings.txt"
if grep -qE '^#define HAVE_GPL 0' "$MCONF" 2>/dev/null && grep -q -- ' -Dgpl=false ' "$EV/libmpv-strings.txt"; then
  pass "mpv: HAVE_GPL 0 and the shipped libmpv records -Dgpl=false"
else
  fail "mpv GPL switch not confirmed (HAVE_GPL/-Dgpl=false)"
fi
if grep -q -- "--prefix=$PREFIX " "$EV/libavformat-strings.txt"; then pass "FFmpeg configuration string uses the neutral prefix $PREFIX"
else fail "FFmpeg configuration string lacks --prefix=$PREFIX"; fi
if grep -qx "$SYSCONFDIR/mpv" "$EV/libmpv-strings.txt" && grep -q -- "-Dprefix=$PREFIX " "$EV/libmpv-strings.txt" && grep -q -- "-Dsysconfdir=$SYSCONFDIR " "$EV/libmpv-strings.txt"; then
  pass "libmpv: neutral -Dprefix=$PREFIX, explicit -Dsysconfdir=$SYSCONFDIR, global config dir $SYSCONFDIR/mpv"
else
  fail "libmpv: prefix/sysconfdir strings not as expected"
fi
note "libmpv recorded configuration: $(grep -m1 '^Configuration: ' "$EV/libmpv-strings.txt" | cut -c1-200)..."

# ---- patch ---------------------------------------------------------------------------------
while IFS=$'\t' read -r kind comp file sha purpose; do
  actual="$(shasum -a 256 "$HERE/$file" 2>/dev/null | awk '{print $1}')"
  if [ "$actual" = "$sha" ]; then pass "patch file $file sha256=$actual (matches sources.lock)"
  else fail "patch file $file sha256='$actual' lock='$sha'"; fi
  if awk -F'\t' -v c="$comp" -v f="$file" -v h="$sha" '$1=="arm64" && $2==c && $3==f && $4==h {found=1} END {exit !found}' "$RUN/logs/patches-applied.tsv" 2>/dev/null; then
    pass "patch applied (build log): $comp $file"
  else
    fail "patch not recorded as applied: $comp $file"
  fi
  cmp -s "$HERE/$file" "$DIST/$(basename "$file")" && pass "dist carries the same patch file" || fail "dist patch copy differs from $file"
done < <(grep -v '^#' "$HERE/sources.lock" | awk -F'\t' '$1 == "patch"')
H="$DIST/include/mpv/render.h"
if grep -q 'MPV_RENDER_PARAM_DRAWN_FRAME_INFO = 23,' "$H" 2>/dev/null && grep -q '} mpv_render_drawn_frame_info;' "$H" && grep -q 'MPV_RENDER_HAS_DRAWN_FRAME_INFO 1' "$H"; then
  pass "header dist/include/mpv/render.h: MPV_RENDER_PARAM_DRAWN_FRAME_INFO = 23, mpv_render_drawn_frame_info, marker"
else
  fail "header dist/include/mpv/render.h: patched declarations missing"
fi
for src in "$RUN/src/mpv/include/mpv/render.h" "$RUN/src/mpv/video/out/vo_libmpv.c" "$H"; do
  if grep -q 'Change notice (LGPL-2.1 section 2(b)): this file was modified on 2026-12-07' "$src" 2>/dev/null; then
    pass "dated change notice present: ${src#$RUN/}"
  else
    fail "dated change notice missing: ${src#$RUN/}"
  fi
done
grep -q 'MPV_RENDER_PARAM_DRAWN_FRAME_INFO' "$RUN/src/mpv/video/out/vo_libmpv.c" && pass "patched vo_libmpv.c fills MPV_RENDER_PARAM_DRAWN_FRAME_INFO" || fail "vo_libmpv.c not patched"

# ---- Atlas helper: run a copy of an app bundle's executable --------------------------------
# atlas_exec LABEL APP ENVSPEC OUTFILE -> sets AT_EXIT (command exit code, -1 if Atlas failed)
json_field() { /usr/bin/python3 -I -c 'import json,sys
d=json.load(sys.stdin)
for k in sys.argv[1].split("."):
    d = d.get(k) if isinstance(d, dict) else None
print("" if d is None else d)' "$1"; }
AT_PLANS=()
atlas_exec() {
  local label="$1" app="$2" envspec="$3" out="$4" zip man plan reply
  AT_EXIT=-1
  command -v atlas >/dev/null || { fail "atlas not found: app runtime checks need the Atlas helper (no local launch)"; return 1; }
  zip="$EV/atlas-$label.zip"; man="$EV/atlas-$label.toml"
  rm -f "$zip"
  ditto -c -k --sequesterRsrc --keepParent "$app" "$zip" || { fail "[$label] zip failed"; return 1; }
  printf '[[files]]\nsource = "%s"\ntarget = "atlas-work/sfv-mediastack-check/%s.zip"\n' "$zip" "$label" > "$man"
  reply="$(atlas environment "$man" 2>&1)" || { fail "[$label] atlas environment preview: $reply"; return 1; }
  plan="$(printf '%s' "$reply" | json_field planId)"
  [ -n "$plan" ] || { fail "[$label] no planId: $reply"; return 1; }
  reply="$(atlas environment apply "$plan" 2>&1)" || { fail "[$label] atlas environment apply: $reply"; return 1; }
  AT_PLANS+=("$plan")
  rm -f "$zip"   # Atlas keeps its own snapshot until rollback
  reply="$(atlas run --timeout 120 -- /bin/sh -c 'set -e; w="$HOME/atlas-work/sfv-mediastack-check"; rm -rf "$w/$1"; mkdir -p "$w/$1"; /usr/bin/ditto -x -k "$w/$1.zip" "$w/$1"; ls "$w/$1"' sh "$label" 2>&1)"
  if [ "$(printf '%s' "$reply" | json_field exitCode)" != 0 ]; then fail "[$label] unzip in helper: $reply"; return 1; fi
  reply="$(atlas run --timeout 120 -- /bin/sh -c 'w="$HOME/atlas-work/sfv-mediastack-check/$1"; cd "$w" || exit 97; exec /usr/bin/env $3 "$w/$2/Contents/MacOS/$4" 2>&1' sh "$label" "$(basename "$app")" "$envspec" "$APP_EXE_NAME" 2>&1)"
  printf '%s' "$reply" > "$out.json"
  printf '%s' "$reply" | json_field output > "$out"
  AT_EXIT="$(printf '%s' "$reply" | json_field exitCode)"
  [ -n "$AT_EXIT" ] || AT_EXIT="signal:$(printf '%s' "$reply" | json_field signal)"
  note "[$label] helper run: exit=$AT_EXIT timedOut=$(printf '%s' "$reply" | json_field timedOut) output=$(wc -l < "$out" | tr -d ' ') lines -> $out"
  atlas run -- /bin/sh -c 'rm -rf "$HOME/atlas-work/sfv-mediastack-check/$1"' sh "$label" > "$EV/atlas-$label-rm.json" 2>&1 \
    || fail "[$label] could not remove the extracted copy in the helper: $(cat "$EV/atlas-$label-rm.json")"
  return 0
}

# verify_receipt LABEL APP RECEIPT EXIT
verify_receipt() {
  local label="$1" app="$2" out="$3" st="$4" fw helper_app lib n path sym img
  if [ "$st" = 0 ]; then pass "[$label] self-check exit 0"; else fail "[$label] self-check exit $st"; fi
  grep -q '^MEDIASTACK HOST arch=arm64 ' "$out" && pass "[$label] ran as arm64: $(grep -m1 '^MEDIASTACK HOST arch' "$out" | cut -d' ' -f3-)" || fail "[$label] no arm64 HOST line"
  helper_app="$(grep -m1 '^MEDIASTACK HOST arch=' "$out" | sed -nE 's/.* exe=(.*)\/Contents\/MacOS\/.*/\1/p')"
  fw="$helper_app/Contents/Frameworks"
  [ "$(basename "$helper_app")" = "$(basename "$app")" ] && pass "[$label] receipt comes from the app executable: $helper_app" || fail "[$label] receipt exe is not the app: '$helper_app'"
  local fails; fails="$(grep -c '^MEDIASTACK RESULT [^ ]* fail ' "$out")"
  [ "$fails" -eq 0 ] || fail "[$label] RESULT failures: $(grep '^MEDIASTACK RESULT [^ ]* fail ' "$out" | tr '\n' ';')"
  for key in ffmpeg.version ffmpeg.license ffmpeg.demuxer.matroska ffmpeg.decoder.h264 mpv.create mpv.initialize mpv.version same.ffmpeg mpv.render_context.sw mpv.drawn_frame_info; do
    if grep -q "^MEDIASTACK RESULT $key ok " "$out"; then pass "[$label] $(grep -m1 "^MEDIASTACK RESULT $key ok " "$out" | cut -d' ' -f3-)"
    else fail "[$label] $key not ok"; fi
  done
  grep '^MEDIASTACK VERSION ' "$out" | sed "s/^MEDIASTACK /INFO  [$label] /" | tee -a "$SUMMARY"
  grep -q '^MEDIASTACK VERSION libmpv="mpv v0.42.0"' "$out" && grep -q '^MEDIASTACK VERSION ffmpeg="9.1" libavformat=' "$out" \
    && pass "[$label] logged libmpv and libavformat versions" || fail "[$label] version lines missing"
  for lib in "${DIST_LIBS[@]}"; do
    n="$(grep -cE "^MEDIASTACK IMAGE [0-9]+ .*/${lib//./[.]}\$" "$out")"
    path="$(grep -E "^MEDIASTACK IMAGE [0-9]+ .*/${lib//./[.]}\$" "$out" | head -1 | cut -d' ' -f4-)"
    if [ "$n" -eq 1 ] && [ "$path" = "$fw/$lib" ]; then pass "[$label] receipt: $lib loaded once from the app's Contents/Frameworks"
    else fail "[$label] receipt: $lib count=$n path='$path'"; fi
  done
  for sym in avformat_open_input:libavformat avcodec_find_decoder:libavcodec av_version_info:libavutil sws_getContext:libswscale mpv_create:libmpv mpv_render_context_render:libmpv; do
    path="$(grep -m1 "^MEDIASTACK SYMBOL ${sym%%:*} " "$out" | cut -d' ' -f4-)"
    img="$(grep -E "^MEDIASTACK IMAGE [0-9]+ $fw/${sym##*:}[.][0-9]+[.]dylib\$" "$out" | head -1 | cut -d' ' -f4-)"
    if [ -n "$path" ] && [ "$path" = "$img" ]; then pass "[$label] app symbol ${sym%%:*} -> ${path#$helper_app/}"
    else fail "[$label] symbol ${sym%%:*} -> '$path' vs image '$img'"; fi
  done
  local media outside
  media="$(grep -E '^MEDIASTACK IMAGE [0-9]+ .*/lib(mpv|avformat|avcodec|avutil|avfilter|avdevice|swscale|swresample|placebo|ass|freetype|harfbuzz|fribidi)[.][0-9]' "$out")"
  outside="$(printf '%s\n' "$media" | grep -v "^MEDIASTACK IMAGE [0-9]* $fw/" | grep -c .)"
  if [ -z "$media" ] || [ "$outside" -ne 0 ]; then
    fail "[$label] media libraries outside the app bundle (or none found): $outside"
  else
    pass "[$label] no media library loaded from outside the app bundle"
  fi
}

# ---- apps ----------------------------------------------------------------------------------
check_app() {
  local role="$1" app="$2" exe fw x lib id ents info auth flags
  exe="$app/Contents/MacOS/$APP_EXE_NAME"; fw="$app/Contents/Frameworks"
  [ -x "$exe" ] || { fail "[$role] executable missing: $exe"; return; }
  note "[$role] app: $app"
  x="$(lipo -archs "$exe")"
  [ "$x" = arm64 ] && pass "[$role] lipo app executable: arm64" || fail "[$role] lipo app executable: '$x'"
  x="$(vtool -arch arm64 -show-build "$exe" | awk '$1=="minos"{print $2; exit}')"
  ver_eq "$x" "$MINOS_WANT" && pass "[$role] app executable minos=$x" || fail "[$role] app executable minos='$x'"
  x="$(/usr/libexec/PlistBuddy -c 'Print :LSMinimumSystemVersion' "$app/Contents/Info.plist" 2>/dev/null)"
  ver_eq "$x" "$MINOS_WANT" && pass "[$role] LSMinimumSystemVersion=$x" || fail "[$role] LSMinimumSystemVersion='$x'"
  x="$(otool -l "$exe" | awk '/cmd LC_RPATH/{getline; getline; print $2}')"
  printf '%s\n' "$x" | grep -qx '@executable_path/../Frameworks' \
    && pass "[$role] executable LC_RPATH has @executable_path/../Frameworks" || fail "[$role] executable lacks @executable_path/../Frameworks rpath"
  # Debug builds put the code in "<name>.debug.dylib" (Xcode's debug dylib); the stub loads it.
  local code="$exe"
  [ -f "$exe.debug.dylib" ] && { code="$exe.debug.dylib"; note "[$role] app code is in $(basename "$code") (Xcode Debug stub layout)"; }
  for lib in libmpv libavformat libavcodec libavutil libswscale; do
    id="$(otool -L "$code" | awk '{print $1}' | grep -E "^@rpath/$lib[.][0-9]+[.]dylib\$" | head -1)"
    [ -n "$id" ] && [ -f "$fw/${id#@rpath/}" ] && pass "[$role] $(basename "$code") links $id (embedded)" || fail "[$role] $(basename "$code") does not link an embedded $lib"
  done
  for lib in "${DIST_LIBS[@]}"; do
    if [ ! -f "$fw/$lib" ]; then fail "[$role] Contents/Frameworks lacks $lib"; continue; fi
    [ "$(uuid_of "$fw/$lib")" = "$(uuid_of "$DIST/lib/$lib")" ] && pass "[$role] $lib is the dist build (LC_UUID $(uuid_of "$fw/$lib"))" \
      || fail "[$role] $lib LC_UUID differs from dist"
    check_dylib "$fw/$lib" "[$role] Frameworks/$lib" "$fw" "$([ "$role" = release ] && echo devid || echo any)"
  done
  # Other Mach-O in the bundle (Sparkle etc.): reported, not part of the media stack.
  while IFS= read -r -d '' x; do
    case "$x" in "$fw"/lib*.dylib|"$exe") continue ;; esac
    lipo -archs "$x" >/dev/null 2>&1 && note "[$role] other Mach-O ${x#$app/}: $(lipo -archs "$x")"
  done < <(find "$app/Contents" -type f -print0)
  if codesign --verify --strict --deep --verbose=2 "$app" > "$EV/$role-codesign-deep.txt" 2>&1; then
    pass "[$role] codesign --verify --strict --deep"
  else
    fail "[$role] codesign --verify --strict --deep: $(tr '\n' ' ' < "$EV/$role-codesign-deep.txt")"
  fi
  info="$(codesign -dvv "$app" 2>&1)"
  auth="$(printf '%s\n' "$info" | awk -F= '/^Authority=/{print $2; exit}')"
  flags="$(printf '%s\n' "$info" | awk '/^CodeDirectory/{for(i=1;i<=NF;i++) if($i ~ /^flags=/) print $i}' | head -1)"
  ents="$(codesign -d --entitlements - --xml "$app" 2>/dev/null | tr -d '\0')"
  printf '%s\n' "$ents" > "$EV/$role-entitlements.plist"
  note "[$role] app signature: ${auth:-adhoc}, $flags, entitlement keys: $(printf '%s' "$ents" | grep -o '<key>[^<]*</key>' | sed 's/<[^>]*>//g' | tr '\n' ' ')"
  if [ "$role" = release ]; then
    case "$auth" in "Developer ID Application:"*) pass "[release] signed with Developer ID ($auth)" ;; *) fail "[release] authority '$auth'" ;; esac
    printf '%s' "$flags" | grep -q runtime && pass "[release] hardened runtime on the app" || fail "[release] no hardened runtime: $flags"
    if printf '%s' "$ents" | grep -qE 'disable-library-validation|allow-dyld-environment-variables|allow-unsigned-executable-memory|get-task-allow'; then
      fail "[release] weakening entitlement present: $(printf '%s' "$ents" | grep -oE 'com[.]apple[.][a-z.-]+' | tr '\n' ' ')"
    else
      pass "[release] no library-validation, dyld-environment or get-task-allow entitlement (library validation on)"
    fi
  else
    printf '%s' "$ents" | grep -q 'com.apple.security.cs.disable-library-validation' \
      && pass "[debug] Debug-only entitlement com.apple.security.cs.disable-library-validation present (documented choice)" \
      || note "[debug] no disable-library-validation entitlement (signature: ${auth:-adhoc}, $flags)"
  fi

  local out="$EV/$role-selfcheck.txt"
  atlas_exec "$role" "$app" "SFV_MEDIASTACK_SELFCHECK=1" "$out" && verify_receipt "$role" "$app" "$out" "$AT_EXIT"

  # Harmless when the variable is absent: same binary, no variable, still exits before any UI?
  # Not run: without the variable the app starts normally (NSApplication, Sparkle), which is not a
  # headless command. The gate is a getenv() == "1" test at the top of the constructor.

  if [ "$role" = release ]; then
    # Library-validation negative control: a copy with one dylib re-signed ad hoc (no team).
    local lv="$RUN/lv-control" lvapp
    rm -rf "$lv"; mkdir -p "$lv"
    ditto "$app" "$lv/$(basename "$app")"
    lvapp="$lv/$(basename "$app")"
    codesign --force --sign - "$lvapp/Contents/Frameworks/libass.9.dylib" 2> "$EV/lv-resign.txt" || fail "ad-hoc re-sign failed: $(cat "$EV/lv-resign.txt")"
    note "negative control: $(codesign -dvv "$lvapp/Contents/Frameworks/libass.9.dylib" 2>&1 | grep -E '^Signature=|^TeamIdentifier=' | tr '\n' ' ')"
    out="$EV/release-lv-control.txt"
    if atlas_exec lvcontrol "$lvapp" "SFV_MEDIASTACK_SELFCHECK=1" "$out"; then
      if [ "$AT_EXIT" != 0 ] && grep -qiE 'Library not loaded|code signature' "$out" && grep -qiE 'different Team IDs|Team ID|library validation|not valid for use in process' "$out" && ! grep -q '^MEDIASTACK SUMMARY' "$out"; then
        pass "[release] library validation refused the ad-hoc re-signed libass ($AT_EXIT): $(grep -m1 -oE "not valid for use in process: [^']*Team IDs" "$out" | head -1)"
      else
        fail "[release] tampered-library control was not refused (exit $AT_EXIT): $(head -5 "$out" | tr '\n' ' ' | cut -c1-300)"
      fi
    fi
    rm -rf "$lv"
  fi
}

[ -n "$DEBUG_APP" ] && check_app debug "$DEBUG_APP"
[ -n "$RELEASE_APP" ] && check_app release "$RELEASE_APP"
[ -z "$DEBUG_APP$RELEASE_APP" ] && note "no app given: the app receipt (required for task 1.1) was not checked in this run"

# ---- Atlas cleanup: undo every copy into the helper, newest first ---------------------------
for (( i=${#AT_PLANS[@]}-1; i>=0; i-- )); do
  r="$(atlas environment rollback "${AT_PLANS[$i]}" --apply 2>&1)"
  if printf '%s' "$r" | grep -q 'rolledBack'; then note "atlas rollback ${AT_PLANS[$i]}: rolledBack"
  else fail "atlas rollback ${AT_PLANS[$i]}: $r"; fi
done

# ---- compressed size -----------------------------------------------------------------------
zipsize() { local z="$EV/size-$1.zip"; rm -f "$z"; ditto -c -k --sequesterRsrc --keepParent "$2" "$z" && stat -f %z "$z"; rm -f "$z"; }
mib() { awk -v b="$1" 'BEGIN {printf "%.1f MiB", b / 1048576}'; }
FWZ="$(mkdir -p "$EV/fwz/MediaStack" && cp "$DIST"/lib/*.dylib "$EV/fwz/MediaStack/" && zipsize mediastack "$EV/fwz/MediaStack")"; rm -rf "$EV/fwz"
note "size: media-stack dylibs (dist, signed) uncompressed=$(du -sk "$DIST/lib" | cut -f1) KiB, zip=$FWZ bytes ($(mib "$FWZ"))"
for pair in "release:$RELEASE_APP" "debug:$DEBUG_APP" "baseline:$BASELINE_APP"; do
  role="${pair%%:*}"; app="${pair#*:}"
  [ -n "$app" ] || continue
  z="$(zipsize "$role" "$app")"
  ver="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$app/Contents/Info.plist" 2>/dev/null)"
  note "size: $role app $ver ($(lipo -archs "$app/Contents/MacOS/$APP_EXE_NAME")) uncompressed=$(du -sk "$app" | cut -f1) KiB, zip=$z bytes ($(mib "$z"))"
  printf '%s\t%s\t%s\n' "$role" "$ver" "$z" >> "$EV/sizes.tsv"
done

echo | tee -a "$SUMMARY"
note "evidence: $EV"
printf 'FAILURES=%d\n' "$FAILS" | tee -a "$SUMMARY"
[ "$FAILS" -eq 0 ]
