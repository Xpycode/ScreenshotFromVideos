# Task 3.1: screen, pasteboard and saved PNG on the same action, December 7, 2026

**Entry point:** `bash scripts/tests/mkv-spike/check.sh "$run"`. The harness is in `scripts/tests/mkv-spike/harness/`
(see its README).

**How Copy and Save work.** The player gives the key of the picture on the surface, from libmpv's drawn-frame tag. The
independent FFmpeg reader then decodes exactly that key at full resolution, and the result is written to the pasteboard
and to a PNG.
- Screen pixels are never copied, and the seek request is never used.
- The presentation barrier holds the surface during each action.
- An identity that cannot be resolved fails before anything is written.

## Runs

| Run folder (`build/mkv-spike/`) | Command | Exit | Result |
|---|---|---|---|
| `run-3.1-20261207-0318-final1` | `bash scripts/tests/mkv-spike/check.sh "$run"` | 0 | 37 check steps PASS; judge 106 PASS, 0 FAIL; 7 of 7 negative controls rejected |
| `run-3.1-20261207-0319-final2` | same | 0 | same counts |
| `run-3.1-visible-20261207-0302` | visible run in the Atlas helper (`harness/visible_run.sh A`, then `B`) | — | 36 of 36 visible actions PASS, judged by both runs above |
| `run-2.4-recheck-3.1-0305` | `bash scripts/tests/mkv-spike/player/check.sh "$run"`, after the 3.1 adapter changes | 0 | 149 key judgements PASS, 0 FAIL |

**The visible app is the checked code.** The visible app has CDHash `62335dd5e12e606692b1092700be9364ef35a249`, the
same as the app each final run builds from source.

## Verdict per plan criterion

| Criterion | Result | Counts (headless / visible) |
|---|---|---|
| Screen, pasteboard and disk agree on every required action; track marker, ordinal and full 320×240 size checked independently | **pass** | 48 / 25 Copy+Save actions. All three images are readable and equal to the manifest's marker for the reported key; 39 / 21 also match a scripted `want=` ordinal |
| Old/new pair across the barrier (A while B is held, then B after release) | **pass** | Headless: 5 pairs on A (forward, reverse, rapid reversals, 3 s hold, final picture) and 3 on B. Visible: the same 5 on A (`V09`–`V30`) and 2 on B (`W07`–`W13`) |
| Final delayed picture | **pass** | A ordinal 29 (`A19`, `A20`, `V30`). B ordinal 2 (`B04`, `B07`, `B11`, `W09`, `W18`), also with audio (`C01`, `C02`) |
| Adjacent pictures | **pass** | A 13/14/28/29 (`A15`–`A19`, `V25`, `V28`) |
| Ordinary playback: Copy while playing, key latched with the surface | **pass** | 7 headless (`A02`, `A03`, `A21`–`A24`, `B10`) / 4 visible; core state "playing" recorded in the drawn-frame tag of each (`V04`, `V32`, `V34`, `W15`) |
| Background reads while the player stays on its picture | **pass** | 6 reads (29, 0, 13, 12, 1, 28) on the second reader, both runs. Presentation number and key unchanged. The Copy afterwards is 13 (`A26`, `V38`) |
| Clip replaced with a request pending: old generation cannot publish | **pass** | `A27` and `V42`: the read completed and was refused with `ERR_STALE_GENERATION`. `B13`: the read was cancelled and refused. In every case no file was written and the pasteboard kept its previous image. The new reader also refused the old key (`A28`, `B14`, `V43`) |
| Unresolved identity fails before writing or replacing the pasteboard | **pass** | `A00`, `B00`, `W02` ("no picture"): `ERR_UNRESOLVED_IDENTITY`, no file, change count and content unchanged (`W02` kept Fixture B ordinal 0 from `V44`) |
| First playback with the full index suspended | **pass** | `A01`–`A03`, `I03`–`I04`, `V02`–`V04`: keyed with the ordinal pending, then resolved by the reader's own index |
| `check.sh` rejects missing screenshots, incorrect markers and ambiguous selections | **pass** | Each of 7 mutated evidence copies was rejected: a missing screenshot (headless and visible), a wrong disk marker, a wrong pasteboard marker, duplicate rows with two keys, an OK row with an unresolved key, and a file written for a refused action |
| Direct-file access restricted to the selected file | **pass, with documented blind spots** | See below |
| Equal-PTS tie | **inconclusive** | Covered only by a unit self-test (tie refused, absent refused, unique resolved); no fixture has tied PTS |
| x86_64 runtime | **open gate** | Slices built, signed and inspected statically; Rosetta is absent |

## Pending-index design

While the full index is suspended, a key is generation + stream + integer PTS + time base, with the ordinal pending.
- The integer PTS is the tag's pts on the stream's tick grid, and must lie within a quarter tick of it.
- Copy then makes the Copy reader build its own index on demand and resolve the ordinal by exact PTS.
- An absent PTS (`ERR_PTS_NOT_IN_STREAM`) or a tied PTS (`ERR_AMBIGUOUS_TIE`) is refused before anything is written.
- After `mkvp_build_index()`, the player's own ordinal is used again.

The fixtures are tiny, so the first-picture times with and without the index are close. The evidence is that keys and
Copy work with no player index; it is not a speed-up.

## Visible run (Atlas helper)

**Setup:**
- The signed app `run-3.1-visible-20261207-0302/bundle/MKVSpikeHarness.app` (Developer ID, hardened runtime, no
  entitlements) was opened with `atlas open`.
- The two fixtures and `pbread` were copied in by environment plan `427fef37…`. The `Prüfung clips/` copies were made with
  `atlas run`, and their SHA-256 equals the manifest.

