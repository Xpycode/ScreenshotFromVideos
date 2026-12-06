# Task 2.1: which picture did libmpv present?

Experiment-only player adapter, headless checker and visible test app for the direct-MKV spike. Libraries are the
pinned set from task 1.2 (libmpv 0.42.0, client API 2.6, FFmpeg 9.1, no patches); fixtures and the marker verifier
are task 1.1's. Nothing here touches `01_Project/` or the sibling packages.

## Verdict

**The picture-to-key association is NOT established.** The pinned libmpv gives the host no per-picture tag, so
the adapter can only *infer* the key from the playback core's state. The inference holds in every case scripted
here and in over 100 seeded random seek/hold/release scripts (zero wrong keys; about half of the presentations during rapid seeks are refused as UNRESOLVED), but nothing in mpv's locking or API orders the
core's state against the frame the render call draws, so there is no reason it holds "between callbacks".
That fails the plan's pass wording ("a documented reason the association holds"). Treat identity as unproven.

What is established, with evidence in `$run/evidence/`:

1. **No tag in the API.** `mpv_render_context_render()` draws `ctx->next_frame` if the VO thread has handed one over,
   otherwise redraws `ctx->cur_frame` (`video/out/vo_libmpv.c:386-397`). Both are internal `vo_frame` pointers. The only
   public view of them is `MPV_RENDER_PARAM_NEXT_FRAME_INFO`, which returns `flags` and `target_time = frame->pts`, the
   display deadline in the `mpv_get_time_us()` clock (`vo_libmpv.c:465-478`, `include/mpv/render.h:291-302,538-560`).
   It describes only the *next* frame, never the one just drawn, and it is not a media timestamp. The task
   brief rules deadlines out as proof; here they are not even the right kind of value. `video-frame-info` exposes picture
   type and timecode side data only (`player/command.c:2758-2820`). `estimated-frame-number` is derived from `time-pos`.
2. **Core state leads the surface.** `time-pos` is `playback_pts = video_pts` (`player/playloop.c:1138`), and
   `video_pts` is assigned when the core *queues* a frame to the VO (`player/video.c:1315-1326`), not when the render
   call draws it. The VO thread can already hold the next frame while the previous one waits for the host
   (`video/out/vo.c:1002-1009` wakes the core before `draw_frame`). During a seek `time-pos` is the **seek target**
   (`playloop.c:553-555`), and when video reaches EOF in a clip that has audio it is the **audio clock**
   (`playloop.c:1140-1142`). **Smallest failing cases, all reproduced in `$run/evidence/`:**
   * `A08`/`A09`/`A11`/`A13`/`A17` (control rows in `judgement.txt`): with the barrier held, a key built from the core
     clock says the *requested* picture while the surface still shows the old one (core says ordinal 13, surface shows 12).
     This is the plan's own failure mode, and every property-based adapter hits it.
   * `fixture-b-audio` `B05`/`B07`/`B08`: Fixture B with audio enabled, last picture (pts 3000 ms) on screen,
     `time-pos` reads 3.998969 s (the audio clock), which is not any picture's PTS. No key can be derived.
3. **Dropped presentations are silent.** If the host does not render for 200 ms, `flip_page` promotes the pending frame
   to `cur_frame`, increments the VO drop counter and clears `next_frame` (`vo_libmpv.c:504-560`). No `UPDATE_FRAME` is
   ever reported for it, so a host that renders only on that flag never shows it (reproduced during development:
   hold, seek, wait 400 ms, release shows the old picture with the core at the new one). The adapter therefore forces one
   redraw on barrier release and on every `PLAYBACK_RESTART`.
4. **mpv's exact seek is "first picture at or after the target", not "picture covering the target"**
   (`player/video.c:565`, 5 ms tolerance). `seek 2399` on Fixture A shows ordinal 13 (pts 2400), not the held
   ordinal 12. `seek 2999` on Fixture B shows ordinal 2 (pts 3000), not ordinal 1. A product that maps a clip time to
   "the picture held then" cannot use `seek` + display for that; it needs the FFmpeg reader.

### What the adapter does instead (conservative inference, "settled-surface latch")

`mkv_player.c` `decide()` derives a key at every render call, never from the current state at action time:

* it reads core state before and after the render call and accepts only when the core is paused, not seeking,
  `time-pos` did not move across the call, `mpv_render_context_update()` reports no newer frame, and `time-pos` equals one
  packet PTS of the verified stream (libavformat index, nearest match within a quarter tick, ties refused);
* otherwise it reports `UNRESOLVED (reason)`, and playing is always unresolved;
* the last answer is **latched to the surface**. While the barrier is held no render call happens, so the surface and the
  latched key cannot change, whatever the core does (the barrier cases assert exactly this);
* the key is re-derived on each presentation including redraws. It is never carried from a request.

