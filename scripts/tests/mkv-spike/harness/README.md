# Task 3.1: screen, pasteboard and saved PNG on the same action

Experiment-only harness that wires the task 2.4 player adapter (which source picture is on the surface, from libmpv's
drawn-frame tag) to the task 2.2 FFmpeg reader (one exact full-resolution picture) for Copy and Save. Both are compiled
into one process against task 2.3's patched library set, so both resolve the same bundled libavformat. Nothing here
touches `01_Project/`. Entry point: `scripts/tests/mkv-spike/check.sh` (one level up).

## How Copy/Save works (`hx_core.m`)

1. **Hold.** The presentation barrier is set (unless it is already held), so no render call can change the surface during
   the action.
2. **Latch.** `mkvp_identify()` gives the key of the presentation on the surface: generation, verified stream, ordinal,
   integer PTS and time base, all from the drawn-frame tag of the render call that produced those pixels. The seek
   request, a pending target, the clock and the screen pixels are never used.
3. **Refuse early.** No key (for example "no picture" before the first frame), a key from another generation, a stream
   that is not the reader's verified track, a PTS that is not a packet of the stream, or a PTS shared by several pictures
   ends the action with a specific status (`ERR_UNRESOLVED_IDENTITY`, `ERR_STALE_GENERATION`, `ERR_TRACK_MISMATCH`,
   `ERR_PTS_NOT_IN_STREAM`, `ERR_AMBIGUOUS_TIE`). This happens **before** any file is written or the pasteboard is touched.
4. **Read.** The Copy reader (`rd_read_picture`) decodes exactly that key from the file on its own handle. It also checks
   that the ordinal and the PTS name the same picture.
5. **Check the surface did not move** (presentation number unchanged). The barrier guarantees this.
6. **Publish only for the current generation.** The reader's RGBA is PNG-encoded once. It is written to `<action>.png`
   (temporary name in the same folder, `fsync`, `rename`) and put on the pasteboard (`public.png`).
7. **Release** the barrier unless it was already held or the caller asked to keep it (`keep-held`, so a visible host can
   screenshot the latched surface during playback).

A second reader per session serves background reads. Asynchronous requests (`hx_request_begin/finish`) latch the same
way, read on a worker thread behind a test gate, and are published against the session **now on screen**. A request
from a replaced clip therefore ends `ERR_STALE_GENERATION` even if its read succeeded. The new reader also refuses
the old key (`ERR_STALE_GENERATION` from `rd_read_picture`).

## Index held back: design choice

`mkvp_open_ex(..., MKVP_OPEN_DEFER_INDEX)` reads only the stream headers (`avformat_find_stream_info`) to select and verify
the track. It shows and plays the first picture without the full packet index.

- **Key while the index is suspended:** generation + stream + integer PTS + time base, with `ordinal = MKVP_ORDINAL_PENDING`
  (-1). The integer PTS is the tag pts on the stream's tick grid. It must lie within a quarter tick, else the key is
  unresolved.
- **Copy while the index is suspended:** the Copy reader builds its own index on demand and resolves the ordinal by exact
  integer PTS. Absent gives `ERR_PTS_NOT_IN_STREAM`. Tied gives `ERR_AMBIGUOUS_TIE`, refused before writing because
  equal-PTS pictures cannot be told apart without the player's ordinal. The result records
  `ordinal_source = reader-index (player ordinal pending)`. The judge requires that ordinal to equal the marker.
- **After `mkvp_build_index()`:** keys carry the player's own ordinal again. A presentation drawn before the index existed
  resolves its ordinal at identify time by exact PTS.
- **Not done in this spike:** a product would build the index on a background thread and publish it atomically. Here
  it is built on the pump thread when the script says `index`, which is enough to show the first picture and playback
  before it exists.

## Files

| File | Purpose |
|---|---|
| `hx_core.h/.m` | Copy/Save engine, async request, background reads, fd sampler, FIFO detector, loaded-image dump |
| `hx_cli.m` | headless driver (offscreen surface, **private named pasteboard**, scripts in `cases/`) |
| `pbread.m` | separate-process readback: pasteboard image (`--name` or general), `--file` reopen, `--crop` |
| `native_bench.m` | AVFoundation timing for the equivalent native movies |
| `MKVSpikeHarness.m`, `Info.plist` | visible app for the Atlas helper (general pasteboard of the helper login) |
| `judge.py` | verifier side: marker-verifier + manifest; actions, background reads, trace, FIFO, images |
| `measure_report.py` | measurement table (no thresholds) |
| `visible_run.sh` | drives the visible run through Atlas, collects screenshots, pasteboard readbacks and saved files |
| `build.sh` | builds and signs everything (Developer ID, hardened runtime, no entitlements) |

