# Task 3.1: open, play, browse, Copy and Q for MKV in the app (Atlas evidence)

**December 7, 2026.** The fresh Debug build of branch `wave3/task-3.1` (`build/dd-3.1`, ad hoc,
arm64) was opened only in the hidden Atlas helper. Nothing ran on the person's desktop, and Copy was
read from the helper's own pasteboard.

## Setup

```bash
# Fixtures (ASCII names in the helper) and a pasteboard reader, copied with an environment plan:
#   Fixture A – VFR hold.mkv → sfv-3.1/clips/FixtureA.mkv, Fixture B – offset tracks.mp4 → FixtureB.mp4,
#   HEVC – unsupported.mkv → HEVC.mkv, Audio only – AAC.mkv → AudioOnly.mkv,
#   Corrupt – truncated header.mkv → CorruptHeader.mkv, Corrupt – truncated mid-stream.mkv → CorruptMid.mkv,
#   a text file → notes.txt, pbsave (saves the account's pasteboard image) → .local/bin/pbsave
atlas environment <manifest.toml> && atlas environment apply <planId>
atlas open "build/dd-3.1/Build/Products/Debug/Stills From Video.app" \
  --env STILLS_TEST_MOVIE=/Users/atlas/sfv-3.1/clips/FixtureA.mkv --env STILLS_TEST_OUTPUT=/Users/atlas/sfv-3.1/out \
  --env STILLS_TEST_PRESENTATION_HOLD=1 \
  --env "STILLS_TEST_OPEN_MOVIE=…/FixtureB.mp4|…/FixtureA.mkv|…/HEVC.mkv|…/AudioOnly.mkv|…/CorruptHeader.mkv|…/CorruptMid.mkv|…/FixtureA.mkv"
swiftc -O scripts/tests/MKVInAppAtlasJudge.swift -o judge
bash scripts/tests/MKVInAppTests-atlas.sh OUT 107877 build/mkv-fixtures/run-20261207-092436-1 ./judge   # exit 0, driver failures=0
```

