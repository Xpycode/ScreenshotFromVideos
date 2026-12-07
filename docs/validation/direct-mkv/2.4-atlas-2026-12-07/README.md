# Task 2.4: visible run in the Atlas helper, December 7, 2026

**App:** `build/mkv-spike/run-2.4-20261207-0228/bundle/MKVSpikePlayer.app`.
- Developer ID FDMSRXXN73, hardened runtime and no entitlements, so library validation is on.
- Linked against the patched libmpv from task 2.3, which reports which frame each render call draws.

**Setup:**
- Opened with `atlas open`, using `MKV_SPIKE_CLIP=/Users/atlas/mkv-spike/fixture-a.mkv` and `MKV_SPIKE_SCRIPT=A`.
- Fixture A was copied in through Atlas environment plan `f8a62574…` and rolled back by `atlas cleanup --apply` afterwards.

**Method:**
- Each scripted action was advanced with `n`. I waited 1.25 s after each paused step; playback shots were taken without waiting.
- Each window capture (`*-full.png`, 1 point per pixel) was cropped to the picture at x 28, y 60, 320×240 (`*-crop.png`). The Wave 1 `marker-verifier` then read each crop.
- Paused steps: the reported key was read from the `spike-status` field.
- Playback steps: a separate status read lags the picture by about one frame. So the key was read from the status text inside the same screenshot instead (`*-statusband.png`). The app sets the picture and the status text in one `CATransaction`.

| Shot | Action | Reported key (stream 0) | Screen marker (verifier) |
|---|---|---|---|
| A07 | hold, then seek 2400 | ordinal 12, HELD, frame_id 72 (redraw, same picture) | track 1, ordinal 12 |
| A08 | release | ordinal 13, pts 2400, frame_id 84 (REDRAW, new id: promoted after the hold) | ordinal 13 |
| A09 | hold, then seek 400 | ordinal 13, HELD | ordinal 13 |
| A10 | release | ordinal 12, frame_id 96 (REDRAW, new id) | ordinal 12 |
| A11 | seek 2900, the final picture, delayed by reordering | ordinal 29 | ordinal 29 |
| A18-play-1 | playing at 0.1× | ordinal 2, pts 67, core PLAYING (in-shot status) | ordinal 2 |
| A18-play-2 | playing at 0.1× | ordinal 5, pts 133, core PLAYING (in-shot status) | ordinal 5 |
| A18-play-3 | playing through the 2 s hold | ordinal 12, pts 400, core PLAYING | ordinal 12 |
| A19 | pause | ordinal 12 | ordinal 12 |
| A20-play-1 | seek 2400, then play | ordinal 13, core PLAYING (in-shot status) | ordinal 13 |
| A20-play-2 | playing | ordinal 16, pts 2483, core PLAYING (in-shot status) | ordinal 16 |
| A20-play-3 to 5 | playback reached the end | ordinal 29, core paused at end of file | ordinal 29 |
| A21 | pause at the end | ordinal 29 | ordinal 29 |

**Result:** 16 of 16 screenshots agree with the key the player reported. This covers both sides of each held presentation, the frames promoted after a hold, the final picture, and five distinct pictures during playback.

**Not covered:**
- Fixture B, with its gap, offset tracks and audio, was covered only by the headless checks in `player/check.sh`.
- The A18-play-1 and A18-play-2 rows in `mkv-spike-player.log` and the separate status reads are one frame behind their screenshots. This is expected: they were read just before the capture. The in-shot status bands are the evidence for those rows.