Changes to `player/` for 3.1: `mkvp_open_ex` with `MKVP_OPEN_DEFER_INDEX`, `mkvp_build_index`, `mkvp_index_ready`;
libavformat opens restricted to `protocol_whitelist=file`; `autocreate-playlist=no` added to the isolation options. A
test-only `MKV_SPIKE_SIDECAR_POSITIVE_CONTROL=1` turns sidecar loading (`sub-auto`, `audio-file-auto`,
`autoload-files`) on for the detector's positive control. Default behaviour is unchanged, and `player/check.sh` still
passes. `reader/` is linked unchanged.

## Pasteboards

- Headless: `NSPasteboard pasteboardWithName:` with a per-case private name, released at exit. The general clipboard of
  the person's login is never touched. `pbread --name` reads it back from a separate process after every action.
- Visible: the app runs only in the Atlas helper and writes the helper login's **general** pasteboard. `pbread` (copied
  into the helper's `.local/bin` by an Atlas environment plan) reads it back with `atlas run` after every Copy and
  refusal, and once before the first action (`_baseline`).

## Direct-file evidence: methods and blind spots

- **fd sampler** (`hx_trace_*`): `proc_pidinfo(PROC_PIDLISTFDS)` + `PROC_PIDFDVNODEPATHINFO` / `PROC_PIDFDSOCKETINFO` of
  the process itself, every 0.5–1 ms. It records path, read/write mode and first/last time.
  - Blind spots: an open-read-close shorter than the period, `stat`/`access`/directory listing (no fd), and memory-mapped
    files after their fd is closed.
  - The positive control shows the blind spot is real: a sidecar `.srt` that mpv loads with discovery on is never seen.
    The long-lived `.mka` is.
  - `fs_usage`, `dtrace` and `eslogger` need root and were not used.
- **FIFO detector** (`hx_fifo_watch_*`): sidecars placed as named pipes. Any open-for-read blocks until the watcher
  opens the write end (non-blocking poll every 0.2 ms), so an open cannot slip between samples.
  - Blind spots: `stat`/`readdir` without an open; one hit per FIFO.
  - Positive controls: with discovery on, mpv opens the `.srt` and `.mka` FIFOs. It then waits on the empty pipe, so those
    two controls are expected to fail to load (exit 1).
- **Network:** `lsof -nP -a -p PID -i` every 0.25 s during each headless case, and socket families in the fd sampler.
  Only `AF_UNIX` sockets appear. The network was not switched off, because that would change system settings.
- **Hashes:** SHA-256 of the sources, the clip copies and the sibling files before and after. The folder listing next to
  the clips is compared before and after.
- **Loaded images:** `_dyld_image_count/_dyld_get_image_name` at the end of the run. Everything that is not system comes
  from the bundle.
- **Runtime PATH:** cases run with `env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin`, which has no ffmpeg, ffprobe or mpv. Nothing
  execs a tool.

## Run

```bash
cd /Users/sim/ProgrammingProjects/1-macOS/ScreenshotFromVideos
run="$PWD/build/mkv-spike/run-3.1-$(date +%Y%m%d-%H%M)"
bash scripts/tests/mkv-spike/check.sh "$run"      # REQUIRE_VISIBLE=0 skips the visible evidence (development only)
```

Visible run (Atlas helper only; `ATLAS_TASK=mkv-3.1` on every command):

1. Build with `harness/build.sh "$vr"`.
2. Copy the two fixtures and `pbread` into the helper with an `atlas environment` plan. Make the `Prüfung clips/` copies
   with `atlas run`.
3. Open the app:
   `atlas open "$vr/bundle/MKVSpikeHarness.app" --env MKV_SPIKE_CLIP_A=... --env MKV_SPIKE_CLIP_B=... --env MKV_SPIKE_SCRIPT=A`.
4. Run `bash harness/visible_run.sh A "$out/A" "$vr/cli/bin/pbread"`, then close the app.
   - The driver advances the app with a trigger file: `atlas run -- touch $HOME/mkv-spike-3.1/<S>/advance` (`TRIGGER=file`,
     the default). It then waits until the app's `step` file reports the action.
   - This needs no keyboard input, so it works while the Mac's screen is locked, when Atlas withholds Accessibility
     input. That was the case on December 7.
   - `TRIGGER=key` sends `n` with `atlas key` instead.
5. Repeat steps 3 and 4 for script B.
6. Copy `$out/{A,B}/{actions.tsv,screens,pasteboard,disk}` into the evidence folder's `visible/`.
