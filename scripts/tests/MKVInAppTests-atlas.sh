#!/usr/bin/env bash
# Direct-MKV task 3.1: in-app evidence for open, play, browse, Copy and Q on MKV, the transport bar,
# failure messages and MKV/MP4 alternation. For the Atlas helper ONLY: it drives the app with
# `atlas` keys and clicks in the hidden helper login and never touches the person's desktop or
# clipboard (Copy is read from the helper's own pasteboard with `pbsave`).
#
# Setup (see docs/validation/direct-mkv-prod/3.1/README.md for the exact commands used):
#   - fixtures and the pbsave tool copied into the helper with an `atlas environment` plan;
#   - the fresh Debug build opened with `atlas open` and these Debug-only variables:
#       STILLS_TEST_MOVIE=~/sfv-3.1/clips/FixtureA.mkv STILLS_TEST_OUTPUT=~/sfv-3.1/out
#       STILLS_TEST_PRESENTATION_HOLD=1   (H holds the MKV picture so a seek stays pending)
#       STILLS_TEST_OPEN_MOVIE="B.mp4|A.mkv|HEVC.mkv|AudioOnly.mkv|CorruptHeader.mkv|CorruptMid.mkv|A.mkv"
#         (each Command-O opens the next file);
#   - Manual mode selected, zoom at the smallest every-frame level, strip focused by a cell click.
#
# For each step: act, wait for the counter where the step names one, read every static text
# (counter, transport time, captured count, status), take a full-resolution window screenshot,
# crop the player picture and read its marker with the fixture verifier, and judge the strip
# outline against the picture (MKVInAppAtlasJudge). Copy steps dump the helper's pasteboard.
#
# Usage: MKVInAppTests-atlas.sh OUT_DIR WINDOW_NUMBER FIXTURES_RUN JUDGE_BINARY
set -uo pipefail
OUT="$1"; WIN="$2"; FIX="$3"; JUDGE="$4"
APPN="Stills From Video"
HOME_H=/Users/atlas/sfv-3.1
# Player picture and strip rectangles come from accessibility (the "Video" surface and the strip's
# scroll area), converted to pixels of a full-resolution window capture (pointsPerPixel 0.5, which
# starts 8 points left of and above the window).
PLAYER=""; STRIP=""
locate() {
  read -r PLAYER STRIP_RAW <<< "$(atlas elements --app "$APPN" 2>>"$LOG" | python3 -I -c '
import json,sys
d=json.load(sys.stdin)
w=[w for w in d["windows"] if w.get("number")=='"$WIN"'][0]
ox,oy=w["x"]-8,w["y"]-8
def rect(e):
    (cx,cy),(sw,sh)=e["at"],e["size"]
    return "%d,%d,%d,%d"%((cx-sw/2-ox)*2,(cy-sh/2-oy)*2,sw*2,sh*2)
v=[e for e in d["elements"] if e.get("name")=="Video" and e.get("role")=="AXImage"]
a=[e for e in d["elements"] if e.get("role")=="AXScrollArea"]
print(rect(v[0]) if v else "none", rect(a[0]) if a else "none")')"
  PLAYER="${PLAYER//,/ }"; STRIP="${STRIP_RAW//,/ }"
}
RAISE_X=1300; RAISE_Y=259   # a point on this window's title bar that other helper windows did not cover
mkdir -p "$OUT/raw" "$OUT/pictures"
LOG="$OUT/driver.log"; : > "$LOG"
printf 'step\twant\tmarker\toutline\ttexts\n' > "$OUT/steps.tsv"
printf 'step\twant\tclipboard_marker\tpbsave\n' > "$OUT/clipboard.tsv"
failures=0

raise() { atlas click --app "$APPN" --window "$WIN" "$RAISE_X" "$RAISE_Y" >> "$LOG" 2>&1; }
key() { raise && atlas key --app "$APPN" "$@" >> "$LOG" 2>&1 || { echo "key $* failed" | tee -a "$LOG"; failures=$((failures+1)); }; }
press() { raise && atlas click --app "$APPN" --name "$1" >> "$LOG" 2>&1 || { echo "press $1 failed" | tee -a "$LOG"; failures=$((failures+1)); }; }
waitfor() { atlas wait --app "$APPN" --name "$1" --timeout "${2:-5}" >> "$LOG" 2>&1 || { echo "wait for '$1' timed out" | tee -a "$LOG"; failures=$((failures+1)); }; }
texts() {
  atlas elements --app "$APPN" --values 2>>"$LOG" | python3 -I -c '
import json,sys
d=json.load(sys.stdin)
skip={"MODE","MANUAL TIMESTAMPS","OUTPUT FOLDER","FORMAT","OPTIONS","·","RANGE BOUNDARIES","RANGES"}
t=[e.get("name","") for e in d.get("elements",[]) if e.get("role")=="AXStaticText" and e.get("name") and e.get("name") not in skip]
print(" | ".join(t))'
}

