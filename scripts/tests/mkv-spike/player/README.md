# Tasks 2.1 and 2.4: which picture did libmpv present?

Experiment-only player adapter, headless checker and visible test app for the direct-MKV spike. Libraries are task 2.3's
patched set (libmpv 0.42.0 plus `MPV_RENDER_PARAM_DRAWN_FRAME_INFO`, client API 2.6, FFmpeg 9.1); fixtures and the marker
verifier are task 1.1's. Nothing here touches `01_Project/` or the sibling packages. Task 2.1 ran the same harness on the
unpatched 1.2 set and could only infer keys; its findings are kept below where they still matter.

## Verdict (task 2.4)

**The picture-to-key association is established by construction**, given the task 2.3 patch, and the evidence agrees with
it: in three full runs every key claimed for any presentation equals the independent marker on that surface (0 wrong keys),
including the held barrier, redraws, mpv's dropped-presentation path, overlapping and rapid seeks, the final picture with
audio enabled, and playback at 0.1x to 2x in both host modes. Refusals happen only when the render call drew no picture.

**Why it holds (source level).** Each `mpv_render_context_render()` call passes `MPV_RENDER_PARAM_DRAWN_FRAME_INFO`. The
patched `vo_libmpv.c` picks the frame to draw under `ctx->lock` (take `next_frame`, else re-reference `cur_frame` as a redraw,
else a blank dummy), copies `frame_id`, `current->pts` and the flags from **that same local `frame` pointer** before the lock
is released, and hands that pointer to the renderer. No other thread can swap the frame between the copy and the draw,
because the draw uses the local pointer, not the shared fields. On the host side `do_render()` (`mkv_player.c`) reads the
FBO back right after that call on the single pump thread, before any other render, and stores the pixels and the tag as one
presentation record. So the pixels and the tag of presentation *n* come from one render call and one frame object. The key
is then a pure function of the tag: `pts` (seconds, player timeline = container timeline with `rebase-start-time=no`) is
mapped to the nearest packet PTS of the verified stream in the libavformat index, within a quarter tick, equal-PTS ties
refused, giving integer PTS, ordinal, time base and clip time; the generation is the clip-open counter. Core state
(`time-pos`, `pause`, `seeking`) is no longer used for identity; it is logged only, and the `control=naive-differs` rows show it is
still wrong at the barrier.

**What is enforced, not assumed.**

* Compile time: `mkv_player.c` has `#error` unless `MPV_RENDER_HAS_DRAWN_FRAME_INFO` is defined. `check.sh` proves it by
  compiling against the unpatched 1.2 header (must stop at that `#error`).
* Run time: the tag struct is zeroed before every call and `FILLED` is required. `mkvp_open()` renders once before
  `loadfile` and fails with "loaded libmpv did not fill MPV_RENDER_PARAM_DRAWN_FRAME_INFO (FILLED unset)" on an unpatched
  library; a later call without `FILLED` sets `mkvp_fatal()` (driver exits 3, app shows a fatal alert). `check.sh` runs the
  same signed checker with the unpatched 1.2 dylibs swapped in and requires that error.
* Identity is judged by `frame_id`/`SAME_PICTURE` and the pts mapping, never by `REDRAW`.

**What remains open.**

* The equal-PTS tie refusal is implemented but not exercised: neither fixture has tied PTS (`ties=0` in the logs).
* The tag pts equals the container PTS only for plain files with `rebase-start-time=no` (no EDL, ordered chapters, timeline,
  or `--video-pts-offset`-style options); the adapter pins or disables those. `interpolation` must stay off (default).
* `frame_id` is unique only per video output; the key does not depend on it (it is logged and used only for the
  redraw/drop observations), so a VO reinit cannot cause a wrong key, but a product that caches by `frame_id` must not.
* The headless surface is an FBO readback. In the visible app the picture and the status are committed in one Core Animation
  transaction (below); that the window server shows them together is what the Atlas screenshots check.
