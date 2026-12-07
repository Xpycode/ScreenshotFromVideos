# Task 4.2: measured 3.2 player fixes (Atlas check)

December 7, 2026. Fresh Debug build (`build/dd-4.2`, ad hoc) opened only in the hidden Atlas helper with
`STILLS_TEST_OPEN_MOVIE` (Fixture B .mkv, then the oriented/colour .mkv; Command-O opens the next).
Timings come from `poll.py` (polls the "frame N" label, so each value has about 100-250 ms of Atlas
latency). Audio output was not heard; sound is not verified.

- Fixture B, 1x from picture 0: frame 1 seen at 700 ms, frame 2 at 2,711 ms, so the 1.0 s to 3.0 s hold lasted
  about 2,011 ms (before the fixes: ~455 ms).
- After a slider seek the picture stays on frame 1 (the marker picture, `B-after-seek.png`, counter "frame 1");
  pressing Play then reaches frame 2 about 2.1 s later (the seek lands on the picture's own PTS, 1.0 s).
- Rate change during play (L, 1x to 2x, sent after frame 1 appeared): frame 2 arrived 1,067 ms later, the 2 s hold
  at 2x (`poll.py L`: frame 1 at 687, L at 936, frame 2 at 2,003 ms).
- The app has no 0.5x control (L ladder is 1, 2, 4); 0.5x is covered by `run-mkv-playback-tests.sh` pacing gates.
- `oriented-colours-picture.png`: oriented/colour fixture, picture only. Flat patches show no dither pattern
  (the fixture has no gradient, so gradient dithering was not exercised).
- `old-options-pacing.txt`: the pacing case run with the old options (3 failures: 453 / 505 / 1005 ms).