# capture ID WANT(ordinal or "-") [outline: yes|no]
capture() {
  local id="$1" want="$2" outline="${3:-yes}"
  raise
  local before; before=$(texts)
  local j; j=$(atlas screenshot --app "$APPN" --window "$WIN" --max-dimension 0 --new-file 2>>"$LOG") \
    || { echo "screenshot failed at $id" | tee -a "$LOG"; failures=$((failures+1)); return; }
  local p; p=$(printf '%s' "$j" | python3 -I -c 'import json,sys; d=json.load(sys.stdin); assert d.get("pointsPerPixel")==0.5 and not d.get("overlapping"), d; print(d["path"])') \
    || { echo "unexpected screenshot at $id: $j" | tee -a "$LOG"; failures=$((failures+1)); return; }
  cp "$p" "$OUT/raw/$id.png"
  local marker="-" judged="-"
  locate
  if [ "$want" != "-" ]; then
    # shellcheck disable=SC2086
    "$JUDGE" crop-picture "$OUT/raw/$id.png" $PLAYER "$OUT/pictures/$id.png" >> "$LOG" 2>&1
    marker=$("$FIX/bin/marker-verifier" read "$OUT/pictures/$id.png" 2>>"$LOG" | awk -F'\t' 'NR==1{print $4" "$5}')
    [ "$marker" = "track=1 ordinal=$want" ] || { echo "FAIL $id: picture reads '$marker', want ordinal=$want" | tee -a "$LOG"; failures=$((failures+1)); }
    case "$before" in *"frame $want |"*|*"frame $want") ;; *) echo "FAIL $id: counter is not 'frame $want'" | tee -a "$LOG"; failures=$((failures+1));; esac
    if [ "$outline" = yes ]; then
      # shellcheck disable=SC2086
      judged=$("$JUDGE" outline "$OUT/raw/$id.png" $STRIP "$OUT/pictures/$id.png" 2>&1) \
        || { echo "FAIL $id: $judged" | tee -a "$LOG"; failures=$((failures+1)); }
    fi
  fi
  printf '%s\t%s\t%s\t%s\t%s\n' "$id" "$want" "$marker" "$judged" "$before" >> "$OUT/steps.tsv"
  echo "$id want=$want marker=[$marker] outline=[${judged##*-> }] texts=[$before]"
}

pb_count() { atlas run -- pbsave "$HOME_H/dumps/probe.tiff" 2>>"$LOG" | python3 -I -c 'import json,sys,re; o=json.load(sys.stdin).get("output",""); m=re.search(r"changeCount=(\d+)",o); print(m.group(1) if m else "-1")'; }

# copy ID WANT: Command-C, wait for the helper's pasteboard to change, dump it, read its marker later.
copy() {
  local id="$1" want="$2"
  local c0; c0=$(pb_count)
  key cmd+c
  local out="" c1="$c0"
  for _ in $(seq 1 40); do
    out=$(atlas run -- pbsave "$HOME_H/dumps/$id.tiff" 2>>"$LOG" | python3 -I -c 'import json,sys; print(json.load(sys.stdin).get("output","").strip())')
    c1=$(printf '%s' "$out" | sed -n 's/.*changeCount=\([0-9]*\).*/\1/p')
    [ -n "$c1" ] && [ "$c1" != "$c0" ] && break
  done
  [ "$c1" != "$c0" ] || { echo "FAIL $id: the pasteboard did not change" | tee -a "$LOG"; failures=$((failures+1)); }
  printf '%s\t%s\tpending-collect\t%s\n' "$id" "$want" "$out" >> "$OUT/clipboard.tsv"
  echo "$id copy: $out"
}

# --- Setup: Manual mode, the strip focused by a click on its first cell, smallest every-frame zoom ---
press "Manual"
locate; read -r sx sy _ _ <<< "$STRIP"
origin=$(atlas windows --app "$APPN" | python3 -I -c 'import json,sys; w=[w for w in json.load(sys.stdin)["windows"] if w["number"]=='"$WIN"'][0]["bounds"]; print(w["x"], w["y"])')
read -r wx wy <<< "$origin"
raise && atlas click --app "$APPN" "$(python3 -c "print(int($wx - 8 + ($sx + 60) / 2))")" "$(python3 -c "print(int($wy - 8 + ($sy + 40) / 2))")" >> "$LOG" 2>&1
raise && atlas element set-value --ref "$(atlas elements --app "$APPN" --role AXSlider | python3 -I -c 'import json,sys; d=json.load(sys.stdin); e=[e for e in d["elements"] if not e.get("name")][0]; print(d["look"]+"."+str(e["index"]))')" --value 5.7 >> "$LOG" 2>&1
waitfor "every frame · 1:1"