* VideoToolbox zero-copy (`hwdec=videotoolbox` without copy-back) and x86_64 execution were not run (x86_64 is compiled
  only, no Rosetta, as in 1.2). The patch is a local modification of LGPL code that a product would have to carry.

## Evidence (task 2.4 runs, all exit 0)

| Run folder (`build/mkv-spike/`) | Shots judged (keyed) | Presentations audited (keyed / keyed while playing) | Refused | Wrong keys | Controls |
|---|---|---|---|---|---|
| `run-2.4-20261207-0219` | 149 (144) | 503 (477 / 262) | 26, all "no picture" (one pre-load render per open) | 0 | 18 discriminating, 0 weak |
| `run-2.4-20261207-0224` | 149 (144) | 502 (476 / 263) | 26, all "no picture" | 0 | 18, 0 weak |
| `run-2.4-20261207-0228` (final code) | 149 (144) | 501 (475 / 263) | 26, all "no picture" | 0 | 19, 0 weak |

Runs 1 and 2 differ from the final code only in `fixture-b-audio` `B12`, whose `control=` flag was ignored (option order);
its key judgement was the same. Stress (16 seeded scripts per run): about 114 presentations, about 98 keyed, 16 refused, each
the pre-load "no picture"; zero refusals during rapid seeks. Both unpatched-library negative controls passed in every run.

## Observations

* **Previously failing barrier rows** `A08`/`A09`/`A11`/`A13`/`A17` (`fixture-a`): the key is the surface's (ordinal 12,
  12, 13, 12, 0) while the core clock says 13, 13, 12, 0, 14 (control rows: naive key wrong). The tag was taken by the last render
  before the hold, and no render happens while it is held, so the claim cannot move with the core.
* **Fixture B with audio** (`fixture-b-audio`): `B05`/`B07` key ordinal 2, pts 3000 (2.1: UNRESOLVED, `time-pos` was the
  audio clock 3.998969 s); `B08` (hold C to B) keys ordinal 2 while the core says 1; `B12` plays to the end with audio and
  keys the final picture, ordinal 2.
