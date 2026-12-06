# Task 2.2 — exact full-resolution picture read with FFmpeg

Experiment-only reader and standalone driver. It links only the pinned universal FFmpeg 9.1 (LGPL) from
task 1.2 (`libavformat/avcodec/avutil/swscale`, `@rpath`), ad-hoc signed. It never reads `manifest.json` or
pixel markers; only `cases.py` (the test side) and `bin/marker-verifier` (task 1.1) do.

| File | Role |
|---|---|
| `reader.h`, `reader.c` | The reader (C). One independent `AVFormatContext` + decoder per `RdReader`. |
| `driver.c` | `mkvread <outdir> [script]`: command script in, `RESULT`/`INFO`/`STATS` lines out, one PNG per single-picture request. |
| `build.sh <run> <libav-run>` | Builds `<run>/bin/mkvread`. |
| `cases.py` | Test harness: manifest to script and expectations; evaluates results and runs the verifier on each PNG. |
| `check.sh <run>` | Build, run, verify. Exit 0 only if every case passes. |

```bash
run="$PWD/build/mkv-spike/run-2.2-$(date +%Y%m%d-%H%M)"
bash scripts/tests/mkv-spike/reader/check.sh "$run"      # FIXTURE_RUN / LIBAV_RUN override the newest run-1.1 / run-1.2
```

## Interface

- `rd_open(path, generation, max_cache_bytes)`: local `file` protocol only. Selects the default supported
  video stream, else the first supported in file order; attached pictures (cover art) are excluded. Captures
  a `RdTrackIdentity`: stream index, codec, coded size and a fingerprint of the track header (extradata,
  title, language, profile, flags). FFmpeg 9.1 reports `AVStream.id == 0` for every Matroska track, so the
  track number is not available and the fingerprint replaces it.
- `rd_ensure_index`: on demand, demuxes (no decoding) every packet of the selected track, sorts by integer
  PTS (ties keep decode order) and so assigns presentation ordinals. Records clip zero (container start, in
  stream ticks), leading gap (first PTS minus clip zero), display end (last PTS + packet duration, else
  container duration; excluded), keyframes and tie groups.
- `rd_resolve_time(gen, track, num/den)`: exact `__int128` comparison, no floating seconds. Returns the
  picture with `pts <= instant < next distinct pts`; `ERR_LEADING_GAP` before the first PTS,
  `ERR_AT_OR_AFTER_END` at or after the display end.
- `rd_read_picture(RdKeyRequest{generation, track, ordinal, pts, time_base})`: rejects with a specific status
  (`STALE_GENERATION`, `WRONG_TRACK`, `ORDINAL_RANGE`, `KEY_MISMATCH` when pts or time base disagree with the
  ordinal), never a nearest frame. Then: latest key packet at or before the target in decode order, `av_seek_frame`
  to its PTS (backward), `avcodec_flush_buffers`, decode forward, match by frame PTS (nth frame for a tie
  group), drain with a NULL packet at EOF, convert to full-resolution RGBA with `sws_scale_frame`, free all.
- Key reported per picture: stream index, ordinal, PTS, time base, clip-relative PTS (same ticks), display
  end, tie count and index. Clip mapping is reported separately in `INFO`.
- Cache: working decoder frame + kept target frame + RGBA output are counted against `max_cache_bytes`
  (64 MiB in the driver; `ERR_CACHE_LIMIT` beyond). Nothing else is retained (reordered frames are compared
  by PTS and released). Peak is reported per request and per reader.
- Cancellation: `rd_set_cancel` callback polled once per packet (index scan and decode). A cancelled request
  flushes the decoder and leaves the reader usable; `rd_close` frees every handle. `STATS` lines report live
  format/codec contexts, frames, packets, scaler contexts and buffers (the driver exits 1 if any remain).
- Decoder runs single-threaded for deterministic order and a bounded in-flight count. Software decode only.

## Results (December 7, 2026, M1 Max, native arm64)

Recorded by the runs named in the task report. `check.sh` reported 144 PASS / 0 FAIL, exit 0, twice into fresh
folders.

- First, adjacent, held and final pictures read in nonsequential order for both fixtures; the verifier read
  the expected track marker, ordinal and 320x240 size on every PNG, and rejected the adjacent ordinal on each.
- Fixture B, instants 0, 1, 2, 3, 4 s: gap, 1, 1, 2, endpoint excluded. Every second frame: 0, 2.
- Fixture A hold: 399 to 2399 ms stays ordinal 12; 2400 ms is ordinal 13; 2939 ms is 29; 2940 ms excluded.
- Peak decoded-cache use: 537,600 bytes per request (115,200 working + 115,200 kept + 307,200 RGBA).
- Rejections: wrong stream, wrong fingerprint, wrong size, ordinal -1 and count, pts off by one, neighbour
  pts, wrong time base, stale generation, leading gap, endpoint: all specific statuses and no PNG.
- Cancel at the second packet, then a fresh read on the same reader works; cancel then close leaves zero live objects.

## Observations and limits

- Matroska packet durations are not gap evidence: the fixtures carry a default 40 ms (A) and 1000 ms (B)
  duration on held pictures, so a picture stays current until the next distinct PTS. Reported as
  `short_durations` (informational).
- A tie-free fixture set cannot exercise real equal-PTS pictures; only the ordering rule is self-tested
  (`ties-selftest`, synthetic entries). A real tie case remains open.
- Only software H.264 8-bit was exercised. Open GOP, recovery-point-only keyframes, rotation/display matrix,
  anamorphic pixel aspect and HDR are not handled.
- Index construction reads the whole file once (packets only); large files need the production design to
  decide when to build it and whether to persist it.
