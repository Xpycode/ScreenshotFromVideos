#!/usr/bin/env bash
# Direct-MKV task 2.2: visible evidence of the MKV player surface, for the Atlas helper ONLY.
# The Debug app must already be open in the helper with the surface test mode:
#   atlas open "<dd>/Build/Products/Debug/Stills From Video.app" --env SFV_MKV_SURFACE_TEST=/Users/atlas/sfv-mkv-2.2/clips/FixtureA.mkv \
#     --env SFV_MKV_SURFACE_SCRIPT=A --env SFV_MKV_SURFACE_DIR=/Users/atlas/sfv-mkv-2.2/A
# For every scripted action this driver creates the app's trigger file (atlas run; no keys or clicks),
# waits until the app reports the step, reads the status line (accessibility), takes a window
# screenshot, reads the status line again, crops the picture 1:1 and reads its marker with the
# fixture verifier. The status line and the picture are committed in one Core Animation
# transaction, so when the status before and after the screenshot name the same presentation, the
# screenshot pairs that picture with the key reported for it.
#
# Usage: MKVPlaybackTests-atlas.sh A|B OUT_DIR WINDOW_NUMBER FIXTURES_RUN
# Requires ATLAS_TASK in the environment. Never touches the person's desktop.
set -uo pipefail
S="$1"; OUT="$2"; WIN="$3"; FIX="$4"
APPN="Stills From Video"
CROP_X=28; CROP_Y=60   # picture origin in a pointsPerPixel=1 window capture (geometry line of surface.log, + shadow inset 9, - border 1)
[ -n "${ATLAS_TASK:-}" ] || { echo "set ATLAS_TASK" >&2; exit 2; }
mkdir -p "$OUT/raw" "$OUT/screens"
LOG="$OUT/driver.log"; : > "$LOG"
if [ "$S" = A ]; then
  STEPS=(V01-open:0 V02-index-arrives:1000 V03-seek-12:1000 V04-hold-request-13:1000 V05-release-13:1000
    V06-hold-request-12:1000 V07-release-12:1000 V08-step-forward-13:1000 V09-seek-final-29:1000 V10-hold-request-0:1000
    V11-release-0:1000 V12-play-quarter-speed:700 V13-still-playing:1200 V14-pause:800 V15-play-to-end:2500
    V16-final-picture:500 Z-finish:0)
else
  STEPS=(W01-open:0 W02-index-arrives:1000 W03-seek-2s-held-picture-1:1000 W04-hold-request-2:1000 W05-release-2:1000
    W06-seek-clip-zero-gap:1000 W07-play-to-end:600 W08-final-picture:4000 Z-finish:0)
fi
DIR="/Users/atlas/sfv-mkv-2.2/$S"
status_text() {
  atlas elements --app "$APPN" --window "$WIN" --values 2>>"$LOG" | python3 -I -c '
import json,sys
d=json.load(sys.stdin)
t=[e.get("name","") for e in d.get("elements",[]) if e.get("role")=="AXStaticText" and e.get("name","").startswith("step ")]
print((t[0] if t else "").replace("\n"," | "))'
}
n=0
printf 'id\tstatus_before\tstatus_after\tscreenshot\n' > "$OUT/steps.tsv"
for st in "${STEPS[@]}"; do
  id="${st%%:*}"; wait_ms="${st#*:}"
  if [ "$n" -gt 0 ]; then
    atlas run -- /usr/bin/touch "$DIR/advance" >> "$LOG" 2>&1 || { echo "advance failed at $id"; exit 1; }
    [ "$id" = Z-finish ] && break
    ok=0
    for _ in $(seq 1 40); do
      got=$(atlas run -- /bin/cat "$DIR/step" 2>>"$LOG" | python3 -I -c 'import json,sys; print(json.load(sys.stdin).get("output","").strip())')
      [ "$got" = "$n" ] && { ok=1; break; }
      sleep 0.05
    done
    [ $ok = 1 ] || { echo "app did not report step $n ($id)"; exit 1; }
  fi
  sleep "$(printf '%d.%03d' $((wait_ms / 1000)) $((wait_ms % 1000)))"
  before=$(status_text)
  j=$(atlas screenshot --app "$APPN" --window "$WIN" --new-file 2>>"$LOG") || { echo "screenshot failed at $id"; exit 1; }
  after=$(status_text)
  p=$(printf '%s' "$j" | python3 -I -c 'import json,sys; d=json.load(sys.stdin); assert d.get("pointsPerPixel")==1.0, d; print(d["path"])') \
    || { echo "unexpected screenshot at $id: $j"; exit 1; }
  cp "$p" "$OUT/raw/$id.png"
  sips -c 240 320 --cropOffset "$CROP_Y" "$CROP_X" "$OUT/raw/$id.png" --out "$OUT/screens/$id.png" >> "$LOG" 2>&1
  printf '%s\t%s\t%s\t%s\n' "$id" "$before" "$after" "$j" >> "$OUT/steps.tsv"
  echo "done $id"
  n=$((n + 1))
done
"$FIX/bin/marker-verifier" read "$OUT"/screens/*.png > "$OUT/markers.txt" 2>&1
# Judge: the crop's marker must be the reported key whenever the status names one presentation.
python3 -I - "$OUT" "$FIX/manifest.json" "$S" <<'PY'
import json, re, sys, os
out, manifest, script = sys.argv[1], sys.argv[2], sys.argv[3]
fx = {f["id"]: f for f in json.load(open(manifest))["fixtures"]}["A" if script == "A" else "B"]
track = [t for t in fx["containers"]["mkv"]["video_tracks"] if t["index"] == fx["containers"]["mkv"]["selected_video_index"]][0]
markers = {}
for line in open(os.path.join(out, "markers.txt")):
    f = line.rstrip("\n").split("\t")
    if len(f) >= 5 and f[3].startswith("track="):
        markers[os.path.basename(f[0])[:-4]] = (int(f[3][6:]), int(f[4][8:]))
rows = [l.rstrip("\n").split("\t") for l in open(os.path.join(out, "steps.tsv"))][1:]
fails, lines = 0, []
for sid, before, after, _ in rows:
    key = re.search(r"KEY stream (\d+) #(\w+) pts (\d+)@", before)
    pres = lambda s: (re.search(r"presentation #(\d+)", s) or [None, None])[1]
    same = pres(before) == pres(after) and before.split(" | ")[1:3] == after.split(" | ")[1:3]
    marker = markers.get(sid)
    verdict = "ok"
    if not marker:
        verdict = "FAIL crop unreadable"
    elif marker[0] != track["marker_track"]:
        verdict = "FAIL wrong track on screen"
    elif not key:
        verdict = "FAIL no key in status"
    elif not same:
        verdict = "moving (status changed during the capture; judged by eye)"
    else:
        stream, ordinal, pts = int(key[1]), key[2], int(key[3])
        if stream != track["index"] or pts != track["pts"][marker[1]] or (ordinal != "pending" and int(ordinal) != marker[1]):
            verdict = "FAIL WRONG KEY"
    if verdict.startswith("FAIL"):
        fails += 1
    lines.append(f"{sid}\tscreen #{marker[1] if marker else '?'}\tstatus: {before.split(' | ')[1] if ' | ' in before else before}\t{verdict}")
open(os.path.join(out, "judgement.txt"), "w").write("\n".join(lines) + f"\nfailures={fails}\n")
print("\n".join(lines)); print(f"failures={fails}")
sys.exit(1 if fails else 0)
PY
