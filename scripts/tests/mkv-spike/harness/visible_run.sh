#!/usr/bin/env bash
# Task 3.1 visible run driver, for the Atlas helper only. Advances the harness app's script with `n`, takes an Atlas
# window screenshot after every action (cropped 1:1 to the picture), reads the helper's GENERAL pasteboard back with
# pbread (a separate process in the helper) after every Copy and refusal, and finally collects the files the app
# saved. Never touches the person's desktop. The app must already be open in the helper (atlas open, see README).
#
# Usage: visible_run.sh A|B OUT_DIR PBREAD_LOCAL
#   OUT_DIR gets raw/ (full window captures), screens/ (crops), pasteboard/, disk/, actions.tsv, pbread.txt, ...
# Requires ATLAS_TASK in the environment.
set -uo pipefail
S="$1"; OUT="$2"; PB="$3"
APPN="MKV Spike Harness"
CROP=(28 60 320 240)   # picture rect in a 1-point-per-pixel window capture (2.4 layout, unchanged)
[ -n "${ATLAS_TASK:-}" ] || { echo "set ATLAS_TASK" >&2; exit 2; }
mkdir -p "$OUT/raw" "$OUT/screens" "$OUT/pasteboard" "$OUT/disk"
LOG="$OUT/driver.log"; : >> "$LOG"
if [ "$S" = A ]; then
  STEPS=(V01-open-index-suspended:-:1000 V02-copy-first-index-suspended:copy:500 V03-play-slow-index-suspended:-:1500
    V04-copy-playing-index-suspended:copy:300 V05-release-pause-build-index:-:800 V06-seek-12:-:1000 V07-copy-12:copy:300
    V08-hold-request-13:-:1000 V09-copy-pair1-held:copy:300 V10-release:-:1000 V11-copy-pair1-released:copy:300
    V12-hold-request-12:-:1000 V13-copy-pair2-reverse-held:copy:300 V14-release:-:1000 V15-copy-pair2-reverse-released:copy:300
    V16-hold-rapid-reversals:-:1000 V17-copy-pair3-reversals-held:copy:300 V18-release:-:1000 V19-copy-pair3-reversals-released:copy:300
    V20-hold-long:-:3000 V21-copy-pair4-long-hold-held:copy:300 V22-release:-:1000 V23-copy-pair4-long-hold-released:copy:300
    V24-step-back:-:1000 V25-copy-adjacent-13:copy:300 V26-seek-28:-:1000 V27-hold-request-final:-:1000
    V28-copy-pair5-final-held:copy:300 V29-release:-:1000 V30-copy-pair5-final-released:copy:300 V31-play-slow:-:1500
    V32-copy-playing-1:copy:300 V33-release-continue:-:1500 V34-copy-playing-2:copy:300 V35-release-pause:-:800 V36-seek-13:-:1000
    V37-background-reads:-:1500 V38-copy-after-background:copy:300 V39-seek-final:-:1000 V40-request-pending:-:500
    V41-replace-with-B:-:1000 V42-request-finish-stale:copy:500 V43-old-key-to-new-reader:-:300 V44-copy-new-clip:copy:300
    Z-finish:-:800)
else
  STEPS=(W01-open-held:-:1000 W02-copy-no-picture:copy:300 W03-release:-:1000 W04-copy-first:copy:300 W05-seek-second:-:1000
    W06-hold-request-final:-:1000 W07-copy-pair-held:copy:300 W08-release:-:1000 W09-copy-pair-released-final:copy:300
    W10-hold-reverse:-:1000 W11-copy-reverse-held:copy:300 W12-release:-:1000 W13-copy-reverse-released:copy:300
    W14-play:-:2000 W15-copy-playing:copy:300 W16-release:-:6000 W17-pause-at-end:-:800 W18-copy-final:copy:300 Z-finish:-:800)