**Driving the app:**
- The Mac's screen locked at about 03:03, so Atlas withheld Accessibility input and no key could be sent.
- The script was instead advanced with `atlas run -- touch $HOME/mkv-spike-3.1/<S>/advance`. The app polls for that file
  and writes the number of each action it ran, which the driver waits for.
- No keys, clicks or scripted input were sent.

**Evidence captured for each action:**
- An Atlas window screenshot at 1 point per pixel, cropped to the picture at x 28, y 60, 320×240.
- After every Copy and refusal, the helper's general pasteboard read back with `pbread` in a separate process.
  The baseline was read before the first action.
- The saved PNGs, collected afterwards with `atlas collect`.

**Clean-up:** done. The app was closed, the files made in the helper were removed, and `cleanup --apply` rolled back the
plan. The helper's general pasteboard still holds the last copied image (`W18`).

## Direct-file evidence

None of this needed sudo or changed settings.

**Runtime PATH and options:**
- Headless cases run with `env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin`, which has no ffmpeg, ffprobe or mpv. Nothing
  execs a tool.
- Homebrew ffmpeg is on the developer PATH and on the helper's shell PATH, but nothing uses it.
- The isolation options are as in 2.4, plus `autocreate-playlist=no`. All libavformat opens use `protocol_whitelist=file`.

**Sibling controls** next to copies of Fixture A in `Prüfung …` folders:
- real files: a `.srt`, a same-name `.mka` (Fixture B's bytes) and an `.m3u` playlist;
- named pipes (FIFOs): `.srt`, `.mka` and `.m3u`.

**Trace methods and results:**
- The in-process fd sampler (`proc_pidinfo`, every 0.5–1 ms; also running in the visible app) saw only:
  - the selected clip;
  - the harness's own output;
  - system paths;
  - macOS's Metal shader cache, read-write, written by the system OpenGL-on-Metal layer.
- The FIFO detector recorded 0 opens of the `.srt`, `.mka` and `.m3u` sidecars.
- **Positive controls** (sidecar loading deliberately on):
  - The sampler saw the `.mka`.
  - The FIFO detector caught both the `.srt` and the `.mka`.
  - The sampler missed the short-lived `.srt` open. That is its blind spot, and why the FIFO detector exists.
  - The `.m3u` has no automatic opener in this configuration, so that control is negative-only.
- **Not traceable without root:** `stat`, `readdir`, and non-FIFO opens shorter than the sampling period.
  `fs_usage`, `dtrace` and `eslogger` were not used.

**Network:** polling `lsof -nP -a -p PID -i` every 0.25 s found nothing. The sampler saw only `AF_UNIX` datagram sockets.
The network itself was not switched off.

**Hashes:** the source SHA-256 equals the 1.1 manifest before and after. The clip copies and sibling files are unchanged,
and no file was created or removed next to the clips.

**Loaded libraries:** 13 images come from the bundle (the executable and 12 dylibs); all others are in `/usr/lib` or
`/System`. The headless driver and the visible app agree.

## Measurements (`measurements.md`, final run 2; no thresholds)

Values are milliseconds: median (range).

| Measure | MKV (libmpv / FFmpeg) | Native (AVFoundation, .mov/.mp4) |
|---|---|---|
| Open to first picture, Fixture A, index built at open | 265 (249–345) | 14.9 (12.7–228; the first repetition includes warm-up) |
| Open to first picture, Fixture A, index suspended | 276 (246–284) | n/a |
| Seek to new picture presented, A / B | 214 / 215 | 2.6 / 4.2 |
| Exact single-picture read for Copy, A / B | 1.1 / 1.0 (FFmpeg reader) | 7.0 / 13.2 (AVAssetImageGenerator) |
| Peak decoded-cache use, reader | 537,600 bytes per read | not measured |
| Compressed size (ditto zip), matched harness app with vs without the embedded frameworks | +24,495,418 bytes universal; +11.6 MB arm64-thinned (size only) | — |

The MKV seek time is unexplained. Even on these 6 KB clips, the render call that draws the new picture returns about
210 ms after the seek. It was not profiled. Native Fixture B has no first picture at time 0 because its first picture
is at 500 ms.

## Files

**Top level:**
- `action-table.tsv`: one row per judged action, headless and visible. Each row has the key, the three markers, the
  pasteboard change count, the sizes and the verdict.
- `judgement.txt`, `summary-final{1,2}.txt`, `measurements.md`.

**`headless/`:**
- `size.txt`, `native-{A,B}.tsv`.
- `architecture.txt`, `codesign-*.txt`, `binary-sha256.txt`.
- `source-sha256-*.txt`, `sibling-sha256-*.txt`, `media-*.txt`.
- `trace/`: fd traces, FIFO logs and loaded images.
- `fixture-a-background.tsv`.
- `pair1/`: the critical pair, each as screen, pasteboard and disk PNG:
  - `A06`: ordinal 12 while 13 is held;
  - `A07`: 13 after release.

**`visible/A`, `visible/B`:**
- `actions.tsv`.
- `screens/`: crops of the judged actions.
- `pasteboard/`: `pbread` readbacks, including `_baseline`.
- `disk/`: the saved PNGs.
- `pbread.txt`, `screenshots.jsonl`, `trace.tsv`, `images.txt`, `background.tsv`, `background/`.

**`visible/full/`:** four full window captures: `V09` (A held, barrier HELD), `V11` (B after release), `V42` (stale request
refused, Fixture B on screen) and `W02` (refused, no picture).

Bulk evidence (every headless surface, pasteboard and disk PNG, plus all logs) stays in the run folders.
