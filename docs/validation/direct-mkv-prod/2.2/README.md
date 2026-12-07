# Task 2.2 — MKV player surface: validation evidence (December 7, 2026)

## Headless audit (`headless/`)

```bash
bash scripts/tests/run-mkv-playback-tests.sh \
  /Users/sim/ProgrammingProjects/1-macOS/ScreenshotFromVideos/build/mkv-fixtures/run-20261207-092436-1 \
  build/validation-2.2/headless          # exit 0: "PASS mkv playback: 0 failures"
```

The app's `MKVPlaybackController` renders offscreen (OpenGL into IOSurfaces, no window, `ao=null`). Every
presentation, whether paused, behind a held seek or playing, is saved as a PNG next to the key the controller
reported for it. The fixture marker verifier reads the picture, and the manifest maps the marker to a stream and PTS.

| Result | Value |
|---|---|
| Presentations audited | 803: 795 keyed (22 with a pending ordinal before the index arrived), 385 keyed while playing, 8 equal-PTS refusals (correct), 0 without a picture |
| **Wrong keys** | **0** |
| Shots judged | 111 with expected ordinals, 0 failures. In 10 of 102 control shots the `time-pos` clock key differed from the drawn key (held seeks, playback) |
| Orientation | ORIENTED: libmpv `video-params/rotate=270` (clockwise, which is 90° counterclockwise). The surface is upright 320×240, the marker reads, and the 8 colour patches are within tolerance (`surfaces/ORIENTED-0.png`, `oriented-patches.txt`). libmpv's Matroska demuxer applies the Projection roll as FFmpeg does. `video-out-params/dw,dh` are pre-rotation (240×320) |
| Track selection | B: verified FFmpeg stream 1 → libmpv `vid` 2, chosen in `on_preloaded` by `ff-index`. The cover art (`albumart`) is refused. Audio-only fails with "no video track with FFmpeg stream index 0", and a corrupt header fails with an end-file error |
| Direct-file (`isolation/`) | FIFO sidecars `.srt/.ass/.mka/.m3u` next to the clip were opened 0 times. Real sidecars with the fd sampler: only the two clips were open, and the only sockets were AF_UNIX. Positive controls (raw libmpv with discovery on): the `.srt` and `.mka` FIFOs were each hit, and the sampler saw the loaded `.mka`. Hashes and folder listings are unchanged, and so are the fixture originals |
| Lifecycle | `close()` is idempotent. Nothing was published after closing during a held seek. Event streams finish. An index or key from another generation is ignored. Closing while loading or while playing is safe |

Latency (`headless/latency.tsv`, recorded, not optimised):

- **First picture:** 50–206 ms from `init` (the first open in a process is the slowest).
- **Seek to a keyed picture:** 39–87 ms on A (VFR, B-frames) and 18–28 ms on B.
- **Spike baseline:** about 265 ms and 214 ms.
- **Atlas app:** the first picture took 305 ms from the test window's start, including the FFmpeg probe and window creation.

## Atlas helper (`atlas/A`, `atlas/B`)

The fresh Debug build (`build/dd-2.2`, ad hoc) was opened with `atlas open` in the helper only, with
`SFV_MKV_SURFACE_TEST`, `SFV_MKV_SURFACE_SCRIPT` and `SFV_MKV_SURFACE_DIR` set. The fixture copies were made with an
`atlas environment` plan. The driver is `scripts/tests/MKVPlaybackTests-atlas.sh`. For each action it touches a
trigger file, reads the status line, takes a window screenshot, reads the status line again, crops the picture
1:1 (`screens/`) and reads the marker. The status line and the picture are committed in one Core Animation
transaction.

- **A** (`atlas/A/judgement.txt`, failures=0). Covered:
  - First picture with a pending ordinal, then the index arrives.
  - Seek to 12.
  - Held seek to 13: the screen and the key stay on 12. On release both show 13.
  - Held seek back to 12, both sides.
  - Step +1, then the final picture 29.
  - Held seek to 0 from 29.
  - Quarter-speed playback, pause, and play to the end, which shows the final picture 29.

  In `V12` the status changed during capture. The screenshot itself shows key #10, pts 333, and the marker reads
  #10 (`raw/V12-play-quarter-speed.png`).
- **B** (`atlas/B/judgement.txt`, failures=0). Covered:
  - Offset clip on stream 1, first picture at pts 500.
  - Seek to 2 s, which shows the held picture #1.
  - Held seek to #2, both sides.
  - Clip zero in the leading gap, which shows #0.
  - Play to the end, which shows the final #2.

  In `W07` the status moved during capture. The screenshot shows key #2, pts 3000, and the marker reads #2.
- **Cleanup:** the app quit itself (`Z-finish`). Atlas cleanup was applied, which removed the copies and the
  clips, and the helper's test folder was deleted.

## Open issues

- **Pacing with audio.** The keys stay correct because they come from the drawn tag, but the timing is off:
  - libmpv shows the clip's **final** picture early after a long hold. On B, pts 3000 appeared about 455 ms
    after pts 1000 instead of 2000 ms. This happened headless with `ao=null` and in the helper with Core Audio.
  - At 0.5x with audio, B's second picture came at 1x timing.
  - Without audio, pacing is within 33 ms at 0.5x, 1x and 2x.
  - This likely comes from libmpv's audio-clock video timing (`video.c` resets `delay` at video EOF). It belongs
    with task 3.2.
- **Equal-PTS pictures.** They are refused (`presentedFrame == nil`, "equal-PTS tie"), as in the spike. A seek to the
  second picture of a tie shows the first.
- **Reverse playback (J)** is refused (`setRate(<0)` returns false). Forward rates are 0.01–100x.
- **Seeks before the index arrives** use libmpv's rule ("first picture at or after"). After the index arrives,
  `seek(to: time)` shows the picture held at that time.