Why this is *not* a proof: the accepted state does not exclude a frame in transit between the core's
`vo_queue_frame()` (`vo.c:884-890`) and the VO thread's `draw_frame()` (`vo_libmpv.c:488-502`). If a render call draws the
previous `cur_frame` inside that window while the core already reports the new frame as settled, the adapter would
claim the new key for the old picture. mpv has no lock or counter that orders those two events for a host (the header
documents the locking order for mpv's own threads only, `vo_libmpv.c:36-52`). It was not observed to happen: the settle
conditions plus one extra render after each restart closed it in all runs. Absence of a counter-example under a timing
margin is not an association.

### Smallest change that would establish it (not applied; the pinned build is patch-free)

`mpv_render_context_render()` already chooses one `frame` under `ctx->lock` (`vo_libmpv.c:386-397`) and renders that same
object. Copying `frame->current->pts` and `frame->frame_id` into a host-supplied out parameter at that point (a new
`MPV_RENDER_PARAM_*` filled by `render`) gives an exact tag of the drawn picture, including redraws, with no inference.
Alternatively the plan's fallback: present an FFmpeg-decoded image together with its own frame identifier, which also
changes playback timing and audio sync and needs its own decision.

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
  `mkvp_open()` fails. Audio is off (`aid=no`) unless `MKV_SPIKE_AUDIO=yes`, because of failing case 2 above.

## Files

| File | Purpose |
|---|---|
| `mkv_player.h/.c` | adapter: libavformat index, mpv + offscreen CGL render, barrier, key derivation |
| `player_check.c` | headless driver: action script in, per-action key and PNG out. Never reads markers or the manifest |
| `check_tools.py` | verifier side: reads markers with `marker-verifier`, checks keys against the 1.1 manifest |
| `cases/*.txt` | action scripts (`fixture-a`, `fixture-b`, `fixture-b-audio`, replays of the app's `n` script) |
| `MKVSpikePlayer.m`, `Info.plist` | visible AppKit test app |
| `build.sh`, `check.sh` | build+sign, and the headless check |

## Run

```bash
cd /Users/sim/ProgrammingProjects/1-macOS/ScreenshotFromVideos
run="$PWD/build/mkv-spike/run-2.1-$(date +%Y%m%d-%H%M)"
bash scripts/tests/mkv-spike/player/check.sh "$run"        # builds, signs, runs every case; exit 0 = every judgement passed
```

Inputs default to task 1.1's `run-1.1-20261206-2313` (override `FIXTURES_RUN`) and 1.2's `run-1.2-20261206-2322`
(`DEPS_RUN`). `STRESS_RUNS=N` sets random overlap scripts per fixture and mode (default 4). Build only:
`bash scripts/tests/mkv-spike/player/build.sh "$run"`.

Evidence in `$run/evidence/`: `check-summary.txt`, `judgement.txt` (one line per judgement), `action-table.tsv`
(action ID, seek request, reported key, verifier marker, verdict), `cases/<case>/{adapter.log,results.tsv,
presentations.tsv,*.png}` (every presentation that changed the surface, with the key claimed for it), `scripts/`,
`codesign-*.txt`. Per shot the driver records: action ID, request, presentation sequence number, reported key, the
core-clock-only key, and the surface PNG.

What `check.sh` judges: every `shot` with a reported key must equal the marker the verifier reads on the surface PNG
(track via the manifest's stream-to-marker map, ordinal, and PTS/time base/clip time against the manifest); `expect=unresolved`
shots must refuse; every claim in `presentations.tsv` is audited the same way (hundreds of redraws during seeks);
`control=naive-differs` rows check that a core-clock-only key really is wrong at the barrier (control, not a failure
when it is). Unresolved answers are counted but are never wrong keys.

## Cases covered (headless)

open, first picture; held picture entry (ordinal 12); seek inside the hold; step forward and back; adjacent pictures before
and after the hold; redraw (same key, new presentation); barrier A to B and B to A at 150 ms, 650 ms and 1.5 s (past the
200 ms drop); overlapping seeks under a barrier; rapid reversals; final delayed picture (ordinal 29) and step past end; play
(refused) then pause; Fixture B gap/offset, clip zero, last picture, barrier both ways; VideoToolbox copy-back decode;
`rebase-start-time=yes`; Fixture B with audio (last picture refused); seeded random seek/hold/release scripts in update-driven and
render-every-pump (display-link style) hosts.

## Visible test app (for Atlas)

App: `$run/bundle/MKVSpikePlayer.app` (Developer ID FDMSRXXN73, hardened runtime, library validation on, no entitlements,
frameworks embedded via `@rpath`). The final path is printed in the task report. It was **not** launched here.

```bash
MKV_SPIKE_CLIP="/abs/path/Prüfung clips/Fixture A – VFR hold.mkv" MKV_SPIKE_SCRIPT=A \
  "$app/Contents/MacOS/MKVSpikePlayer"          # or: open --env ... in the helper
```

* `MKV_SPIKE_CLIP` absolute path (required). `MKV_SPIKE_SCRIPT` = `A` or `B` (required). Optional `MKV_SPIKE_AUDIO=yes`
  (enables audio on `ao=null`; the last picture then reports UNRESOLVED), `MKV_SPIKE_HWDEC=videotoolbox-copy`.
* Press `n` to run the next action. Wait about 1 s after actions that decode (all of them) before screenshotting;
  hold actions need the 1 s so the held picture is decoded and queued.
* Log: `$HOME/mkv-spike-player.log` (helper account home) gets `ACTION`, every change of `STATUS` (reported key, barrier,
  presentation number, raw signals) and the adapter's own lines. Screenshots are matched to log lines by action ID.
* Status field: `NSTextField`, accessibility label and identifier `spike-status`, showing action ID, request, **reported key**
  (`gen`, `track(stream)`, `ordinal`, `pts/num/den`, `clip`), barrier state, presentation number, what the script expects,
  and the **crop geometry**: the picture rect inside the window content in points (origin top-left) and in pixels for the current
  backing scale. The picture is a 320x240 CGImage in a 320x240 point view, nearest-neighbour: 1:1 on a scale-1 display,
  exactly 2x on scale 2. Content layout: picture at x=20, y=20 from the top-left of the content view; status below it.

### Script A (clip: Fixture A) and expected keys

Expected values are the stream/ordinal in the status line; the independent marker on the surface must show track 1 and the same
ordinal. They are checked headlessly by `app-script-a` in `check.sh`.

| n | Action ID | Steps | Surface and reported key |
|---|---|---|---|
| 1 | A01-open | open | ordinal 0, pts 0, clip 0 ms (new generation) |
| 2 | A02-held-entry | seek 400 | ordinal 12, pts 400 |
| 3 | A03-seek-inside-hold | seek 2399 | ordinal 13, pts 2400 (see finding 4) |
| 4 | A04-step-forward | step +1 | ordinal 14, pts 2433 |
| 5 | A05-step-back | step -1 | ordinal 13 |
| 6 | A06-held-from-after | step -1 | ordinal 12 (held picture from the other side) |
| 7 | A07-barrier-A-to-B-held | hold, seek 2400 | **surface and report stay ordinal 12**, barrier HELD. Screenshot, copy and export now |
| 8 | A08-barrier-A-to-B-released | release | ordinal 13 |
| 9 | A09-barrier-B-to-A-held | hold, seek 400 | stays ordinal 13, HELD |
| 10 | A10-barrier-B-to-A-released | release | ordinal 12 |
| 11 | A11-final-delayed | seek 2900 | ordinal 29, pts 2900 (last, delayed by reordering) |
| 12 | A12-step-past-end | step +1 | still 29 |
| 13 | A13-seek-first | seek 0 | ordinal 0 |
| 14 | A14-overlap-first-request-held | hold, seek 400 | stays 0, HELD. Wait 1 s |
| 15 | A15-overlap-second-request-held | seek 2433 | stays 0, HELD |
| 16 | A16-overlap-released | release | ordinal 14 (last request wins; ordinal 12 is never shown) |
| 17 | A17-seek-first-again | seek 0 | ordinal 0 |
| 18 | A18-play | play | UNRESOLVED (not paused); picture moves |
| 19 | A19-pause-after-play | pause | key must equal the marker on the surface (ordinal 12 if paused 0.4 to 2.4 s after play) |

### Script B (clip: Fixture B)

Default track is stream 1 (marker track 3). Reported track is the FFmpeg stream index (1).

| n | Action ID | Steps | Surface and reported key |
|---|---|---|---|
| 1 | B01-open | open | ordinal 0, pts 500, clip 500 ms (the first picture is shown at open although its time is 500 ms) |
| 2 | B02-clip-zero-in-gap | seek 0 | ordinal 0, pts 500 |
| 3 | B03-gap-end | seek 499 | ordinal 0 |
| 4 | B04-second-picture | seek 1000 | ordinal 1, pts 1000 |
| 5 | B05-seek-inside-hold | seek 2999 | ordinal 2, pts 3000 (finding 4) |
| 6 | B06-third-picture | seek 3000 | ordinal 2 |
| 7 | B07-last-held | seek 3999 | ordinal 2 (last picture, ends 4000 ms) |
| 8 | B08-seek-second | seek 1000 | ordinal 1 |
| 9 | B09-barrier-held | hold, seek 3000 | stays ordinal 1, HELD |
| 10 | B10-barrier-released | release | ordinal 2 |
| 11 | B11-barrier-reverse-held | hold, seek 0 | stays ordinal 2, HELD |
| 12 | B12-barrier-reverse-released | release | ordinal 0, pts 500 |

## Open issues

* Identity is unproven (Verdict). If the coordinator wants a decision input beyond "refuses rather than guesses", the choice is
  between a small libmpv patch (frame tag out of `render`) and presenting FFmpeg-decoded pictures.
* The last picture of a clip with audio cannot be keyed from mpv state (failing case 2).
* The visible app was built and signed but not run by this task. Its status text, `n` key handling and crop geometry are
  unverified until the Atlas run.
* x86_64 slices are compiled and linked but not executed (no Rosetta), as in task 1.2.