* **Dropped presentation (mpv's 200 ms path)**: holding the barrier for 500 ms to 1.5 s after a seek makes `flip_page()`
  promote the queued frame without a render call. The first render after release (forced redraw) reports `REDRAW` **without**
  `SAME_PICTURE`, a `frame_id` never drawn before, and the key matches the marker (`A10`, `A12`, `A14`, `B09`, `B11`, checked by
  `tag=redraw-new`). `frame-drop-count` rises in some of these but mpv resets it on seeks, so it is supporting evidence only.
  While **playing**, the same 400 ms hold (`P07`/`P08`) looks different: mpv promotes and then replaces the queued frames, so
  they are never drawn at all (run 1 update host: `frame_id` 144 and 145 missing, `vo_drops` 1 to 3), and the first render after
  release takes the next queued frame (146, not `REDRAW`); its key matched the marker. Source argument: `cur_frame` changes only by a render taking `next_frame` (which then
  becomes the "previous" id) or by that promotion, so `REDRAW` + picture + not `SAME_PICTURE` identifies the promotion.
* **frame_id across seeks**: each seek or backward step jumps the id by 12 (`vo.c` reset adds `VO_MAX_REQ_FRAMES + 1`),
  a forward step adds 1, playback adds 1 per picture. Re-seeking to the same picture (`A02b`, seek 400 twice) gives a new
  `frame_id` and the same key, so `frame_id` names a decode, the key names the source picture. Redraws keep the id and set
  `SAME_PICTURE` (`A07`, `tag=same`). The first picture after open had `frame_id` 23.
* **mpv's exact seek is "first picture at or after the target"** (2.1 finding, unchanged): `seek 2399`, and also `seek 1000`
  on Fixture A, show ordinal 13 (pts 2400); `seek 2999` on Fixture B shows ordinal 2. Mapping a clip time to "the picture
  held then" still needs the FFmpeg reader.
* **Core clock vs drawn picture during playback**: in run 1, 119 of 965 render calls made while playing had `time-pos` (read
  right after the call) different from the drawn picture's pts (118 ahead, mostly by 16 to 67 ms, twice 2 s across the hold; 1 behind). The tag-based keys for all of them
  matched the markers; any key built from core state while playing would have been wrong that often.
* **No picture**: only the pre-load self-check render of each open (`A00`/`B00`, `expect=no-picture`; marker unreadable). No
  other presentation in either run was refused, including all rapid-seek stress presentations (2.1 refused about half).

## Track and clip-zero mapping (established)

* `mkvp_open()` selects the verified stream with libavformat: default-disposition video that is not `ATTACHED_PIC` and has a
  decoder, else the first such stream in file order. It indexes that stream's packet PTS (sorted = presentation order, ordinal).
* It then finds the mpv track whose `track-list/N/ff-index` equals that stream index and forces `vid` to it, and records whether
  mpv's own automatic choice matched (`mpv_auto_choice_matched` in the log; both fixtures: yes). Fixture B resolves to
  stream 1 (marker track 3) although stream 0 is the first video track. Cover art is an attachment, not a stream.
* `rebase-start-time=no`: `time-pos`, `seek` and keys are on the container timeline and clip zero is container zero. Fixture B's
  500 ms gap is clip time 0..500: `seek 0` and `seek 499` both show ordinal 0 (pts 500). Both fixtures have `demuxer-start-time`
  0, so mpv's default `rebase-start-time=yes` gives identical results (case `fixture-b-rebase-yes`); a clip whose
  streams all start late would differ, which is why the adapter pins the option instead of relying on the default.
* Isolation: `config=no`, `sub-auto=no`, `audio-file-auto=no`, `autoload-files=no`, `access-references=no`,
  `ordered-chapters=no`, `load-unsafe-playlists=no`, default bindings, OSC, `terminal`, watch-later and resume off;
  `load-scripts` and `ytdl` do not exist in this build (feature compiled out). Required options must be accepted or
  `mkvp_open()` fails. Audio is off (`aid=no`) unless `MKV_SPIKE_AUDIO=yes`. Since 2.4 audio no longer matters for identity
  (`fixture-b-audio` keys the last picture), the default is kept only so runs stay comparable with 2.1.

## Files

| File | Purpose |
|---|---|
| `mkv_player.h/.c` | adapter: libavformat index, mpv + offscreen CGL render, barrier, drawn-frame tag to key |
| `player_check.c` | headless driver: action script in, per-action key, tag and PNG out. Never reads markers or the manifest |
| `check_tools.py` | verifier side: reads markers with `marker-verifier`, checks keys against the 1.1 manifest, audits every presentation, checks `tag=` expectations |
| `cases/*.txt` | action scripts (`fixture-a`, `fixture-b`, `fixture-b-audio`, `playback` with `$MODE`, replays of the app's `n` scripts) |
| `MKVSpikePlayer.m`, `Info.plist` | visible AppKit test app |
| `build.sh`, `check.sh` | build+sign, and the headless check (incl. the two unpatched-library negative controls) |

## Run

```bash
cd /Users/sim/ProgrammingProjects/1-macOS/ScreenshotFromVideos
run="$PWD/build/mkv-spike/run-2.4-$(date +%Y%m%d-%H%M)"
bash scripts/tests/mkv-spike/player/check.sh "$run"        # builds, signs, runs every case; exit 0 = every judgement passed
```

Inputs default to task 1.1's `run-1.1-20261206-2313` (override `FIXTURES_RUN`) and task 2.3's patched
`run-2.3-20261207-0203` (`DEPS_RUN`; build.sh has the same default). `UNPATCHED_RUN` (default 1.2's `run-1.2-20261206-2322`)
feeds the negative controls. `STRESS_RUNS=N` sets random overlap scripts per fixture and mode (default 4). Build only:
`bash scripts/tests/mkv-spike/player/build.sh "$run"`.

Evidence in `$run/evidence/`: `check-summary.txt`, `judgement.txt` (one line per judgement, with the tag), `action-table.tsv`
(case, action, request, reported key, verifier marker, frame_id, tag flags, core state, verdict), `negative-*.txt`,
`cases/<case>/{adapter.log,results.tsv,presentations.tsv,*.png}`, `scripts/`, `codesign-*.txt`. `presentations.tsv` has one row
per presentation that changed the pixels, the claim or the `frame_id`: key, reason, PNG, new/same picture, `frame_id`, tag
flags, core state (`playing`/`paused`) and `vo_drops`. `adapter.log` logs every render call's tag (`frame_id`, flags, pts,
`same_picture`) next to the core state before and after.

What `check.sh` judges: every `shot` with a reported key must equal the marker the verifier reads on the surface PNG
(track via the manifest's stream-to-marker map, ordinal, and PTS/time base/clip time against the manifest); `expect=no-picture`
shots must refuse with "no picture" on an unreadable surface; `want=N` must match the surface; `tag=new-id|same|redraw-new`
checks the drawn-frame flags and `frame_id` against the previous shot; every row of `presentations.tsv` is audited the same way,
**including those drawn while playing**; a refusal for any reason other than "no picture" or "equal-PTS tie" is a failure, and a
"no picture" claim on a surface with a readable marker is a failure; `playback*` cases must audit at least 10 distinct
ordinals while playing; `control=naive-differs` rows check that a core-clock-only key is wrong (control, not a failure).

## Cases covered (headless)

| Case | Host | What it covers |
|---|---|---|
| `fixture-a` | update-driven | no picture before first frame; first picture; held entry; same picture re-seeked (new `frame_id`); seek inside hold; steps; redraw (`SAME_PICTURE`); barrier A to B at 150/650 ms and B to A at 500 ms, 1.5 s hold (dropped path on release); final delayed picture, step past end; overlapping seeks under a hold; rapid reversals; play (keyed) and pause |
| `fixture-b` | update-driven | gap/offset, clip zero, seek inside hold, last picture, barrier both ways with dropped path |
| `fixture-b-audio` | update-driven, audio on | the 2.1 refusals `B05`/`B07`/`B08` now keyed; play to end with audio (final picture) |
| `app-script-a`, `app-script-b` | update-driven | replay of the visible app's `n` scripts with 1 s between actions, `want=` = README tables, incl. the slow-playback steps |
| `fixture-a-videotoolbox` | update-driven | `fixture-a` with VideoToolbox copy-back decode |
| `fixture-b-rebase-yes` | update-driven | `fixture-b` with mpv's default `rebase-start-time=yes` |
| `playback-update`, `playback-always`, `playback-videotoolbox` | update-driven / render-every-pump / VT copy-back | play to end at 1x, 0.5x through the hold, seek while playing, pause, step, 2x to end, barrier held 400 ms while playing then released; every playback presentation audited |
| `stress-{a,b}-{hold,always}-{1..4}` | update-driven with random holds / render-every-pump | seeded random seek/hold/release scripts (seeds 101..104, 201..204) |

## Visible test app (for Atlas)

App: `$run/bundle/MKVSpikePlayer.app` (Developer ID FDMSRXXN73, hardened runtime, library validation on, no entitlements,
frameworks embedded via `@rpath`). The final path is printed in the task report. It was **not** launched here.

```bash
MKV_SPIKE_CLIP="/abs/path/Prüfung clips/Fixture A – VFR hold.mkv" MKV_SPIKE_SCRIPT=A \
  "$app/Contents/MacOS/MKVSpikePlayer"          # or: open --env ... in the helper
```

* `MKV_SPIKE_CLIP` absolute path (required). `MKV_SPIKE_SCRIPT` = `A` or `B` (required). Optional `MKV_SPIKE_AUDIO=yes`
  (enables audio on `ao=null`; the last picture is still keyed), `MKV_SPIKE_HWDEC=videotoolbox-copy`.
* Press `n` to run the next action. Wait about 1 s after actions that decode before screenshotting; hold actions need the 1 s
  so the held picture is decoded and queued. Playback steps say how long their pictures stay.
* Log: `$HOME/mkv-spike-player.log` (helper account home) gets `ACTION`, every change of `STATUS` (reported key, tag, barrier,
  presentation number, raw signals) and the adapter's own lines, including one `present #N tag(frame_id=… flags=… pts=…)` per
  render call. Screenshots are matched to log lines by action ID and presentation number.
* Status field: `NSTextField`, accessibility label and identifier `spike-status`, showing action ID, request, **reported key**
  (`gen`, `track(stream)`, `ordinal`, `pts/num/den`, `clip`), the **drawn-frame tag** (`frame_id`, flags, pts, and whether the
  core was `PLAYING` or `paused` when that picture was drawn), barrier state, presentation number, what the script expects, and
  the **crop geometry**: the picture rect inside the window content in points (origin top-left) and in pixels for the current
  backing scale. The picture is a 320x240 CGImage in a 320x240 point view, nearest-neighbour: 1:1 on a scale-1 display, exactly
  2x on scale 2. Layout: picture at x=20, y=20 from the top-left of the content view (unchanged from 2.1); status below it
  (now 300 pt tall, so the window is 60 pt taller than in 2.1).
* **Picture and status belong together.** The timer pumps the adapter on the main thread. When a render call produced a new
  presentation, `tick` builds the CGImage from that presentation's pixels and, inside one explicit `CATransaction` with
  actions disabled, sets the picture layer's `contents`, sets the status text from `mkvp_identify()` (the tag of the same
  presentation) and forces the text field to draw (`displayIfNeeded`) before `commit`. Both changes therefore reach the window
  server in the same commit, with no implicit cross-fade on the picture, so a window screenshot, also during playback, shows
  a picture and a status line from the same render call. Nothing else changes the picture.

### Script A (clip: Fixture A) and expected keys

Expected values are the stream/ordinal in the status line; the independent marker on the surface must show track 1 and the same
ordinal. They are checked headlessly by `app-script-a` in `check.sh` (playback steps: shots at fixed times, every presentation
audited).

| n | Action ID | Steps | Surface and reported key |
|---|---|---|---|
| 1 | A01-open | open | ordinal 0, pts 0, clip 0 ms (new generation) |
| 2 | A02-held-entry | seek 400 | ordinal 12, pts 400 |
| 3 | A03-seek-inside-hold | seek 2399 | ordinal 13, pts 2400 (first picture at or after the target) |
| 4 | A04-step-forward | step +1 | ordinal 14, pts 2433 |
| 5 | A05-step-back | step -1 | ordinal 13 |
| 6 | A06-held-from-after | step -1 | ordinal 12 (held picture from the other side) |
| 7 | A07-barrier-A-to-B-held | hold, seek 2400 | **surface and report stay ordinal 12**, barrier HELD (13 decoded and queued). Wait 1 s, screenshot |
| 8 | A08-barrier-A-to-B-released | release | ordinal 13; tag `REDRAW` with a new `frame_id` (dropped-presentation path) |
| 9 | A09-barrier-B-to-A-held | hold, seek 400 | stays ordinal 13, HELD |
| 10 | A10-barrier-B-to-A-released | release | ordinal 12 |
| 11 | A11-final-delayed | seek 2900 | ordinal 29, pts 2900 (last, delayed by reordering) |
| 12 | A12-step-past-end | step +1 | still 29 |
| 13 | A13-seek-first | seek 0 | ordinal 0 |
| 14 | A14-overlap-first-request-held | hold, seek 400 | stays 0, HELD. Wait 1 s |
| 15 | A15-overlap-second-request-held | seek 2433 | stays 0, HELD |
| 16 | A16-overlap-released | release | ordinal 14 (last request wins; ordinal 12 is never shown) |
| 17 | A17-seek-first-again | seek 0 | ordinal 0 |
| 18 | **A18-play-slow** | speed 0.1, play | **PLAYING**: ordinals 0..11 change every 0.33 s for 3.7 s, then ordinal 12 stays until about 24 s. Key = marker of each picture; tag line says `core PLAYING` |
| 19 | A19-pause-after-play | pause | key = marker (ordinal 12 if pressed 4 to 24 s after 18) |
| 20 | **A20-play-slow-after-hold** | seek 2400, play | **PLAYING** at 0.1x from ordinal 13: 13..29 change every 0.33 s for about 5.3 s, then 29 stays (mpv pauses at the end) |
| 21 | A21-pause-at-end | pause | final picture, ordinal 29, pts 2900 (press at least 6 s after 20) |

### Script B (clip: Fixture B)

Default track is stream 1 (marker track 3). Reported track is the FFmpeg stream index (1).

| n | Action ID | Steps | Surface and reported key |
|---|---|---|---|
| 1 | B01-open | open | ordinal 0, pts 500, clip 500 ms (the first picture is shown at open although its time is 500 ms) |
| 2 | B02-clip-zero-in-gap | seek 0 | ordinal 0, pts 500 |
| 3 | B03-gap-end | seek 499 | ordinal 0 |
| 4 | B04-second-picture | seek 1000 | ordinal 1, pts 1000 |
| 5 | B05-seek-inside-hold | seek 2999 | ordinal 2, pts 3000 |
| 6 | B06-third-picture | seek 3000 | ordinal 2 |
| 7 | B07-last-held | seek 3999 | ordinal 2 (last picture, ends 4000 ms); keyed also with `MKV_SPIKE_AUDIO=yes` |
| 8 | B08-seek-second | seek 1000 | ordinal 1 |
| 9 | B09-barrier-held | hold, seek 3000 | stays ordinal 1, HELD |
| 10 | B10-barrier-released | release | ordinal 2 |
| 11 | B11-barrier-reverse-held | hold, seek 0 | stays ordinal 2, HELD |
| 12 | B12-barrier-reverse-released | release | ordinal 0, pts 500 |
| 13 | **B13-play-slow** | seek 500, speed 0.5, play | **PLAYING**: ordinal 0 for 1 s, ordinal 1 from 1 to 5 s, ordinal 2 (final) from 5 s |
| 14 | B14-pause-at-end | pause | ordinal 2, pts 3000 (press at least 8 s after 13) |

## Task 2.1 background (unpatched libmpv, superseded for identity)

2.1 established, and 2.4 relies on: (1) unpatched libmpv 0.42 has no per-picture tag (`NEXT_FRAME_INFO` only gives the next
frame's display deadline); (2) core state leads the surface (`time-pos` is set when the core queues a frame, is the seek target
during a seek and the audio clock at video EOF with audio); (3) mpv silently promotes a frame the host did not render within
200 ms, so the adapter forces one redraw on barrier release and on every `PLAYBACK_RESTART` (kept in 2.4); (4) exact seek shows
the first picture at or after the target. 2.1's adapter inferred keys from core state with a settled-surface latch and refused
while playing; that inference is removed in 2.4.

## Open issues

* Atlas run of the signed app (six or more screenshots incl. playback) is the coordinator's and still pending; until then the
  one-transaction picture/status claim and the crop geometry are argued, not observed.
* Equal-PTS tie refusal untested at run time (no fixture with ties).
* x86_64 slices compiled and linked, not executed; VideoToolbox zero-copy not run.
