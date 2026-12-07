#!/usr/bin/env bash
# Task 2.1/2.4 headless adapter checks. Builds the signed adapter checker and the visible test app, then runs
# scripted actions against Fixture A and Fixture B with an offscreen libmpv render (no window), and judges
# every reported key against the independent marker verifier and the 1.1 manifest.
#
# Usage: check.sh RUN_DIR            (absolute path; created if missing)
# Environment:
#   FIXTURES_RUN  task 1.1 run folder (manifest.json, "Prüfung clips", bin/marker-verifier)
#                 default: build/mkv-spike/run-1.1-20261206-2313
#   DEPS_RUN      dependency run folder (default task 2.3's patched run-2.3-20261207-0203), passed on to build.sh
#   UNPATCHED_RUN task 1.2's unpatched set (default run-1.2-20261206-2322), for the two negative controls
#   SKIP_BUILD=1  reuse RUN_DIR/cli and RUN_DIR/bundle
#   STRESS_RUNS   random overlap scripts per fixture and mode (default 4)
# Exit status: 0 only when every key judgement passed; the first failing step's status is not masked.
set -uo pipefail
[[ $# == 1 && $1 == /* ]] || { echo "usage: check.sh ABSOLUTE_RUN_DIR" >&2; exit 2; }
HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/../../../.." && pwd)"
RUN="$1"
mkdir -p "$RUN/evidence"
FIX="${FIXTURES_RUN:-$ROOT/build/mkv-spike/run-1.1-20261206-2313}"
export DEPS_RUN="${DEPS_RUN:-$ROOT/build/mkv-spike/run-2.3-20261207-0203}"
UNPATCHED_RUN="${UNPATCHED_RUN:-$ROOT/build/mkv-spike/run-1.2-20261206-2322}"
VERIFIER="$FIX/bin/marker-verifier"
MANIFEST="$FIX/manifest.json"
CLIP_A="$FIX/Prüfung clips/Fixture A – VFR hold.mkv"
CLIP_B="$FIX/Prüfung clips/Fixture B – offset tracks.mkv"
EV="$RUN/evidence"
SUMMARY="$EV/check-summary.txt"
: > "$SUMMARY"
FAILS=0
say() { printf '%s\n' "$*" | tee -a "$SUMMARY"; }
fail() { say "FAIL  $*"; FAILS=$((FAILS + 1)); }
pass() { say "PASS  $*"; }

say "player check started $(date '+%Y-%m-%d %H:%M:%S %Z') host=$(uname -m) macOS=$(sw_vers -productVersion)"
say "dependencies (patched libmpv): $DEPS_RUN"
for f in "$VERIFIER" "$MANIFEST" "$CLIP_A" "$CLIP_B"; do
  [ -e "$f" ] || { say "FAIL  missing input: $f"; exit 1; }
done

if [ "${SKIP_BUILD:-0}" != 1 ]; then
  bash "$HERE/build.sh" "$RUN" > "$EV/build.log" 2>&1 && pass "build and sign (log: evidence/build.log)" || { fail "build failed, see $EV/build.log"; exit 1; }
fi
CHECKER="$RUN/cli/bin/player-check"
APP="$RUN/bundle/MKVSpikePlayer.app"

# ---- signature of the visible app --------------------------------------------------------------------
if codesign --verify --strict --deep -vv "$APP" > "$EV/codesign-verify.txt" 2>&1; then pass "codesign --verify --strict --deep -vv $APP"; else fail "codesign verify (see evidence/codesign-verify.txt)"; fi
codesign -dvv "$APP" > "$EV/codesign-details.txt" 2>&1
codesign -d --entitlements - "$APP" > "$EV/codesign-entitlements.txt" 2>&1
if grep -q 'flags=.*runtime' "$EV/codesign-details.txt" && grep -q 'TeamIdentifier=FDMSRXXN73' "$EV/codesign-details.txt" \
   && grep -q 'Authority=Developer ID Application' "$EV/codesign-details.txt"; then
  pass "app is Developer ID (FDMSRXXN73) with hardened runtime"
else fail "app signature details unexpected (see evidence/codesign-details.txt)"; fi
if grep -q 'com.apple.security.cs.disable-library-validation' "$EV/codesign-entitlements.txt"; then fail "library validation is disabled"; else pass "no entitlements: library validation stays ON"; fi

# ---- negative controls: an unpatched libmpv must be refused, at compile time and at run time ----------
if [ -d "$UNPATCHED_RUN/universal/include" ]; then
  if clang -fsyntax-only -I"$UNPATCHED_RUN/universal/include" "$HERE/mkv_player.c" > "$EV/negative-compile.txt" 2>&1; then
    fail "adapter compiled against the unpatched header (see evidence/negative-compile.txt)"
  elif grep -q 'lacks MPV_RENDER_PARAM_DRAWN_FRAME_INFO' "$EV/negative-compile.txt"; then
    pass "compile against the unpatched 1.2 header stops at the drawn-frame #error"
  else fail "unpatched compile failed for another reason (see evidence/negative-compile.txt)"; fi
  NEG="$RUN/negative-unpatched-lib"
  rm -rf "$NEG"; mkdir -p "$NEG/bin" "$NEG/out"
  cp "$CHECKER" "$NEG/bin/"; cp -R "$UNPATCHED_RUN/bundle/MKVSpikeProbe.app/Contents/Frameworks" "$NEG/Frameworks"
  printf 'open %s\nsettle\nshot N01 expect=key\nclose\n' "$CLIP_A" > "$NEG/script.txt"
  "$NEG/bin/player-check" "$NEG/out" "$NEG/script.txt" > "$EV/negative-runtime.txt" 2>&1
  NEGRC=$?
  if [ "$NEGRC" != 0 ] && grep -q 'did not fill MPV_RENDER_PARAM_DRAWN_FRAME_INFO' "$EV/negative-runtime.txt"; then
    pass "same signed checker with the unpatched 1.2 libmpv refuses to open (exit $NEGRC: FILLED unset)"
  else fail "unpatched runtime control: exit $NEGRC (see evidence/negative-runtime.txt)"; fi
else say "SKIP  negative controls: $UNPATCHED_RUN not present"; fi

# ---- run scripted cases -----------------------------------------------------------------------------
CASES=()
run_case() {  # name script-file [env assignments...]
  local name="$1" script="$2"; shift 2
  local dir="$EV/cases/$name"
  rm -rf "$dir"; mkdir -p "$dir"
  if env "$@" "$CHECKER" "$dir" "$script" > "$dir/driver.out" 2>&1; then :; else
    fail "$name: driver exited $? (see $dir/driver.out)"
  fi
  CASES+=("$dir")
}
subst() { sed -e "s|\$CLIP|$2|" -e "s|\$MODE|${4:-update}|" "$1" > "$3"; }

mkdir -p "$EV/scripts"
subst "$HERE/cases/fixture-a.txt" "$CLIP_A" "$EV/scripts/fixture-a.txt"
subst "$HERE/cases/fixture-b.txt" "$CLIP_B" "$EV/scripts/fixture-b.txt"
subst "$HERE/cases/fixture-b-audio.txt" "$CLIP_B" "$EV/scripts/fixture-b-audio.txt"
subst "$HERE/cases/app-script-a.txt" "$CLIP_A" "$EV/scripts/app-script-a.txt"
subst "$HERE/cases/app-script-b.txt" "$CLIP_B" "$EV/scripts/app-script-b.txt"
subst "$HERE/cases/playback.txt" "$CLIP_A" "$EV/scripts/playback-update.txt" update
subst "$HERE/cases/playback.txt" "$CLIP_A" "$EV/scripts/playback-always.txt" always
say "== scripted cases (software decode, update-driven render loop)"
run_case fixture-a "$EV/scripts/fixture-a.txt" MKV_SPIKE_HWDEC=no
run_case fixture-b "$EV/scripts/fixture-b.txt" MKV_SPIKE_HWDEC=no
say "== headless replay of the visible app's n-key scripts (the README's expected ordinals are checked here)"
run_case app-script-a "$EV/scripts/app-script-a.txt" MKV_SPIKE_HWDEC=no
run_case app-script-b "$EV/scripts/app-script-b.txt" MKV_SPIKE_HWDEC=no
say "== Fixture B with its audio track enabled: the last picture is keyed from the tag (2.1 had to refuse it)"
run_case fixture-b-audio "$EV/scripts/fixture-b-audio.txt" MKV_SPIKE_HWDEC=no MKV_SPIKE_AUDIO=yes
say "== same scripts with VideoToolbox copy-back decode and mpv's default rebase-start-time"
run_case fixture-a-videotoolbox "$EV/scripts/fixture-a.txt" MKV_SPIKE_HWDEC=videotoolbox-copy
run_case fixture-b-rebase-yes "$EV/scripts/fixture-b.txt" MKV_SPIKE_HWDEC=no MKV_SPIKE_REBASE=yes

say "== headless playback, every presentation audited (update-driven and render-every-pump hosts)"
run_case playback-update "$EV/scripts/playback-update.txt" MKV_SPIKE_HWDEC=no
run_case playback-always "$EV/scripts/playback-always.txt" MKV_SPIKE_HWDEC=no
run_case playback-videotoolbox "$EV/scripts/playback-update.txt" MKV_SPIKE_HWDEC=videotoolbox-copy

say "== seeded random overlapping seeks (audit of every presentation)"
N="${STRESS_RUNS:-4}"
for mode in hold always; do
  for i in $(seq 1 "$N"); do
    python3 -I "$HERE/check_tools.py" stress "$EV/scripts/stress-a-$mode-$i.txt" "$CLIP_A" "$((100 + i))" "$mode"
    run_case "stress-a-$mode-$i" "$EV/scripts/stress-a-$mode-$i.txt" MKV_SPIKE_HWDEC=no
    python3 -I "$HERE/check_tools.py" stress "$EV/scripts/stress-b-$mode-$i.txt" "$CLIP_B" "$((200 + i))" "$mode"
    run_case "stress-b-$mode-$i" "$EV/scripts/stress-b-$mode-$i.txt" MKV_SPIKE_HWDEC=no
  done
done

say "== judge against the independent marker verifier and the manifest"
python3 -I "$HERE/check_tools.py" compare "$MANIFEST" "$VERIFIER" "$EV/action-table.tsv" "${CASES[@]}" | tee "$EV/judgement.txt" | tee -a "$SUMMARY" | grep -v '^PASS' | grep -v '^CONTROL ' 
JUDGE=${PIPESTATUS[0]}
if [ "$JUDGE" != 0 ]; then FAILS=$((FAILS + 1)); fi
PASSN=$(grep -c '^PASS' "$EV/judgement.txt" || true)
FAILN=$(grep -c '^FAIL' "$EV/judgement.txt" || true)
say "== action table: $EV/action-table.tsv"
say "SUMMARY key judgements: PASS=$PASSN FAIL=$FAILN; other failing steps=$FAILS; run folder $RUN"
if [ "$FAILS" -ne 0 ]; then say "RESULT FAIL"; exit 1; fi
say "RESULT PASS"
exit 0
