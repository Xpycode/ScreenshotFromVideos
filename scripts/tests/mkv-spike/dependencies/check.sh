#!/usr/bin/env bash
# Task 1.2 check: verify the signed probe bundle built by build.sh and run its arm64 slice.
#
# Usage: check.sh RUN_DIR
#
# Checks (every embedded Mach-O, recursively, per slice):
#   lipo     exactly arm64 + x86_64
#   vtool    platform MACOS, minos <= 15.0
#   otool    load commands only @rpath/@loader_path/@executable_path or allowlisted /usr/lib,
#            /System libraries known on macOS 15 (anything else fails for review);
#            @rpath deps resolve inside Contents/Frameworks; LC_RPATH bundle-relative;
#            dylib ids are @rpath/<file>; no /opt/homebrew, /usr/local or /Users paths
#   codesign strict --deep verify of the app, strict verify of each file, Developer ID authority,
#            team FDMSRXXN73, hardened runtime flag, no entitlements (library validation kept)
# Runtime: runs the arm64 slice and checks its loaded-image receipt: exactly one image each of
#   libavformat/libavcodec/libavutil (and libmpv), all inside the bundle, and the probe's own FFmpeg
#   symbols resolve to those same images. x86_64 runtime is run only if this host can execute
#   x86_64 code; otherwise it is reported OPEN (not a failure).
# Task 2.3 (libmpv drawn-frame patch):
#   patch    every `patch` row of sources.lock: file SHA-256 matches the lock and the build's
#            RUN/logs/patches-applied.tsv shows it applied to both arm64 and x86_64 sources
#   header   MPV_RENDER_PARAM_DRAWN_FRAME_INFO and mpv_render_drawn_frame_info present in the
#            installed render.h of both slices (RUN/prefix/<arch>) and in RUN/universal/include
#   runtime  the probe opens PROBE_MKV (default: task 1.1 Fixture A) paused and must report
#            "no picture" before any file, then the first picture with pts == DRAWN_FIRST_PTS
#            (default 0) and a frame_id, then a redraw with the same frame_id
# Writes evidence to RUN_DIR/evidence/. Exits nonzero if any check fails.
set -uo pipefail

RUN="${1:?usage: check.sh RUN_DIR}"
RUN="$(cd "$RUN" && pwd)" || exit 2
APP="$RUN/bundle/MKVSpikeProbe.app"
FW="$APP/Contents/Frameworks"
EXE="$APP/Contents/MacOS/mkv-probe"
EV="$RUN/evidence"
TEAM="FDMSRXXN73"
HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/../../../.." && pwd)"
if [ -z "${PROBE_MKV:-}" ]; then
  PROBE_MKV="$(ls -d "$ROOT"/build/mkv-spike/run-1.1-*/"Prüfung clips/Fixture A – VFR hold.mkv" 2>/dev/null | tail -1)"
fi
DRAWN_FIRST_PTS="${DRAWN_FIRST_PTS:-0}"
MAX_MINOS="15.0"
mkdir -p "$EV"
SUMMARY="$EV/check-summary.txt"
: > "$SUMMARY"

FAILS=0
OPEN=()
pass() { printf 'PASS  %s\n' "$*" | tee -a "$SUMMARY"; }
fail() { printf 'FAIL  %s\n' "$*" | tee -a "$SUMMARY"; FAILS=$((FAILS + 1)); }
note() { printf 'INFO  %s\n' "$*" | tee -a "$SUMMARY"; }
open_gate() { printf 'OPEN  %s\n' "$*" | tee -a "$SUMMARY"; OPEN+=("$*"); }

note "check.sh started $(date '+%Y-%m-%d %H:%M:%S %Z') host=$(uname -m) macOS=$(sw_vers -productVersion)"
note "drawn-frame test file: ${PROBE_MKV:-<none>} (expected first pts ${DRAWN_FIRST_PTS} s)"
[ -n "${PROBE_MKV:-}" ] && [ -f "$PROBE_MKV" ] || fail "drawn-frame test file not found (set PROBE_MKV)"
[ -x "$EXE" ] || { fail "probe executable missing: $EXE"; echo "FAILURES=$FAILS"; exit 1; }

# version compare: returns 0 if $1 <= $2 (dotted numeric)
ver_le() {
  local a b
  a="$(printf '%s' "$1" | awk -F. '{printf "%05d%05d%05d", $1, $2, $3}')"
  b="$(printf '%s' "$2" | awk -F. '{printf "%05d%05d%05d", $1, $2, $3}')"
  [ "$a" -le "$b" ]
}

