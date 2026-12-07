# Task 2.3: native playback behind PlaybackController (Atlas check)

**December 7, 2026.** The merged Wave 2 Debug build (`main` at `28d81a7`, `build/dd-wave2`) was opened in the hidden Atlas helper. The clip was a disposable 20 s, 640×360, 30 fps H.264 + AAC `testsrc2` MP4, handed to the picker through the Debug-only `STILLS_TEST_MOVIE` variable. The `testsrc2` picture burns in its own time and frame number, so every state below can be read from the pixels.

| Check | Result | Evidence |
|---|---|---|
| Load: player, strip and frame counter | Picture, inline controls, strip and "frame 0" appear | `loaded.png` |
| Click a cell | Seeks to frame 39. The picture's burn-in reads 00:00:01.300 / 39, and the outline, counter and timecode agree | `click-seek-frame39.png` |
| Right, Down, Left arrows | +1 cell (59→79), +1 row (79→217), −1 cell (217→197) | element text |
| Q | "0 captured" → "1 captured" | element text |
| L, then K | Plays from 79 to 173 and stops; the counter stays at 173 | element text |
| Copy (Command-C) | The helper's clipboard has a 640×360 PNG whose burn-in reads 00:00:05.767 / 173, matching the counter | `copy-frame173.png` |
| Command-click a cell (second run, after the fix below) | "0 captured" → "1 captured", and the playhead stays on frame 178 | element text |
| J, then K (second run) | Plays backwards from 178 and stops at 140 | element text, `reverse-then-pause-wave2.png` |
| Drag the inline scrubber (second run) | Moves to frame 500. The burn-in reads 00:00:16.667 / 500, and the counter and the strip outline follow | `scrub-frame500.png` |
| Scenes & Ranges: I at 39, two Right arrows, O | "Range 1 · Frames 39–79", with Mark First 39 at 00:01.300, Mark Last 79 at 00:02.633, and 41 files predicted | `range-39-79.png` |

**Command-click fix.** In the first run the helper's Command-click arrived as a plain click, because `ThumbnailCellView` read the global `NSEvent.modifierFlags`, which a posted event doesn't set. The cell now reads the click event's own modifiers, with the global state as the fallback. A Command-click from the mouse sees the same value either way. The second run (same build plus this change) queued the capture correctly.

**Existing behaviour, not a regression.** After J (reverse) and then K, the picture shows a later frame than the counter: 145 against 140 on the Wave 2 build. The pre-Wave-2 build (`e30c64b`, built and run the same way) showed 145 against 135 (`reverse-then-pause-baseline-corner.png`). AVPlayer's clock and the displayed frame disagree after reverse playback in 1.1 too. Q and Copy follow the clock, as before. This is logged in the TASKS inbox.

The first arrow keys after the opening click did nothing: they only brought the window forward. After a second click on the strip, keys behaved as listed.

Cleanup: the app was closed, the clip copies were rolled back and the helper's clipboard dump was deleted. Opening the clip by file once launched the helper's installed 1.1 copy by mistake; that instance was quit, and only the fresh and baseline builds were used.
