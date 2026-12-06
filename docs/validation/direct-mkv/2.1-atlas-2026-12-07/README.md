# Task 2.1 — visible run in the Atlas helper, December 7, 2026

App: `build/mkv-spike/run-2.1-20261207-0041/bundle/MKVSpikePlayer.app` (Developer ID FDMSRXXN73, hardened runtime, no entitlements, so library validation is on), opened by `atlas open` with `MKV_SPIKE_CLIP=/Users/atlas/mkv-spike/fixture-a.mkv` and `MKV_SPIKE_SCRIPT=A` (Fixture A copied in through an Atlas environment plan, rolled back afterwards). Each `n` press advanced one scripted action. The status text was read through accessibility (`spike-status`), and each Atlas window screenshot was cropped to the picture (x 28, y 60, 320×240 at the capture's 1 point per pixel) and read by the Wave 1 `marker-verifier`.

| Step | Action | Adapter key (stream 0) | Screen marker (verifier) |
|---|---|---|---|
| A01–A05 | open, seek 400, seek 2399, step +1, step −1 | 0, 12, 13, 14, 13 (status only) | — |
| A06 | step −1 | ordinal 12, pts 400 | track 1, ordinal 12 |
| A07 | hold, then seek 2400 | ordinal 12 (HELD) | ordinal 12 |
| A08 | release | ordinal 13, pts 2400 | ordinal 13 |
| A09 | hold, then seek 400 | ordinal 13 (HELD) | ordinal 13 |
| A10 | release | ordinal 12 | ordinal 12 |
| A11 | seek 2900 (final picture) | ordinal 29 | ordinal 29 |

All visible keys agree with the screen, including both sides of the held presentation. This does not establish identity: the adapter infers the key from mpv's core state and cannot show why the association holds between render calls (see `scripts/tests/mkv-spike/player/README.md`). Fixture B's gap and offset were covered headlessly only. `mkv-spike-player.log` is the app's own action log, collected from the helper.