# ---- enumerate every Mach-O inside the bundle --------------------------------------------
MACHOS=()
while IFS= read -r -d '' f; do
  if lipo -archs "$f" >/dev/null 2>&1; then MACHOS+=("$f"); fi
done < <(find "$APP" -type f -print0)
note "embedded Mach-O files: ${#MACHOS[@]}"
[ ${#MACHOS[@]} -ge 2 ] || fail "expected the executable plus dylibs, found ${#MACHOS[@]} Mach-O files"

: > "$EV/macho-inventory.tsv"
printf 'file\tarchs\tsha256\tbytes\n' >> "$EV/macho-inventory.tsv"

for f in "${MACHOS[@]}"; do
  rel="${f#$APP/}"
  archs="$(lipo -archs "$f")"
  printf '%s\t%s\t%s\t%s\n' "$rel" "$archs" "$(shasum -a 256 "$f" | awk '{print $1}')" "$(stat -f %z "$f")" >> "$EV/macho-inventory.tsv"

  # lipo: exactly the two supported slices
  sorted="$(printf '%s\n' $archs | sort | tr '\n' ' ')"
  if [ "$sorted" = "arm64 x86_64 " ]; then pass "lipo $rel: $archs"; else fail "lipo $rel: '$archs' (want arm64 x86_64)"; fi

  for a in arm64 x86_64; do
    printf '%s\n' $archs | grep -qx "$a" || continue
    # vtool: platform and minimum OS
    build="$(vtool -arch "$a" -show-build "$f" 2>&1)"
    platform="$(printf '%s\n' "$build" | awk '$1=="platform"{print $2; exit}')"
    minos="$(printf '%s\n' "$build" | awk '$1=="minos"{print $2; exit}')"
    if [ -z "$minos" ]; then
      # LC_VERSION_MIN_MACOSX form
      minos="$(printf '%s\n' "$build" | awk '$1=="version"{print $2; exit}')"
      platform="${platform:-MACOS(min)}"
    fi
    if [ "$platform" = "MACOS" ] && [ -n "$minos" ] && ver_le "$minos" "$MAX_MINOS"; then
      pass "vtool $rel [$a]: platform=$platform minos=$minos"
    else
      fail "vtool $rel [$a]: platform='$platform' minos='$minos' (want MACOS, <= $MAX_MINOS)"
    fi

    # otool -L: load paths
    bad=""
    deps="$(otool -arch "$a" -L "$f" | tail -n +2 | awk '{print $1}')"
    id="$(otool -arch "$a" -D "$f" | tail -n +2 | head -1)"
    while IFS= read -r d; do
      [ -z "$d" ] && continue
      [ "$d" = "$id" ] && continue
      case "$d" in
        @rpath/*)
          [ -f "$FW/${d#@rpath/}" ] || bad="$bad unresolved:$d" ;;
        @loader_path/*|@executable_path/*) ;;
        /usr/lib/*|/System/Library/*)
          # allowlist: system libraries present on macOS 15 that this stack is expected to use
          case "${d##*/}" in
            libSystem.B.dylib|libc++.1.dylib|libz.1.dylib|libiconv.2.dylib|ApplicationServices|\
            AudioToolbox|AudioUnit|CoreAudio|CoreFoundation|CoreMedia|CoreServices|CoreText|\
            CoreVideo|OpenGL|VideoToolbox|Security|Foundation|IOKit|IOSurface|QuartzCore|Metal) ;;
            *) bad="$bad unexpected-system-dep:$d" ;;
          esac ;;
        *) bad="$bad $d" ;;
      esac
    done <<< "$deps"
    case "$f" in
      *.dylib)
        [ "$id" = "@rpath/$(basename "$f")" ] || bad="$bad id:$id" ;;
    esac
    rpaths="$(otool -arch "$a" -l "$f" | awk '/cmd LC_RPATH/{getline; getline; print $2}')"
    while IFS= read -r rp; do
      [ -z "$rp" ] && continue
      case "$rp" in @executable_path/*|@loader_path/*|@executable_path|@loader_path) ;; *) bad="$bad rpath:$rp" ;; esac
    done <<< "$rpaths"
    if otool -arch "$a" -l "$f" | grep -E '^\s+(name|path) ' | grep -qE '/opt/homebrew|/usr/local|/Users/'; then
      bad="$bad load-command-mentions-host-path"
    fi
    if [ -z "$bad" ]; then
      pass "otool $rel [$a]: $(printf '%s\n' "$deps" | grep -c .) load paths ok, rpaths=[$(printf '%s' "$rpaths" | tr '\n' ' ')]"
    else
      fail "otool $rel [$a]:$bad"
    fi
  done

  # codesign: per-file strict verify, identity, team, hardened runtime, no entitlements
  if codesign --verify --strict --verbose=1 "$f" >/dev/null 2>"$EV/codesign-verify.tmp"; then
    info="$(codesign -dvv "$f" 2>&1)"
    auth="$(printf '%s\n' "$info" | awk -F= '/^Authority=/{print $2; exit}')"
    team="$(printf '%s\n' "$info" | awk -F= '/^TeamIdentifier=/{print $2; exit}')"
    flags="$(printf '%s\n' "$info" | awk '/^CodeDirectory/{for(i=1;i<=NF;i++) if($i ~ /^flags=/) print $i}' | head -1)"
    ents="$(codesign -d --entitlements - --xml "$f" 2>/dev/null | tr -d '\0')"
    problems=""
    case "$auth" in "Developer ID Application:"*) ;; *) problems="$problems authority='$auth'" ;; esac
    [ "$team" = "$TEAM" ] || problems="$problems team='$team'"
    printf '%s' "$flags" | grep -q 'runtime' || problems="$problems flags='$flags'(no runtime)"
    printf '%s' "$ents" | grep -q 'disable-library-validation' && problems="$problems disable-library-validation"
    printf '%s' "$ents" | grep -q 'allow-dyld-environment-variables' && problems="$problems allow-dyld-environment-variables"
    if [ -z "$problems" ]; then pass "codesign $rel: strict ok, '$auth', team=$team, $flags"
    else fail "codesign $rel:$problems"; fi
  else
    fail "codesign $rel: strict verify failed: $(tr '\n' ' ' < "$EV/codesign-verify.tmp")"
  fi
done
rm -f "$EV/codesign-verify.tmp"

# ---- static: probe and libmpv name the same libav* install names (per slice) ---------------
MPVLIB="$(ls "$FW"/libmpv.*.dylib 2>/dev/null | head -1)"
for a in arm64 x86_64; do
  for lib in libavformat libavcodec libavutil; do
    p_name="$(otool -arch "$a" -L "$EXE" | awk '{print $1}' | grep -E "/$lib[.]" | head -1)"
    m_name="$(otool -arch "$a" -L "$MPVLIB" | awk '{print $1}' | grep -E "/$lib[.]" | head -1)"
    if [ -n "$p_name" ] && [ "$p_name" = "$m_name" ] && [ -f "$FW/${p_name#@rpath/}" ]; then
      pass "install name [$a] $lib: probe and libmpv both load $p_name"
    else
      fail "install name [$a] $lib: probe='$p_name' libmpv='$m_name'"
    fi
  done
done

# ---- task 2.3: source patch hashes and patched public header per slice ----------------------
while IFS=$'\t' read -r kind comp file sha purpose; do
  actual="$(shasum -a 256 "$HERE/$file" 2>/dev/null | awk '{print $1}')"
  if [ "$actual" = "$sha" ]; then pass "patch file $file sha256=$actual (matches sources.lock)"
  else fail "patch file $file sha256='$actual' lock='$sha'"; fi
  for a in arm64 x86_64; do
    if awk -F'\t' -v a="$a" -v c="$comp" -v f="$file" -v h="$sha" \
        '$1==a && $2==c && $3==f && $4==h {found=1} END {exit !found}' "$RUN/logs/patches-applied.tsv" 2>/dev/null; then
      pass "patch applied [$a] $comp: $file sha256=$sha (build log)"
    else
      fail "patch not recorded as applied [$a] $comp: $file"
    fi
  done
done < <(grep -v '^#' "$HERE/sources.lock" | awk -F'\t' '$1 == "patch"')
for h in "$RUN/prefix/arm64/include/mpv/render.h" "$RUN/prefix/x86_64/include/mpv/render.h" "$RUN/universal/include/mpv/render.h"; do
  rel="${h#$RUN/}"
  if grep -q 'MPV_RENDER_PARAM_DRAWN_FRAME_INFO = 23,' "$h" 2>/dev/null && \
     grep -q '} mpv_render_drawn_frame_info;' "$h" && grep -q 'MPV_RENDER_HAS_DRAWN_FRAME_INFO 1' "$h"; then
    pass "header $rel: MPV_RENDER_PARAM_DRAWN_FRAME_INFO = 23, mpv_render_drawn_frame_info (sha256 $(shasum -a 256 "$h" | cut -c1-16)...)"
  else
    fail "header $rel: patched declarations missing"
  fi
done

# ---- whole-bundle signature ----------------------------------------------------------------
if codesign --verify --strict --deep --verbose=2 "$APP" > "$EV/codesign-deep.txt" 2>&1; then
  pass "codesign --verify --strict --deep $APP"
else
  fail "codesign --verify --strict --deep: $(tr '\n' ' ' < "$EV/codesign-deep.txt")"
fi
codesign -dvvv "$APP" > "$EV/codesign-app.txt" 2>&1
note "signing identity class: $(awk -F= '/^Authority=/{print $2; exit}' "$EV/codesign-app.txt") (not notarized, no secure timestamp)"

# ---- compressed dependency size ------------------------------------------------------------
rm -f "$EV/Frameworks.zip" "$EV/MKVSpikeProbe.app.zip"
if ditto -c -k --sequesterRsrc --keepParent "$FW" "$EV/Frameworks.zip" && \
   ditto -c -k --sequesterRsrc --keepParent "$APP" "$EV/MKVSpikeProbe.app.zip"; then
  raw="$(du -sk "$FW" | awk '{print $1}')"
  z="$(stat -f %z "$EV/Frameworks.zip")"
  za="$(stat -f %z "$EV/MKVSpikeProbe.app.zip")"
  note "size: Frameworks uncompressed=${raw} KiB, Frameworks zip=${z} bytes ($((z / 1024 / 1024)) MiB), whole probe app zip=${za} bytes (universal)"
else
  fail "ditto compression failed"
fi

# ---- runtime receipt -----------------------------------------------------------------------
verify_receipt() {  # $1 arch, $2 output file, $3 exit status
  local a="$1" out="$2" st="$3" lib n path sym
  if [ "$st" -eq 0 ]; then pass "probe [$a] exit 0"; else fail "probe [$a] exit $st"; fi
  grep -q "^HOST arch_executed=$a " "$out" && pass "probe [$a] executed as $(grep '^HOST arch_executed' "$out" | cut -d' ' -f2-3)" \
    || fail "probe [$a] did not report arch_executed=$a"
  local fails
  fails="$(grep -c '^RESULT [^ ]* fail ' "$out")"
  [ "$fails" -eq 0 ] || fail "probe [$a] required RESULT failures: $(grep '^RESULT [^ ]* fail ' "$out" | tr '\n' ';')"
  for key in ffmpeg.demuxer.matroska ffmpeg.decoder.h264 ffmpeg.open.tiny mpv.create mpv.initialize same.ffmpeg_version mpv.render_context.sw; do
    if grep -q "^RESULT $key ok " "$out"; then pass "probe [$a] $(grep "^RESULT $key ok " "$out" | cut -d' ' -f2-)"
    else fail "probe [$a] $key not ok"; fi
  done
  for key in mpv.drawn.no_picture mpv.drawn.first_picture mpv.drawn.redraw mpv.drawn.without_param; do
    if grep -q "^RESULT $key ok " "$out"; then pass "probe [$a] $(grep "^RESULT $key ok " "$out" | cut -d' ' -f2-)"
    else fail "probe [$a] $key not ok: $(grep "^RESULT $key " "$out" | cut -d' ' -f3-)"; fi
  done
  local first_pts
  first_pts="$(grep '^DRAWN first_picture ' "$out" | sed -nE 's/.* pts=([-0-9.]+) .*/\1/p')"
  if [ -n "$first_pts" ] && awk -v p="$first_pts" -v w="$DRAWN_FIRST_PTS" 'BEGIN {d = p - w; exit !(d < 0.0005 && d > -0.0005)}'; then
    pass "probe [$a] drawn first picture pts=$first_pts matches the file's first picture ($DRAWN_FIRST_PTS s)"
  else
    fail "probe [$a] drawn first picture pts='$first_pts', want $DRAWN_FIRST_PTS"
  fi
  grep '^DRAWN ' "$out" | sed "s/^/INFO  probe [$a] /" | tee -a "$SUMMARY"
  for key in ffmpeg.decoder.hevc ffmpeg.decoder.aac mpv.render_context.opengl mpv.drawn.after_stop; do
    note "probe [$a] $(grep "^RESULT $key " "$out" | cut -d' ' -f2- || echo "$key missing")"
  done
  for lib in libavformat libavcodec libavutil libswscale libswresample libavfilter libmpv libplacebo libass; do
    n="$(grep -cE "^IMAGE [0-9]+ .*/$lib[.][^/]*dylib$" "$out")"
    path="$(grep -E "^IMAGE [0-9]+ .*/$lib[.][^/]*dylib$" "$out" | head -1 | cut -d' ' -f3-)"
    if [ "$n" -eq 1 ] && [ "${path#$FW/}" != "$path" ]; then
      pass "receipt [$a] $lib loaded once from bundle: ${path#$APP/}"
    else
      fail "receipt [$a] $lib: count=$n path='$path'"
    fi
  done
  for sym in avformat_open_input:libavformat avcodec_find_decoder:libavcodec av_version_info:libavutil mpv_create:libmpv; do
    path="$(grep "^SYMBOL ${sym%%:*} " "$out" | cut -d' ' -f3-)"
    img="$(grep -E "^IMAGE [0-9]+ .*/${sym##*:}[.][^/]*dylib$" "$out" | head -1 | cut -d' ' -f3-)"
    if [ -n "$path" ] && [ "$path" = "$img" ]; then pass "receipt [$a] probe symbol ${sym%%:*} -> same image ${path#$APP/}"
    else fail "receipt [$a] symbol ${sym%%:*} -> '$path' vs image '$img'"; fi
  done
  if grep -E '^IMAGE ' "$out" | grep -qE '/opt/homebrew|/usr/local|/build/mkv-spike/.*/(prefix|universal)/'; then
    fail "receipt [$a] loaded a non-bundled media library: $(grep -E '^IMAGE ' "$out" | grep -E '/opt/homebrew|/usr/local|/(prefix|universal)/' | tr '\n' ';')"
  else
    pass "receipt [$a] no Homebrew, /usr/local or build-tree images loaded"
  fi
}

