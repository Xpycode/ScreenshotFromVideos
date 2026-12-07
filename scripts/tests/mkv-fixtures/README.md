# Production MKV fixtures (plan task 1.3)

Authoring, manifest and an independent pixel verifier for the direct-MKV work.
Started from the frozen spike tools in `scripts/tests/mkv-spike/fixtures/` (copied, not imported).

```bash
run="$PWD/build/mkv-fixtures/run-$(date +%Y%m%d-%H%M%S)"
bash scripts/tests/mkv-fixtures/check.sh "$run"
```

`check.sh` builds the tools into `$run/bin/` and generates the fixtures into `$run/Prüfung clips/`. It probes and decodes every container, checks the result against the authored intent and runs the verifier on the positive and negative controls. Then it regenerates everything into `$run/rerun/` and requires byte-identical SHA-256 values. It needs Homebrew `ffmpeg`/`ffprobe` (with libx264 and libx265), Homebrew `cwebp`, `python3`, `swiftc` and `/usr/bin/sips`. It uses no GUI, network or pasteboard.

## Fixtures

| ID | File | What it is | `expected_open` |
|---|---|---|---|
| A | `Fixture A – VFR hold.mkv` (+ `.mov`) | 30 VFR pictures, 2 s hold on ordinal 12, B-frames, last ordinal 29 ends at 2940 ms | ok |
| B | `Fixture B – offset tracks.mkv` (+ `.mp4`) | Alternate track (0/1/2/3 s), **default** second track (0.5/1/3 s, end 4 s), JPEG cover-art attachment, AAC with beeps at 0.5/1/3 s | ok |
| F28 | `28 frames – 1 fps.mkv` | 28 pictures at 1 fps, end 28 s | ok |
| CUT20 | `20 frames – cut at 10.mkv` | 20 pictures at 25 fps, dark-to-bright hard cut at ordinal 10, no moving bar | ok |
| ORIENTED | `Oriented – rotated 90, colour patches.mkv` | Coded 240×320 with a 90° display rotation (Matroska Projection), shown 320×240, plus 8 colour patches | ok |
| SILENT | `Silent – 25 fps.mkv` | 50 pictures at 25 fps with B-frames, no audio stream | ok |
| EQPTS | `Equal PTS – ordinals 4 and 5.mkv` | 8 distinct pictures; ordinals 4 and 5 share PTS 160 ms | ok |
| HEVC | `HEVC – unsupported.mkv` | HEVC Main 8-bit, 10 pictures | unsupported_codec |
| AUDIO_ONLY | `Audio only – AAC.mkv` | 4 s AAC, no video | audio_only |
| CORRUPT_HEADER | `Corrupt – truncated header.mkv` | SILENT cut 24 bytes into its Tracks element; ffprobe can't open it | corrupt |
| CORRUPT_MID | `Corrupt – truncated mid-stream.mkv` | SILENT cut at half its size; it opens, but only 21 of 50 pictures decode | corrupt_or_partial |

All video except HEVC is H.264 High, 8-bit 4:2:0, tagged BT.709 video range. Every track, packet and timestamp uses a 1/1000 time base.

## Manifest (`manifest.json`, `manifests/<ID>.json`, schema `mkv-fixtures/1`)

Each fixture entry has `id`, `description`, `codec`, `end_ms`, `expected_open`, `intended` (the authored intent, including `expectations`, `orientation`, `colour.patches` and `truncation`) and `containers.mkv`. A and B also have `containers.native`. Each container lists `path`, `absolute_path`, `sha256`, `size_bytes`, `selected_video_index`, `selected_samples`, `cover_art`, `audio` and `video_tracks[]`. Each track gives its `index`, `codec`/`profile`/`pix_fmt`, `time_base`, `pts[]` (integers), `ordinals[]`, `keyframe_ordinals[]`, `first_pts`/`leading_gap_ms` (from packet PTS), `display_end_pts`/`_ms`, `coded_size`, `sample_aspect_ratio`, `rotation_deg_ccw`, `display_size`, `colour`, `disposition`, `marker_track`, `reordering` and `pictures[]`. Each picture gives its `ordinal`, `pts`, `display_end_pts` (the next *distinct* PTS), `decode_index`, `keyframe`, `shares_pts_with_ordinals`, `expected_marker` and `decoded_png`. Corrupt containers record what `ffprobe` did instead. EQPTS also has an `equal_pts` record.

