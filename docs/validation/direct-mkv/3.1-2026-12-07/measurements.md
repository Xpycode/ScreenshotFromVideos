# Task 3.1 measurements (M1 Max, native arm64; recorded only, no thresholds)

Milliseconds, median (range). MKV: libmpv adapter, update-driven host, software decode, paused. Native: AVPlayer + AVPlayerItemVideoOutput (first picture / seek) and AVAssetImageGenerator with zero tolerance (single-picture read). The first native repetition includes framework warm-up; MKV repetitions run in one process too.

| Measure | Fixture | MKV path | Native path (same content, .mov/.mp4) |
|---|---|---|---|
| Open to first picture, full index built at open | A | 264.9 (249.0–344.9), n=3 | 14.9 (12.7–228.1), n=4 |
| Open to first picture, index suspended | A | 275.6 (245.5–284.0), n=3 | n/a |
| Seek request to new picture presented | A | 213.7 (206.9–227.7), n=7 | 2.6 (1.9–3.3), n=7 |
| Exact single-picture read for Copy (reader vs image generator) | A | 1.1 (0.8–3.1), n=32 | 7.0 (6.4–12.2), n=7 |
| Open to first picture, full index built at open | B | 244.4 (244.4–244.4), n=1 | n/a (n/a), n=2 |
| Open to first picture, index suspended | B | 243.1 (243.1–243.1), n=1 | n/a |
| Seek request to new picture presented | B | 214.7 (210.2–215.8), n=3 | 4.2 (3.5–48.9), n=3 |
| Exact single-picture read for Copy (reader vs image generator) | B | 1.0 (0.8–2.6), n=16 | 13.2 (12.3–15.9), n=3 |

Peak decoded-cache use of the FFmpeg reader: 537600 bytes per Copy read (max over 48 reads), 537600 bytes per background read. The player's own decoded frames live inside libmpv (not exposed); its host surface is two 320x240 RGBA buffers (614,400 bytes).

Process peak resident memory (getrusage, whole driver process incl. libmpv, OpenGL and two readers): fixture-a 54.3 MiB, fixture-b 48.2 MiB, fixture-b-audio 45.7 MiB, isolation 50.2 MiB, measure 54.6 MiB, positive-fifo-mka 24.0 MiB, positive-fifo-srt 24.1 MiB, positive-sidecars 45.1 MiB

Notes: (1) Native Fixture B has no first picture at time 0: its default track starts at 500 ms (leading gap), so AVPlayer delivers no picture there; the MKV path shows the 500 ms picture at open (mpv behaviour, 2.1/2.4). (2) The MKV seek figure is wall time from the seek command to the return of the render call that drew the new picture, with the 2.4 adapter's settings (hr-seek exact, BLOCK_FOR_TARGET_TIME on, update-driven host); the adapter's log shows the drawing render call returning about 210 ms after the seek even on these tiny clips; whether mpv delays the frame or the render call waits for its target time was not separated. It was not tuned or profiled in this spike. (3) Exact reads: the FFmpeg reader decodes from the preceding keyframe with a warm handle; AVAssetImageGenerator times include its own per-request setup.