SCR="$RUN/probe-scratch"
mkdir -p "$SCR"
for a in arm64 x86_64; do
  out="$EV/probe-$a.txt"
  if arch "-$a" /usr/bin/true >/dev/null 2>&1; then
    # Hardened runtime: DYLD_* variables are ignored, so the in-process receipt is the evidence.
    arch "-$a" "$EXE" "$SCR" ${PROBE_MKV:+"$PROBE_MKV"} > "$out" 2>&1
    st=$?
    verify_receipt "$a" "$out" "$st"
    if [ "$a" = x86_64 ] && [ "$(uname -m)" = arm64 ]; then
      note "x86_64 executed under Rosetta translation (translated=$(grep -o 'translated=[01]' "$out" | head -1))"
    fi
  else
    open_gate "runtime load of the $a slice: this host ($(uname -m)) cannot execute $a code (Rosetta not installed); slice verified statically only"
  fi
done

# ---- library validation control (arm64) ----------------------------------------------------
# A copy of the bundle with one dylib re-signed ad hoc (no team) must be refused by dyld.
if arch -arm64 /usr/bin/true >/dev/null 2>&1; then
  LV="$RUN/lv-control"
  rm -rf "$LV"; mkdir -p "$LV"
  cp -R "$APP" "$LV/"
  codesign --force --sign - "$LV/MKVSpikeProbe.app/Contents/Frameworks/libass.9.dylib" 2>/dev/null
  arch -arm64 "$LV/MKVSpikeProbe.app/Contents/MacOS/mkv-probe" "$SCR" > "$EV/library-validation-control.txt" 2>&1
  st=$?
  if [ "$st" -ne 0 ] && grep -q 'different Team IDs' "$EV/library-validation-control.txt"; then
    pass "library validation [arm64]: ad-hoc re-signed libass refused by dyld (exit $st, 'different Team IDs')"
  else
    fail "library validation [arm64]: tampered-team control was not refused (exit $st)"
  fi
  rm -rf "$LV"
fi

echo | tee -a "$SUMMARY"
note "evidence: $EV"
printf 'FAILURES=%d OPEN_GATES=%d\n' "$FAILS" "${#OPEN[@]}" | tee -a "$SUMMARY"
[ "$FAILS" -eq 0 ]
