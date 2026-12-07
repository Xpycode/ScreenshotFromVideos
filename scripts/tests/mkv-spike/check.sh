#!/usr/bin/env bash
# Task 3.1 entry point: compare the screen, the pasteboard and the saved PNG on the same action, for both fixtures,
# and collect the direct-file evidence and measurements. See harness/README.md.
#
# Usage: check.sh ABSOLUTE_RUN_DIR
# Environment:
#   FIXTURES_RUN   task 1.1 run (default build/mkv-spike/run-1.1-20261206-2313)
#   DEPS_RUN       task 2.3 patched library set (default build/mkv-spike/run-2.3-20261207-0203)
#   VISIBLE_DIR    visible Atlas evidence to judge (default docs/validation/direct-mkv/3.1-2026-12-07/visible)
#   REQUIRE_VISIBLE=0  do not fail when VISIBLE_DIR is absent (development only)
#   SKIP_BUILD=1   reuse RUN/cli and RUN/bundle
# Exit status: 0 only when every judgement and every negative control passed.
set -uo pipefail
[[ $# == 1 && $1 == /* ]] || { echo "usage: check.sh ABSOLUTE_RUN_DIR" >&2; exit 2; }
SPIKE="$(cd "$(dirname "$0")" && pwd)"
H="$SPIKE/harness"
ROOT="$(cd "$SPIKE/../../.." && pwd)"
RUN="$1"
[ -e "$RUN/evidence/summary.txt" ] && { echo "run folder $RUN already holds results; use a fresh one" >&2; exit 2; }
FIX="${FIXTURES_RUN:-$ROOT/build/mkv-spike/run-1.1-20261206-2313}"
export DEPS_RUN="${DEPS_RUN:-$ROOT/build/mkv-spike/run-2.3-20261207-0203}"
VISIBLE_DIR="${VISIBLE_DIR:-$ROOT/docs/validation/direct-mkv/3.1-2026-12-07/visible}"
EV="$RUN/evidence"
mkdir -p "$EV/cases" "$EV/scripts" "$EV/negative"
SUMMARY="$EV/summary.txt"
: > "$SUMMARY"
FAILS=0; OPEN=()
say() { printf '%s\n' "$*" | tee -a "$SUMMARY"; }
pass() { say "PASS  $*"; }
fail() { say "FAIL  $*"; FAILS=$((FAILS + 1)); }
open_gate() { say "OPEN  $*"; OPEN+=("$*"); }
VERIFIER="$FIX/bin/marker-verifier"
MANIFEST="$FIX/manifest.json"
CLIP_A="$FIX/Prüfung clips/Fixture A – VFR hold.mkv"
CLIP_B="$FIX/Prüfung clips/Fixture B – offset tracks.mkv"
NATIVE_A="$FIX/Prüfung clips/Fixture A – VFR hold.mov"
NATIVE_B="$FIX/Prüfung clips/Fixture B – offset tracks.mp4"
RUNTIME_PATH=/usr/bin:/bin:/usr/sbin:/sbin
CLI="$RUN/cli/bin/hx-cli"; PBREAD="$RUN/cli/bin/pbread"; NB="$RUN/cli/bin/native-bench"
APP="$RUN/bundle/MKVSpikeHarness.app"

say "task 3.1 check started $(date '+%Y-%m-%d %H:%M:%S %Z') host=$(uname -m) macOS=$(sw_vers -productVersion)"
say "fixtures: $FIX"; say "libraries: $DEPS_RUN"
for f in "$VERIFIER" "$MANIFEST" "$CLIP_A" "$CLIP_B" "$NATIVE_A" "$NATIVE_B"; do [ -e "$f" ] || { fail "missing input $f"; exit 1; }; done

# ---- runtime path has no media tools -------------------------------------------------------------------
{ for t in ffmpeg ffprobe mpv; do printf '%s runtime-PATH=%s developer-PATH=%s\n' "$t" "$(PATH=$RUNTIME_PATH command -v $t || echo absent)" "$(command -v $t || echo absent)"; done; } > "$EV/media-tools.txt"
if grep -q 'runtime-PATH=/' "$EV/media-tools.txt"; then fail "media tools on the runtime PATH ($RUNTIME_PATH), see evidence/media-tools.txt"
else pass "no ffmpeg/ffprobe/mpv on the runtime PATH $RUNTIME_PATH (cases run with that PATH; developer PATH: $(grep -c 'developer-PATH=/' "$EV/media-tools.txt") of 3 present, not used)"; fi

# ---- build ---------------------------------------------------------------------------------------------
if [ "${SKIP_BUILD:-0}" != 1 ]; then
  if bash "$H/build.sh" "$RUN" > "$EV/build.log" 2>&1; then pass "build and sign (evidence/build.log)"; else fail "build failed (evidence/build.log)"; exit 1; fi
fi

# ---- architecture and signing (1.2 style) -------------------------------------------------------------
ARCH="$EV/architecture.txt"; : > "$ARCH"
arch_ok=0; arch_bad=0
while IFS= read -r -d '' f; do
  file -b "$f" | grep -q 'Mach-O' || continue
  archs=$(lipo -archs "$f" 2>/dev/null)
  minos=$(for a in arm64 x86_64; do vtool -arch $a -show-build "$f" 2>/dev/null | awk '/minos/{print $2; exit}'; done | sort -u | tr '\n' ' ')
  deps=$(otool -L "$f" | grep -v ':$' | awk '{print $1}' | grep -v -E '^(@rpath/|/usr/lib/|/System/Library/)' | tr '\n' ' ')
  printf '%s\tarchs=%s\tminos=%s\tnon-rpath-non-system-deps=%s\n' "${f#$RUN/}" "$archs" "$minos" "${deps:--}" >> "$ARCH"
  if [[ "$archs" == *arm64* && "$archs" == *x86_64* && "$minos" == "15.0 " && -z "$deps" ]]; then arch_ok=$((arch_ok+1)); else arch_bad=$((arch_bad+1)); fi
done < <(find "$APP" "$RUN/cli" -type f -print0)
if [ $arch_bad = 0 ]; then pass "$arch_ok Mach-O files: arm64 + x86_64, minimum macOS 15.0, only @rpath or system load paths (evidence/architecture.txt)"
else fail "$arch_bad Mach-O files fail the architecture checks (evidence/architecture.txt)"; fi
codesign --verify --strict --deep -vv "$APP" > "$EV/codesign-verify.txt" 2>&1 && pass "codesign --verify --strict --deep: $APP" || fail "codesign verify (evidence/codesign-verify.txt)"
codesign -dvv "$APP" > "$EV/codesign-details.txt" 2>&1
codesign -d --entitlements - "$APP" > "$EV/codesign-entitlements.txt" 2>&1
if grep -q 'flags=.*runtime' "$EV/codesign-details.txt" && grep -q 'Authority=Developer ID Application' "$EV/codesign-details.txt" && grep -q 'TeamIdentifier=FDMSRXXN73' "$EV/codesign-details.txt" \
   && ! grep -q 'disable-library-validation' "$EV/codesign-entitlements.txt"; then
  pass "harness app: Developer ID FDMSRXXN73, hardened runtime, no entitlements (library validation on)"
else fail "harness app signature unexpected (evidence/codesign-*.txt)"; fi
for b in hx-cli pbread native-bench; do codesign --verify --strict "$RUN/cli/bin/$b" 2>/dev/null || fail "codesign verify $b"; done
open_gate "x86_64 slices built, signed and inspected statically only: Rosetta is absent on this Mac, runtime load not executed"

# ---- hashes --------------------------------------------------------------------------------------------
{ shasum -a 256 "$CLIP_A" "$CLIP_B" "$NATIVE_A" "$NATIVE_B"; } > "$EV/source-sha256-before.txt"
{ find "$APP" "$RUN/cli" -type f \( -perm -u+x -o -name '*.dylib' \) -print0 | xargs -0 shasum -a 256 | sed "s|$RUN/||"; } > "$EV/binary-sha256.txt"
python3 -I - "$MANIFEST" "$EV/source-sha256-before.txt" <<'PY' && pass "source SHA-256 before the run equals the 1.1 manifest" || fail "source SHA-256 differs from the manifest before the run"
import json, os, sys
m = json.load(open(sys.argv[1])); want = {os.path.basename(c["path"]): c["sha256"] for f in m["fixtures"] for c in f["containers"].values()}
got = {os.path.basename(l.split("  ", 1)[1].strip()): l.split()[0] for l in open(sys.argv[2])}
sys.exit(0 if all(want[k] == v for k, v in got.items()) else 1)
PY

# ---- isolation media: copies of Fixture A with sibling controls ----------------------------------------
MEDIA="$RUN/media"; BASE="Fixture A – VFR hold"
FIFO_DIR="$MEDIA/Prüfung fifo"; REG_DIR="$MEDIA/Prüfung sidecars"
mkdir -p "$FIFO_DIR" "$REG_DIR" "$MEDIA/pc-srt" "$MEDIA/pc-mka"
cp "$CLIP_A" "$FIFO_DIR/"; cp "$CLIP_A" "$REG_DIR/"; cp "$CLIP_A" "$MEDIA/pc-srt/$BASE.mkv"; cp "$CLIP_A" "$MEDIA/pc-mka/$BASE.mkv"
mkfifo "$FIFO_DIR/$BASE.srt" "$FIFO_DIR/$BASE.mka" "$FIFO_DIR/$BASE.m3u" "$MEDIA/pc-srt/$BASE.srt" "$MEDIA/pc-mka/$BASE.mka"
printf '1\n00:00:00,000 --> 00:00:02,000\nsidecar detection control\n' > "$REG_DIR/$BASE.srt"
cp "$CLIP_B" "$REG_DIR/$BASE.mka"
printf '#EXTM3U\n%s.mkv\n%s.mka\n' "$BASE" "$BASE" > "$REG_DIR/$BASE.m3u"
( cd "$MEDIA" && find . -print | sort ) > "$EV/media-layout.txt"
shasum -a 256 "$REG_DIR"/*.srt "$REG_DIR"/*.mka "$REG_DIR"/*.m3u "$REG_DIR"/*.mkv "$FIFO_DIR"/*.mkv > "$EV/sibling-sha256-before.txt"

# ---- headless cases -------------------------------------------------------------------------------------
CASE_DIRS=()
run_case() {   # name script expected-exit [env...]
  local name="$1" script="$2" want_rc="$3"; shift 3
  local d="$EV/cases/$name"; mkdir -p "$d"
  sed -e "s#\$CLIP_A#$CLIP_A#g" -e "s#\$CLIP_B#$CLIP_B#g" -e "s#\$OUT#$d#g" -e "s#\$FIFO_DIR#$FIFO_DIR#g" -e "s#\$REG_DIR#$REG_DIR#g" \
      -e "s#\$BASE#$BASE#g" -e "s#\$FIFOS#${FIFOS:-}#g" "$script" > "$EV/scripts/$name.txt"
  env -i PATH="$RUNTIME_PATH" HOME="$HOME" HX_PBREAD="$PBREAD" HX_PBNAME="com.lucesumbrarum.mkvspike.3-1.$name.$$" "$@" \
    "$CLI" "$d" "$EV/scripts/$name.txt" > "$d/driver.out" 2>&1 &
  local pid=$! n=0
  while kill -0 $pid 2>/dev/null; do
    lsof -nP -a -p $pid -i >> "$d/lsof-inet.txt" 2>/dev/null
    [ $n = 4 ] && lsof -nP -p $pid > "$d/lsof-snapshot.txt" 2>/dev/null
    n=$((n+1)); sleep 0.25
  done
  wait $pid; local rc=$?
  if [ "$rc" = "$want_rc" ]; then pass "$name: driver exit $rc (expected $want_rc)"; else fail "$name: driver exit $rc, expected $want_rc (see $d/driver.out)"; fi
  if [ -s "$d/lsof-inet.txt" ]; then fail "$name: lsof -i saw network sockets (cases/$name/lsof-inet.txt)"; else pass "$name: lsof -i polled every 0.25 s: no network sockets"; fi
  CASE_DIRS+=("$d")
}
say "== headless cases (offscreen surface, private named pasteboard, runtime PATH $RUNTIME_PATH)"
run_case fixture-a "$H/cases/fixture-a.txt" 0 MKV_SPIKE_HWDEC=no
run_case fixture-b "$H/cases/fixture-b.txt" 0 MKV_SPIKE_HWDEC=no
run_case fixture-b-audio "$H/cases/fixture-b-audio.txt" 0 MKV_SPIKE_HWDEC=no MKV_SPIKE_AUDIO=yes
FIFOS="$FIFO_DIR/$BASE.srt|$FIFO_DIR/$BASE.mka|$FIFO_DIR/$BASE.m3u" run_case isolation "$H/cases/isolation.txt" 0 MKV_SPIKE_HWDEC=no
run_case positive-sidecars "$H/cases/positive-regular.txt" 0 MKV_SPIKE_HWDEC=no MKV_SPIKE_SIDECAR_POSITIVE_CONTROL=1
FIFOS="$MEDIA/pc-srt/$BASE.srt" FIFO_DIR="$MEDIA/pc-srt" run_case positive-fifo-srt "$H/cases/positive-fifo.txt" 1 MKV_SPIKE_HWDEC=no MKV_SPIKE_SIDECAR_POSITIVE_CONTROL=1
FIFOS="$MEDIA/pc-mka/$BASE.mka" FIFO_DIR="$MEDIA/pc-mka" run_case positive-fifo-mka "$H/cases/positive-fifo.txt" 1 MKV_SPIKE_HWDEC=no MKV_SPIKE_SIDECAR_POSITIVE_CONTROL=1
run_case measure "$H/cases/measure.txt" 0 MKV_SPIKE_HWDEC=no

# ---- native comparison --------------------------------------------------------------------------------
env -i PATH="$RUNTIME_PATH" HOME="$HOME" "$NB" "$NATIVE_A" 4 400,2400,2900,0,2433,400,2900 > "$EV/native-A.tsv" 2> "$EV/native-A.err" \
  && pass "native AVFoundation timing, Fixture A .mov" || fail "native-bench A failed (evidence/native-A.err)"
env -i PATH="$RUNTIME_PATH" HOME="$HOME" "$NB" "$NATIVE_B" 2 1000,3000,500 > "$EV/native-B.tsv" 2> "$EV/native-B.err" \
  && pass "native AVFoundation timing, Fixture B .mp4" || fail "native-bench B failed (evidence/native-B.err)"

# ---- source hashes after --------------------------------------------------------------------------------
{ shasum -a 256 "$CLIP_A" "$CLIP_B" "$NATIVE_A" "$NATIVE_B"; } > "$EV/source-sha256-after.txt"
shasum -a 256 "$REG_DIR"/*.srt "$REG_DIR"/*.mka "$REG_DIR"/*.m3u "$REG_DIR"/*.mkv "$FIFO_DIR"/*.mkv > "$EV/sibling-sha256-after.txt"
cmp -s "$EV/source-sha256-before.txt" "$EV/source-sha256-after.txt" && pass "source SHA-256 unchanged after the run" || fail "source SHA-256 changed"
cmp -s "$EV/sibling-sha256-before.txt" "$EV/sibling-sha256-after.txt" && pass "clip copies and sibling controls unchanged after the run" || fail "sibling or copy hashes changed"
( cd "$MEDIA" && find . -print | sort ) > "$EV/media-layout-after.txt"
cmp -s "$EV/media-layout.txt" "$EV/media-layout-after.txt" && pass "no file created or removed next to the clips" || fail "clip folders changed (evidence/media-layout*.txt)"

# ---- judge ---------------------------------------------------------------------------------------------
say "== judge (verifier side: marker-verifier + manifest)"
J="python3 -I $H/judge.py"
SPECS=(); for c in fixture-a fixture-b fixture-b-audio isolation positive-sidecars measure; do SPECS+=("headless:$EV/cases/$c"); done
if [ -d "$VISIBLE_DIR" ]; then for v in "$VISIBLE_DIR"/*/; do [ -f "$v/actions.tsv" ] && SPECS+=("visible:${v%/}"); done; say "visible evidence: $VISIBLE_DIR"
elif [ "${REQUIRE_VISIBLE:-1}" = 1 ]; then fail "visible Atlas evidence missing: $VISIBLE_DIR"
else open_gate "visible evidence not judged (REQUIRE_VISIBLE=0)"; fi
$J actions "$MANIFEST" "$VERIFIER" "$EV/action-table.tsv" "${SPECS[@]}" > "$EV/judgement.txt"; jr=$?
$J background "$MANIFEST" "$VERIFIER" "$EV/cases/fixture-a" >> "$EV/judgement.txt"; br=$?
CACHE_DIR="$(cd "$(getconf DARWIN_USER_CACHE_DIR)" && pwd -P)/"
dr=0
for c in fixture-a fixture-b fixture-b-audio isolation measure positive-sidecars; do
  d="$EV/cases/$c"
  { echo "$d/"; echo "$EV/scripts/"; echo "$CLIP_A"; echo "$CLIP_B"; echo "$FIFO_DIR/$BASE.mkv"; echo "$REG_DIR/$BASE.mkv";
    echo "/System/"; echo "/usr/"; echo "/dev/"; echo "/private/var/db/timezone/"; echo "${CACHE_DIR}com.apple.metal/"; } > "$d/allowed-prefixes.txt"
  [ -f "$d/trace.tsv" ] || continue
  if [ $c = positive-sidecars ]; then $J direct "$d" "$d/allowed-prefixes.txt" "must-see:$BASE.mka" >> "$EV/judgement.txt" || dr=1
  else $J direct "$d" "$d/allowed-prefixes.txt" isolated >> "$EV/judgement.txt" || dr=1; fi
done
$J fifo "$EV/cases/isolation/fifo.tsv" 0 >> "$EV/judgement.txt" || dr=1
$J fifo "$EV/cases/positive-fifo-srt/fifo.tsv" 1 >> "$EV/judgement.txt" || dr=1
$J fifo "$EV/cases/positive-fifo-mka/fifo.tsv" 1 >> "$EV/judgement.txt" || dr=1
for c in fixture-a fixture-b isolation; do $J images "$EV/cases/$c/images.txt" "$RUN/cli/" >> "$EV/judgement.txt" || dr=1; done
grep -h 'selftest' "$EV/cases/fixture-a/measurements.tsv" | grep -q PASS && echo "PASS  tie self-test: tied PTS refused as ambiguous, absent PTS refused, unique PTS resolved" >> "$EV/judgement.txt" \
  || { echo "FAIL  tie self-test" >> "$EV/judgement.txt"; dr=1; }
grep -E '^(FAIL|PASS|INFO)' "$EV/judgement.txt" | grep -v '^PASS' | tee -a "$SUMMARY" > /dev/null
JP=$(grep -c '^PASS' "$EV/judgement.txt"); JF=$(grep -c '^FAIL' "$EV/judgement.txt")
if [ $jr = 0 ] && [ $br = 0 ] && [ $dr = 0 ] && [ "$JF" = 0 ]; then pass "judgement: $JP PASS, 0 FAIL (evidence/judgement.txt, evidence/action-table.tsv)"
else fail "judgement: $JP PASS, $JF FAIL (evidence/judgement.txt)"; fi

# ---- negative controls on the judge -------------------------------------------------------------------
say "== negative controls (mutated copies of the evidence must be rejected)"
neg() {   # name expected-message mutate-command...
  local name="$1" msg="$2"; shift 2
  local d="$EV/negative/$name"; rm -rf "$d"; cp -R "$EV/cases/fixture-a" "$d"
  ( cd "$d" && eval "$@" )
  $J actions "$MANIFEST" "$VERIFIER" "$d/table.tsv" "headless:$d" > "$d/judgement.txt"; local r=$?
  if [ $r != 0 ] && grep -q -- "$msg" "$d/judgement.txt"; then pass "negative control $name rejected: $(grep -m1 -- "$msg" "$d/judgement.txt" | cut -c1-150)"
  else fail "negative control $name NOT rejected (exit $r)"; fi
}
neg missing-screenshot "missing screen image" 'rm A06-pair1-held.screen.png'
neg incorrect-marker-disk "disk marker" 'cp A07-pair1-released.png A06-pair1-held.png'
neg incorrect-marker-pasteboard "pasteboard marker" 'cp A16-adjacent-14.pasteboard.png A15-adjacent-13.pasteboard.png'
neg ambiguous-duplicate-rows "ambiguous selection" 'grep "^A06-pair1-held" actions.tsv | perl -pe "s/\t12\t400\t/\t13\t2400\t/" >> actions.tsv'
neg ambiguous-unresolved-ok "ambiguous selection" 'awk -F"\t" -v OFS="\t" "\$1==\"A15-adjacent-13\"{\$10=0} {print}" actions.tsv > t && mv t actions.tsv'
neg refused-but-written "file was written" 'cp A01-first-picture-index-suspended.png A00-no-picture-yet.png'
if [ -d "$VISIBLE_DIR" ]; then
  d="$EV/negative/visible-missing-screenshot"; rm -rf "$d"; cp -R "$VISIBLE_DIR/A" "$d"
  first=$(ls "$d/screens" | grep copy | head -1); rm "$d/screens/$first"
  $J actions "$MANIFEST" "$VERIFIER" "$d/table.tsv" "visible:$d" > "$d/judgement.txt"; r=$?
  if [ $r != 0 ] && grep -q "missing screen image" "$d/judgement.txt"; then pass "negative control visible-missing-screenshot ($first) rejected"
  else fail "negative control visible-missing-screenshot NOT rejected"; fi
fi

# ---- measurements ---------------------------------------------------------------------------------------
say "== measurements (recorded, no thresholds)"
python3 -I "$H/measure_report.py" "$EV" > "$EV/measurements.md" 2>&1 && pass "measurements: evidence/measurements.md" || fail "measurement report failed"
SZ="$EV/size.txt"; TMPZ="$RUN/size-work"; rm -rf "$TMPZ"; mkdir -p "$TMPZ"
ditto -c -k --sequesterRsrc --keepParent "$APP" "$TMPZ/with.zip"
cp -R "$APP" "$TMPZ/no-fw.app"; rm -rf "$TMPZ/no-fw.app/Contents/Frameworks"; ditto -c -k --sequesterRsrc --keepParent "$TMPZ/no-fw.app" "$TMPZ/without.zip"
cp -R "$APP" "$TMPZ/arm64.app"; for f in "$TMPZ/arm64.app/Contents/Frameworks/"*.dylib "$TMPZ/arm64.app/Contents/MacOS/MKVSpikeHarness"; do lipo -thin arm64 "$f" -output "$f.t" && mv "$f.t" "$f"; done
ditto -c -k --sequesterRsrc --keepParent "$TMPZ/arm64.app" "$TMPZ/arm64.zip"
cp -R "$TMPZ/arm64.app" "$TMPZ/arm64-no-fw.app"; rm -rf "$TMPZ/arm64-no-fw.app/Contents/Frameworks"; ditto -c -k --sequesterRsrc --keepParent "$TMPZ/arm64-no-fw.app" "$TMPZ/arm64-without.zip"
{ for z in with without arm64 arm64-without; do printf '%s.zip\t%s bytes\n' $z "$(stat -f %z "$TMPZ/$z.zip")"; done
  printf 'frameworks (universal) compressed increase\t%s bytes\n' $(( $(stat -f %z "$TMPZ/with.zip") - $(stat -f %z "$TMPZ/without.zip") ))
  printf 'frameworks (arm64 thinned, unsigned copy, size only) compressed increase\t%s bytes\n' $(( $(stat -f %z "$TMPZ/arm64.zip") - $(stat -f %z "$TMPZ/arm64-without.zip") ))
  printf 'uncompressed Frameworks folder\t%s\n' "$(du -sk "$APP/Contents/Frameworks" | awk '{print $1" KiB"}')"; } > "$SZ"
pass "compressed size, matched harness build with and without the embedded frameworks: $(sed -n 5p "$SZ" | cut -f2) (evidence/size.txt)"

# ---- verdict --------------------------------------------------------------------------------------------
say "== open gates"; for g in "${OPEN[@]}"; do say "  - $g"; done
say "SUMMARY failing steps=$FAILS; run folder $RUN"
if [ "$FAILS" -ne 0 ]; then say "RESULT FAIL"; exit 1; fi
say "RESULT PASS"
exit 0