fi
# Advancing: TRIGGER=key sends `n` with atlas key; TRIGGER=file (default) creates the app's trigger file with atlas run
# (no keys or clicks; works while the Mac's screen is locked and Accessibility input to the helper is withheld).
TRIGGER="${TRIGGER:-file}"
STEPNO=0
advance() {   # $1 action id; returns once the app reports that it ran the next action
  STEPNO=$((STEPNO + 1))
  if [ "$TRIGGER" = key ]; then atlas key --app "$APPN" n >> "$LOG" 2>&1 || return 1
  else atlas run -- /bin/sh -c 'touch "$HOME/mkv-spike-3.1/'"$S"'/advance"' >> "$LOG" 2>&1 || return 1; fi
  [ "$1" = Z-finish ] && return 0
  local k
  for k in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do
    local got; got=$(atlas run -- /bin/sh -c 'cat "$HOME/mkv-spike-3.1/'"$S"'/step" 2>/dev/null' 2>&1 | python3 -I -c 'import json,sys; print(json.load(sys.stdin).get("output","").strip())' 2>/dev/null)
    [ "$got" = "$STEPNO" ] && return 0
    sleep 0.1
  done
  echo "app did not report step $STEPNO for $1 (last: $got)" >> "$LOG"; return 1
}
waitms() { sleep "$(printf '%d.%03d' $(($1 / 1000)) $(($1 % 1000)))"; }
pbread_helper() {   # $1 action id
  local r; r=$(atlas run -- /bin/sh -c 'mkdir -p "$HOME/mkv-spike-3.1/pb/'"$S"'" && pbread "$HOME/mkv-spike-3.1/pb/'"$S"'/$1.png"; echo "exit=$?"' sh "$1" 2>&1)
  printf '%s\t%s\n' "$1" "$(printf '%s' "$r" | python3 -I -c 'import json,sys; d=json.load(sys.stdin); print(d.get("output","").replace("\n"," | "))' 2>/dev/null || echo "$r")" >> "$OUT/pbread.txt"
}
shot() {   # $1 action id
  local j p
  j=$(atlas screenshot --app "$APPN" --new-file 2>&1) || { echo "screenshot failed for $1: $j" >> "$LOG"; return 1; }
  p=$(printf '%s' "$j" | python3 -I -c 'import json,sys; print(json.load(sys.stdin)["path"])')
  cp "$p" "$OUT/raw/$1.png"
  printf '%s\t%s\n' "$1" "$j" >> "$OUT/screenshots.jsonl"
  "$PB" --crop "${CROP[@]}" "$OUT/raw/$1.png" "$OUT/screens/$1.png" >> "$LOG" 2>&1
}
pbread_helper _baseline
for st in "${STEPS[@]}"; do
  id="${st%%:*}"; rest="${st#*:}"; kind="${rest%%:*}"; ms="${rest#*:}"
  echo "== $id" >> "$LOG"
  advance "$id" || { echo "advance failed at $id (see $LOG)"; exit 1; }
  waitms "$ms" || { echo "wait failed at $id"; exit 1; }
  shot "$id" || { echo "screenshot failed at $id"; exit 1; }
  [ "$kind" = copy ] && pbread_helper "$id"
  echo "done $id"
done
# Collect what the app saved: zip the folder in the helper, collect it, unpack locally.
atlas run -- /bin/sh -c 'cd "$HOME/mkv-spike-3.1" && rm -f "'"$S"'.zip" && /usr/bin/ditto -c -k --keepParent "'"$S"'" "'"$S"'.zip" && /usr/bin/ditto -c -k --keepParent pb "pb-'"$S"'.zip"' >> "$LOG" 2>&1 || exit 1
sleep 3   # atlas collect copies only files unchanged for 2 s
for z in "$S.zip" "pb-$S.zip"; do
  j=$(atlas collect "mkv-spike-3.1/$z" 2>&1) || { echo "collect failed: $j"; exit 1; }
  p=$(printf '%s' "$j" | python3 -I -c 'import json,sys; d=json.load(sys.stdin); f=d.get("collected") or d.get("files") or [d]; print(f[0]["path"])')
  printf '%s\n' "$j" >> "$OUT/collect.jsonl"
  mkdir -p "$OUT/unpacked"; ditto -x -k "$p" "$OUT/unpacked"
done
cp "$OUT/unpacked/$S/actions.tsv" "$OUT/unpacked/$S/background.tsv" "$OUT/unpacked/$S/harness.log" "$OUT/" 2>/dev/null
cp "$OUT/unpacked/$S/trace.tsv" "$OUT/unpacked/$S/images.txt" "$OUT/" 2>/dev/null
for f in "$OUT/unpacked/$S/"*.png; do b=$(basename "$f"); case "$b" in *-[0-9][0-9][0-9].png) mkdir -p "$OUT/background"; cp "$f" "$OUT/background/";; *) cp "$f" "$OUT/disk/";; esac; done
cp "$OUT/unpacked/pb/$S/"*.png "$OUT/pasteboard/" 2>/dev/null
echo "visible run $S complete: $OUT"