The Debug-only inputs are inert in Release: `STILLS_TEST_OPEN_MOVIE` lists the files successive
Command-O presses open, `STILLS_TEST_PRESENTATION_HOLD` lets H hold the MKV picture so a seek stays
pending with the old picture on screen (the 2.2 harness's barrier), and `STILLS_TEST_DROP` routes a
file through the same rule a Finder drop uses (Atlas cannot drag files).

For every step the driver reads every text in the window through accessibility, takes a
full-resolution window screenshot, crops the player picture and reads its marker with the fixture's
`marker-verifier`, and judges the strip outline (`MKVInAppAtlasJudge outline`). Each fixture picture
has a white bar whose horizontal position changes from picture to picture, and a 4:3 thumbnail in a
16:9 cell keeps that position, so the outline agrees with the picture when the outlined cell's bar
sits where the picture's does and its neighbours' do not. Copy steps wait for the helper's pasteboard
`changeCount` to move, save the image, and the dumps were read with `marker-verifier` after
`atlas collect`. Results: [`steps.tsv`](steps.tsv), [`clipboard.tsv`](clipboard.tsv),
[`driver-output.txt`](driver-output.txt), [`driver.log`](driver.log).

## Fixture A (VFR, B-frames, a 2 s hold on #12, last picture #29), Manual mode, every-frame zoom

| Step | Picture marker | Counter / time | Outline | Clipboard | Shot |
|---|---|---|---|---|---|
| Home | #0 | frame 0 · 00:00.000 | matches | | [S01](screens/S01-home-first-picture.png) |
| Right Arrow ×12 | #12 | frame 12 · 00:00.400 | matches | **#12**, 320×240 ([C02](clipboard/C02-copy-12.png)) | [S02](screens/S02-right-x12-hold-picture.png) |
| Q | #12 | 1 captured; list "frame 12 · 00:00.400" | matches | | [S03](screens/S03-q-queues-12.png) |
| H (hold), Right Arrow: seek to #13 pending | **#12** (still) | frame 12 | matches | **#12** during the pending seek ([C04](clipboard/C04-copy-during-pending-seek.png)) | [S04](screens/S04-pending-seek-held.png) |
| H (release) | #13 | frame 13 · 00:02.400 | matches | #13 ([C05](clipboard/C05-copy-13.png)) | [S05](screens/S05-released-13.png) |
| Command-click the next cell (#14) | #13 (playhead stays) | 2 captured; list adds "frame 14 · 00:02.433" | matches; dots on #12 and #14 | | [S06](screens/S06-command-click-queues-14.png) |
| Bar: Step forward | #14 | frame 14 · 00:02.433 | matches | | [S07](screens/S07-bar-step-forward.png) |
| Bar: Step back | #13 | frame 13 | matches | | [S08](screens/S08-bar-step-back.png) |
| Bar: scrubber to 1.5 s (inside the hold) | #12 | frame 12 · 00:00.400 | matches | | [S09](screens/S09-bar-scrub-to-1.5s-held-12.png) |
| Bar: Play to the end | #29 | frame 29 · 00:02.900 | matches | #29 ([C10](clipboard/C10-copy-final-29.png)) | [S10](screens/S10-bar-play-to-end.png) |

Visible frame, outline, counter, transport readout and clipboard pixels agreed at every step,
including Copy while a seek was pending (the held picture #12, not the requested #13). Command-click
queued the clicked cell's own picture (#14, `00:02.433`) and left the playhead on #13.

## Alternating MKV and MP4, failures and drops

- **MKV → MP4 with work pending** ([S11](screens/S11-native-mp4-after-switch.png)): Space (MKV
  playing), Command-C and Command-O sent back to back. The native clip loaded with AVPlayerView's
  inline controls and no MKV bar, "0 captured" and a clean counter. Clicking its 1.33 s cell and
  Copy put B's picture on the clipboard (track 3, #1: [C11](clipboard/C11-copy-native-mp4.png),
  [S11b](screens/S11b-native-mp4-cell-1.33s.png)). The GUI cannot hold the MKV Copy until after the
  switch; whether it landed first is not observable here. The stale-result guards themselves are
  proven headlessly (`run-indexed-clip-view-model-tests.sh`: a late open, index, progress, player
  failure and Copy from the previous clip never touch the next one).
- **MP4 → MKV** ([S12](screens/S12-back-to-mkv-A.png)): fresh MKV state, picture #0, frame 0.
- **HEVC** ([S13](screens/S13-hevc-refused.png)): "Couldn’t open “HEVC.mkv”: Video encoded as HEVC isn't supported yet."
- **Audio only** ([S14](screens/S14-audio-only-refused.png)): "Couldn’t open “AudioOnly.mkv”: The file contains only audio."
- **Damaged header** ([S15](screens/S15-corrupt-header-refused.png)): "Couldn’t open “CorruptHeader.mkv”: The file can't be read: it isn't a readable Matroska file"
- **Cut short** ([S16](screens/S16-cut-short-opens-with-notice.png)): opens, the transport ends at
  00:00.840, and the right pane shows "Cut short: the file's data ends at 0.840 s, before its
  declared end at 2.000 s. Showing the 21 readable pictures."
- **The next clip opens** after each failure ([S17](screens/S17-next-clip-opens-A.png)): #0.
- **Dropped text file** (relaunch with `STILLS_TEST_DROP=…/notes.txt`,
  [S18](screens/S18-dropped-text-file-rejected.png)): "“notes.txt” isn’t a video file Stills From Video can open."
- **Dropped MKV** (relaunch with `STILLS_TEST_DROP=…/FixtureA.mkv`,
  [S19](screens/S19-mkv-via-drop-routing.png)): loads, picture #0.

## Not shown here

- First picture before the index finishes: a 30-picture fixture indexes in milliseconds. The order
  (player first, index later, strip rebuilt) is covered headlessly with a gated index.
- Paths with spaces and non-ASCII characters: Atlas copies take plain ASCII names. The fixtures'
  own folder (`Prüfung clips`, en dashes) is used by the reader and playback runners.
- A real Finder drop (Atlas cannot start a file drag); the drop's routing rule was exercised.
- Audio alignment, export and Scenes & Ranges for MKV (task 4.1; Scenes & Ranges says
  "Scenes & Ranges doesn’t support MKV files yet.").

## Cleanup

The app was closed (`atlas close`), the helper's output and pasteboard dumps were deleted, and
`atlas cleanup --apply` rolled back the environment plan (`state: complete`; the clips folder and
`pbsave` are gone). Another agent's windows (Magpie) and a pre-existing "Problem Report for Stills
From Video" window in the helper were left alone.