## Verifier (`bin/marker-verifier`)

It reads files only: PNG, JPEG, HEIC, WebP, TIFF and pasteboard dumps (raw `public.tiff`/`public.png` bytes saved to any or no extension). ImageIO renders each one into sRGB, and the verifier samples positions relative to the 320×240 reference, so a uniformly scaled image still reads. Crop screenshots to the picture first. A sideways or upside-down picture fails the aspect or sync check.

```
marker-verifier read <image>...
marker-verifier expect|reject <marker.tsv>                # path track ordinal width height label
marker-verifier patches-expect|patches-reject <patch.tsv> # path label name x y w h r g b tolerance
```

`bin/pasteboard-dump <in> <out>` writes `NSImage(cgImage:size:.zero).tiffRepresentation`. Those are the bytes the app's Copy offers as `public.tiff`, so pasteboard reads can be tested without touching a pasteboard.

The negative controls must be rejected. They cover the wrong track (B alternate vs default, including a pasteboard dump), adjacent frames (A 13/12 and 28/29, B 2/1, 28-frame 26/27, cut 9/10, a JPEG offered as the next ordinal), the equal-PTS neighbour (PNG and HEIC), cover art, a 2× scaled image where full size is required, blank grey, solid black, a damaged complement row, the oriented picture without rotation, and the oriented picture turned 180°. The colour controls that must fail are red and blue swapped, video range left unexpanded, a BT.601-matrix decode, the picture without rotation, and blank grey.

## Colour tolerance

Patches are measured in display pixels of the upright picture, as the per-channel sRGB mean of the rectangle inset by 10 px. Black and 100% white must be within ±10, because colour management can't move them and a range mix-up moves them by 16–21. The grey and 75% patches must be within ±16. A BT.709-transfer→sRGB conversion moves mid-tones: ffmpeg's decoded PNG is tagged BT.709 (cICP), so ImageIO shows grey 128 as 121 (Δ7) and the 75% patches as Δ4–5. The untagged WebP controls read Δ≤2, and a BT.601-matrix decode reads Δ20–30.

## Equal PTS

**Reproduced.** libx264 encoded the 8 pictures at distinct times without B-frames. The `setts` bitstream filter then gave packet 5 the PTS/DTS of packet 4. The Matroska muxer accepts equal timestamps because it's `AVFMT_TS_NONSTRICT`. The finished file has two blocks at 160 ms, ffmpeg decodes two pictures at 160, and the verifier reads them as ordinals 4 and 5. `manifest.fixtures[EQPTS].equal_pts` records the command and the evidence, plus `outcome` and `reason` if a future toolchain stops reproducing it. If that happens, `check.sh` fails rather than passing silently.

## Lessons carried over from the spike

- Encoders run with `-enc_time_base 1:1000` and muxers with `-copyts`, so millisecond PTS never collapse.
- Leading gaps come from packet PTS. ffprobe's stream start isn't used.
- AAC priming is unsignalled, so B's beeps are authored 1024 samples (32 ms) early.
- The verifier assumes the picture has been cropped out of any screenshot.

## Notes

- RGB→YUV uses the BT.709 matrix explicitly. ffmpeg defaults to BT.601, and the spike's frames were tagged 709 without being converted that way. `setparams` tags the frames themselves, because otherwise the encoder dropped the primaries and transfer tags.
- On rotation, ffmpeg's display matrix reads 90° counterclockwise, and the coded picture is the display picture turned 90° clockwise. Task 2.2 should confirm that libmpv's own Matroska demuxer applies the Projection pose roll the same way.
- The app's `SceneScan` criteria were simulated ad hoc on CUT20's decoded pixels: exactly one cut at ordinal 10 (mean Δ133, share 0.90). Every other step stays below mean 8 and share 0.05. This check isn't part of `check.sh`.