# --- Fixture A (MKV): browse, Q, Command-click, Copy, pending seek, transport bar ---
key home;            waitfor "frame 0";  capture S01-home-first-picture 0
for _ in $(seq 1 12); do key right; done
waitfor "frame 12";  capture S02-right-x12-hold-picture 12
copy C02-copy-12 12
key q;               waitfor "1 captured"; capture S03-q-queues-12 12
key h                                        # hold the picture (Debug evidence hook)
key right                                    # seek to #13 requested; #12 stays on screen
sleep 0.7                                    # negative wait: nothing may change while held
capture S04-pending-seek-held 12
copy C04-copy-during-pending-seek 12
key h;               waitfor "frame 13"; capture S05-released-13 13
copy C05-copy-13 13
# Command-click the cell to the right of the outline (the next picture, #14); the playhead stays.
locate
cell=$("$JUDGE" outline "$OUT/raw/S05-released-13.png" $STRIP "$OUT/pictures/S05-released-13.png" | sed -n 's/outline cell \([0-9]*\),\([0-9]*\) \([0-9]*\)x\([0-9]*\).*/\1 \2 \3 \4/p')
read -r cx cy cw ch <<< "$cell"
origin=$(atlas windows --app "$APPN" | python3 -I -c 'import json,sys; w=[w for w in json.load(sys.stdin)["windows"] if w["number"]=='"$WIN"'][0]["bounds"]; print(w["x"], w["y"])')
read -r wx wy <<< "$origin"
# Capture pixels are half points; the capture starts 8 points left/above the window (shadow margin).
clickx=$(python3 -c "print(int($wx - 8 + ($cx + $cw * 1.5 + 4) / 2))"); clicky=$(python3 -c "print(int($wy - 8 + ($cy + $ch / 2) / 2))")
raise && atlas click --app "$APPN" --modifiers cmd "$clickx" "$clicky" >> "$LOG" 2>&1
waitfor "2 captured"; capture S06-command-click-queues-14 13
# Transport bar (U1): step forward, step back, scrub, play to the end.
press "Step forward one frame"; waitfor "frame 14"; capture S07-bar-step-forward 14
press "Step back one frame";    waitfor "frame 13"; capture S08-bar-step-back 13
raise && atlas element set-value --ref "$(atlas elements --app "$APPN" --name "Playback position" | python3 -I -c 'import json,sys; d=json.load(sys.stdin); e=d["elements"][0]; print(d["look"]+"."+str(e["index"]))')" --value 1.5 >> "$LOG" 2>&1
waitfor "frame 12"; capture S09-bar-scrub-to-1.5s-held-12 12
# Two buttons are called Play (this bar's and the strip header's); press the bar's, the first one.
raise && atlas element press --ref "$(atlas elements --app "$APPN" --name "Play" | python3 -I -c 'import json,sys; d=json.load(sys.stdin); e=min(d["elements"], key=lambda e: e["index"]); print(d["look"]+"."+str(e["index"]))')" >> "$LOG" 2>&1
waitfor "frame 29" 8; capture S10-bar-play-to-end 29
copy C10-copy-final-29 29

# --- Alternate MKV -> MP4 with work pending, then back ---
raise && atlas key --app "$APPN" space >> "$LOG" 2>&1      # play MKV again from the end/start
raise && atlas key --app "$APPN" cmd+c >> "$LOG" 2>&1      # a Copy in flight
raise && atlas key --app "$APPN" cmd+o >> "$LOG" 2>&1      # -> FixtureB.mp4 (native)
atlas wait --app "$APPN" --name "0 captured" --timeout 5 >> "$LOG" 2>&1
capture S11-native-mp4-after-switch - no
# Focus the native strip as a user would, clicking its third cell (1.33 s): B's pictures start at
# 0.5 s and AVFoundation shows (and copies) nothing in that leading gap, as in 1.1. Then Copy.
locate; read -r sx sy _ _ <<< "$STRIP"
origin=$(atlas windows --app "$APPN" | python3 -I -c 'import json,sys; w=[w for w in json.load(sys.stdin)["windows"] if w["number"]=='"$WIN"'][0]["bounds"]; print(w["x"], w["y"])')
read -r wx wy <<< "$origin"
raise && atlas click --app "$APPN" "$(python3 -c "print(int($wx - 8 + ($sx + 60 + 240) / 2))")" "$(python3 -c "print(int($wy - 8 + ($sy + 40) / 2))")" >> "$LOG" 2>&1
capture S11b-native-mp4-cell-1.33s - no
copy C11-copy-native-mp4 B
key cmd+o; waitfor "frame 0"; capture S12-back-to-mkv-A 0 no

# --- Failures: each names the file and the reason; the next clip opens ---
key cmd+o; waitfor "Couldn’t open “HEVC.mkv”: Video encoded as hevc isn't supported yet."; capture S13-hevc-refused - no
key cmd+o; waitfor "Couldn’t open “AudioOnly.mkv”: The file contains only audio."; capture S14-audio-only-refused - no
key cmd+o; atlas wait --app "$APPN" --name status-message --timeout 5 >> "$LOG" 2>&1; capture S15-corrupt-header-refused - no
key cmd+o; atlas wait --app "$APPN" --name clip-notice --timeout 8 >> "$LOG" 2>&1; capture S16-cut-short-opens-with-notice - no
key cmd+o; waitfor "frame 0"; capture S17-next-clip-opens-A 0 no

echo "driver failures=$failures" | tee -a "$LOG"
exit $((failures > 0))
