# Sustained flash

[sustained-flash.mov](sustained-flash.mov) is a single continuous shot with a ten-frame lighting change. Open a disposable copy, choose Ranges and run Detect Scenes. The production scanner returns three inclusive, zero-based ranges.

| Frames | Background | Start time |
|---|---|---|
| 0–7 | Dark gray | 0/30 s |
| 8–17 | Light gray | 8/30 s |
| 18–29 | Dark gray | 18/30 s |

The flash lasts one third of a second, long enough for both edges to become suggested cuts. A manual range can cross those edges. Each frame carries its ordinal in the eight 12 × 12 blocks at the top left, least significant bit first.

The 192 × 128 Motion JPEG movie was generated with `scripts/tests/NumberedMovieFixture.swift`. The inputs were 30 timestamps at `ordinal × 2,000` ticks on a 60,000 Hz timeline and a final duration of 2,000 ticks. A disposable copy of the fixture writer used background value 210 for frames 8 through 17 and 45 elsewhere. Marker levels remained 12 and 240.

On December 2, 2026, AVFoundation read back all 30 marker IDs and their authored timestamps. The production source index matched the same timestamps and one-second duration. The production scene scan returned the three ranges above. Independently, FFmpeg decoded all 30 frames to PNG and `scripts/tests/run-range-output-check.sh` verified every ID, marker contrast and image size on those source frames.

The movie's SHA-256 is `b9292251909d583b99849c2025e054c38da38795ac9cd3f2bb218e85d69809fc`.
