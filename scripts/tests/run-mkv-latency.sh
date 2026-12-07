#!/bin/bash
# Task 3.2 (direct-MKV plan): where the MKV first-picture, seek and playback-pacing time goes, and what
# candidate fixes change. Investigation only: no app source is edited.
#
# 1. Probe (scripts/tests/mkv-latency/MKVLatencyProbe.swift): the app's MKV player, reader and backend
#    sources compiled UNCHANGED, except a build-time copy of MKVPlaybackOptions.swift with one added line
#    that appends a variant's extra libmpv options (none for "baseline"; see build/options.diff). Headless:
#    offscreen OpenGL into IOSurfaces, no window, ao=null (never Core Audio).
# 2. Experiment reproduction (scripts/tests/mkv-latency/spike_repro.c): the experiment's adapter
#    scripts/tests/mkv-spike/player/mkv_player.c compiled unchanged, with timing wrappers, driven by the
#    experiment's measure-open / measure-seek loops.
# 3. Analysis (scripts/tests/mkv-latency/analyse.py) -> OUT_DIR/analysis.txt.
#
# Usage: bash scripts/tests/run-mkv-latency.sh FIXTURES_RUN OUT_DIR [RUNS] [VARIANT ...]
#   FIXTURES_RUN  a task 1.3 fixture run (manifest.json + "Prüfung clips/")
#   OUT_DIR       evidence folder (created)
#   RUNS          fresh processes per variant and mode (default 5; trace variants run once)
#   VARIANT       names from the table below, or "spike" (default: all)
# Env: MEDIASTACK_DIR (default build/mediastack-current). The 1080p clips need ffmpeg on PATH (else skipped).
# Exit status: the first non-zero step (probe run, spike run, analysis), otherwise 0.
set -euo pipefail
repo_root="$(cd "$(dirname "$0")/../.." && pwd)"
fixtures="$(cd "${1:?usage: run-mkv-latency.sh FIXTURES_RUN OUT_DIR [RUNS] [VARIANT ...]}" && pwd)"
mkdir -p "${2:?OUT_DIR}"; out="$(cd "$2" && pwd)"
runs="${3:-5}"
if [ $# -ge 3 ]; then shift 3; else shift $#; fi
selected=("$@")
stack="${MEDIASTACK_DIR:-$repo_root/build/mediastack-current}"
[ -f "$stack/include/mpv/render.h" ] || { echo "FAIL: no media stack at $stack"; exit 2; }
wanted() { [ ${#selected[@]} -eq 0 ] || [[ " ${selected[*]} " == *" $1 "* ]]; }

# name | modes | extra libmpv options (name=value;...) | extra env | trace (1: libmpv debug log + polling, 1 run)
variants_table='
baseline|latency,clips,pacing|||0
hwdec-no|latency,clips|hwdec=no||0
dither-off|latency|dither-depth=no||0
hwdec-no+dither-off|latency|hwdec=no;dither-depth=no||0
initial-audio-sync-no|pacing|initial-audio-sync=no||0
reseek-after-rate|pacing||SFV_LAT_RESEEK_ON_RATE=1|0
initial-audio-sync-no+reseek|pacing|initial-audio-sync=no|SFV_LAT_RESEEK_ON_RATE=1|0
video-sync-desync|pacing|video-sync=desync||0
trace|latency,clips,pacing||SFV_LAT_POLL=1|1
trace-hwdec-no|latency,clips|hwdec=no||1
trace-initial-audio-sync-no|pacing|initial-audio-sync=no|SFV_LAT_POLL=1|1
'

app="$repo_root/01_Project/ScreenshotFromVideos"
build="$out/build"; mkdir -p "$build" "$out/raw"
{ date -u; printf 'cwd=%s\ncommand=bash scripts/tests/run-mkv-latency.sh %s %s %s %s\nstack=%s\nhead=%s\nruns=%s\n' "$PWD" \
  "$fixtures" "$out" "$runs" "${selected[*]:-}" "$(cd "$stack" && pwd -P)" "$(git -C "$repo_root" rev-parse HEAD)" "$runs"
  swiftc --version 2>&1; sysctl -n machdep.cpu.brand_string hw.memsize; sw_vers; } > "$out/manifest.log" 2>&1

# ---- probe build: the app's sources + an options copy with one added line before `return list`
opts_src="$app/Core/MKV/MKVPlaybackOptions.swift"
[ "$(grep -c '^        return list$' "$opts_src")" = 1 ] || { echo "FAIL: MKVPlaybackOptions.swift changed shape"; exit 2; }
sed 's/^        return list$/        list.append(contentsOf: MKVLatencyHook.extraOptions())  \/\/ task 3.2 probe only\
        return list/' "$opts_src" > "$build/MKVPlaybackOptions+probe.swift"
diff "$opts_src" "$build/MKVPlaybackOptions+probe.swift" > "$build/options.diff" || true
shasum -a 256 "$app/Core/MKV/"*.swift "$app/Core/MKV/PlayerShim/MKVPlayerShim.c" "$stack/lib/libmpv.2.dylib" >> "$out/manifest.log"
mkv_sources=()
for f in "$app/Core/MKV/"*.swift; do [ "$(basename "$f")" = MKVPlaybackOptions.swift ] || mkv_sources+=("$f"); done
sources=("$app/Core/Media/"{MediaFrame,MediaBackend,PlaybackController,FrameSource,OrdinalSelection}.swift
         "$app/Core/SourceFrameIndex.swift" "${mkv_sources[@]}" "$build/MKVPlaybackOptions+probe.swift"
         "$repo_root/scripts/tests/mkv-latency/MKVLatencyProbe.swift")
target=arm64-apple-macos15.0
clang -c -std=c11 -O2 -target "$target" -isystem "$stack/include" "$app/Core/MKV/ReaderShim/MKVReaderShim.c" \
  -o "$build/MKVReaderShim.o" > "$build/clang.log" 2>&1 || { cat "$build/clang.log"; echo "FAIL: reader shim"; exit 1; }
clang -c -O2 -target "$target" -isystem "$stack/include" "$app/Core/MKV/PlayerShim/MKVPlayerShim.c" \
  -o "$build/MKVPlayerShim.o" >> "$build/clang.log" 2>&1 || { cat "$build/clang.log"; echo "FAIL: player shim"; exit 1; }
exe="$build/MKVLatencyProbe"
swiftc -target "$target" -swift-version 6 -O -module-cache-path "$build/module-cache" \
  -I "$app/Core/MKV/ReaderShim" -I "$repo_root/01_Project/MediaStack/module" -Xcc -isystem -Xcc "$stack/include" \
  "${sources[@]}" "$build/MKVReaderShim.o" "$build/MKVPlayerShim.o" \
  "$stack/lib/"{libmpv.2,libavformat.63,libavcodec.63,libavutil.61,libswscale.10}.dylib -framework OpenGL -framework IOSurface \
  -Xlinker -rpath -Xlinker "$stack/lib" -o "$exe" > "$build/compile.log" 2>&1 \
  || { cat "$build/compile.log"; echo "FAIL: probe compile"; exit 1; }
shasum -a 256 "$exe" >> "$out/manifest.log"

# ---- 1080p clips (synthetic; regenerated, so their hashes are recorded)
clips=""
if command -v ffmpeg > /dev/null; then
  mkdir -p "$out/clips"
  for gop in 2 20; do
    f="$out/clips/gop${gop}s-1080p30.mkv"
    [ -f "$f" ] || ffmpeg -hide_banner -loglevel error -y -f lavfi -i testsrc2=size=1920x1080:rate=30 -t 20 -c:v libx264 \
      -preset veryfast -profile:v high -pix_fmt yuv420p -g $((gop * 30)) -keyint_min $((gop * 30)) -sc_threshold 0 -bf 2 "$f"
    clips="${clips:+$clips:}$f"
  done
  { ffmpeg -version | head -1; shasum -a 256 "$out/clips/"*.mkv; } >> "$out/manifest.log"
else
  echo "NOTE: ffmpeg not found; clips mode skipped" | tee -a "$out/manifest.log"
fi

status=0
record() { printf '%s exit=%s\n' "$1" "$2" | tee -a "$out/manifest.log"; if [ "$2" -ne 0 ] && [ "$status" -eq 0 ]; then status=$2; fi; }

while IFS='|' read -r name modes opts envs trace; do
  [ -n "$name" ] || continue
  wanted "$name" || continue
  for mode in ${modes//,/ }; do
    if [ "$mode" = clips ] && [ -z "$clips" ]; then continue; fi
    n="$runs"; [ "$trace" = 1 ] && n=1
    for i in $(seq 1 "$n"); do
      label="$name-$mode-$i"
      set +e
      env SFV_LAT_VARIANT="$name" SFV_LAT_OPTS="$opts" SFV_LAT_MPVLOG="$trace" SFV_LAT_CLIPS="$clips" $envs \
        "$exe" "$fixtures" "$out/raw" "$mode" "$label" > "$out/raw/$label.out" 2>&1
      rc=$?
      set -e
      record "$label" "$rc"
      [ "$rc" -eq 0 ] || tail -5 "$out/raw/$label.out"
    done
  done
done <<< "$variants_table"

# ---- the experiment's adapter, unchanged, with timing wrappers
if wanted spike; then
  spike_dir="$out/spike"; mkdir -p "$spike_dir"
  spike_src="$repo_root/scripts/tests/mkv-spike/player"
  clang -O1 -arch arm64 -mmacosx-version-min=15.0 -DGL_SILENCE_DEPRECATION -Wno-deprecated-declarations \
    -isystem "$stack/include" -I "$spike_src" -Dmpv_initialize=probe_mpv_initialize -Dmpv_get_property=probe_mpv_get_property \
    -Dmpv_render_context_render=probe_mpv_render_context_render -c "$spike_src/mkv_player.c" -o "$build/mkv_player.o" \
    > "$build/spike-compile.log" 2>&1 \
  && clang -O1 -arch arm64 -mmacosx-version-min=15.0 -isystem "$stack/include" -I "$spike_src" \
    "$repo_root/scripts/tests/mkv-latency/spike_repro.c" "$build/mkv_player.o" \
    "$stack/lib/"{libmpv.2,libavformat.63,libavcodec.63,libavutil.61}.dylib -framework OpenGL -framework CoreFoundation \
    -Wl,-rpath,"$stack/lib" -o "$build/spike_repro" >> "$build/spike-compile.log" 2>&1 \
  || { cat "$build/spike-compile.log"; echo "FAIL: spike reproduction compile"; exit 1; }
  clip_a="$(python3 -I -c 'import json,sys; m=json.load(open(sys.argv[1])); print(next(f["containers"]["mkv"]["absolute_path"] for f in m["fixtures"] if f["id"]=="A"))' "$fixtures/manifest.json")"
  clip_b="$(python3 -I -c 'import json,sys; m=json.load(open(sys.argv[1])); print(next(f["containers"]["mkv"]["absolute_path"] for f in m["fixtures"] if f["id"]=="B"))' "$fixtures/manifest.json")"
  for v in "as-recorded|" "video-latency-hacks|video-latency-hacks=yes"; do
    IFS='|' read -r vname vopts <<< "$v"
    for i in $(seq 1 "$runs"); do
      log=-; [ "$i" = 1 ] && log="$spike_dir/$vname-$i.mpv.log"
      set +e
      SPIKE_REPRO_OPTS="$vopts" "$build/spike_repro" "$spike_dir/$vname-$i.trace.tsv" "$log" "$clip_a" "$clip_b" \
        > "$spike_dir/$vname-$i.out" 2>&1
      rc=$?
      set -e
      record "spike-$vname-$i" "$rc"
    done
  done
fi

set +e
python3 -I "$repo_root/scripts/tests/mkv-latency/analyse.py" "$out" > "$out/analysis.txt" 2> "$out/analysis.err"
rc=$?
set -e
record analysis "$rc"
[ "$rc" -eq 0 ] || cat "$out/analysis.err"
printf 'final_exit=%s\n' "$status" >> "$out/manifest.log"
exit "$status"
