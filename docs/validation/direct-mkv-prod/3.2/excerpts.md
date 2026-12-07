# Excerpts (task 3.2). Full logs: build/lat/final/ in the task-3.2 worktree (git-ignored).

## 1. Experiment adapter, one seek (spike/as-recorded-1.trace.tsv): ms since the seek call
    0.00  measure-seek.begin  S-A target_ms=2400
    0.10  adapter  command seek 2.400000 absolute+exact -> success
    0.43  adapter  event seek #2
  204.49  get_property  pause dur_us=203410
  204.53  get_property  seeking dur_us=3
  204.54  get_property  core-idle dur_us=5
  204.55  get_property  time-pos dur_us=6
  204.58  get_property  estimated-frame-number dur_us=19
  204.60  get_property  frame-drop-count dur_us=2
  204.61  render.begin  -
  206.07  render.end  rc=0 dur_us=1459
  206.38  get_property  pause dur_us=4
  206.39  get_property  seeking dur_us=2

## 2. Same run, libmpv log (spike/as-recorded-1.mpv.log, last session = seeks on B)
[   5.145][v][vo/libmpv] mpv_render_context_render() not being called or stuck.
[   5.145][v][cplayer] first video frame after restart shown
[   5.145][v][cplayer] playback restart complete @ 0.500000, audio=eof, video=playing (paused)
[   5.423][d][cplayer] Run command: seek, flags=64, args=[target="1.000000", flags="absolute+exact", legacy="unused"]
[   5.629][v][vo/libmpv] mpv_render_context_render() not being called or stuck.
[   5.629][v][cplayer] first video frame after restart shown
[   5.629][v][cplayer] playback restart complete @ 1.000000, audio=eof, video=playing (paused)
[   5.892][d][cplayer] Run command: seek, flags=64, args=[target="3.000000", flags="absolute+exact", legacy="unused"]
[   6.114][v][vo/libmpv] mpv_render_context_render() not being called or stuck.
[   6.114][v][cplayer] first video frame after restart shown
[   6.114][v][cplayer] playback restart complete @ 3.000000, audio=eof, video=playing (paused)
[   6.369][d][cplayer] Run command: seek, flags=64, args=[target="0.500000", flags="absolute+exact", legacy="unused"]
[   6.575][v][vo/libmpv] mpv_render_context_render() not being called or stuck.
[   6.575][v][cplayer] first video frame after restart shown
[   6.575][v][cplayer] playback restart complete @ 0.500000, audio=eof, video=playing (paused)

## 3. Same loop with video-latency-hacks=yes (libmpv skips vo_wait_frame): spike/video-latency-hacks-1.out
first-picture	M-A-1	open_call_ms=63.99	first_picture_ms=91.24
first-picture	M-A-2	open_call_ms=14.14	first_picture_ms=39.92
first-picture	M-A-3	open_call_ms=11.10	first_picture_ms=37.35
first-picture	M-B-1	open_call_ms=13.23	first_picture_ms=42.04
seek	S-A	target_ms=400	seek_to_new_picture_ms=2.53	flags=FILLED|PICTURE|PTS	vo_drops=0
seek	S-A	target_ms=2400	seek_to_new_picture_ms=2.80	flags=FILLED|PICTURE|PTS	vo_drops=0
seek	S-A	target_ms=2900	seek_to_new_picture_ms=3.07	flags=FILLED|PICTURE|PTS	vo_drops=0
seek	S-A	target_ms=0	seek_to_new_picture_ms=3.60	flags=FILLED|PICTURE|PTS	vo_drops=0
seek	S-A	target_ms=2433	seek_to_new_picture_ms=2.53	flags=FILLED|PICTURE|PTS	vo_drops=0
seek	S-A	target_ms=400	seek_to_new_picture_ms=2.15	flags=FILLED|PICTURE|PTS	vo_drops=0
seek	S-A	target_ms=2900	seek_to_new_picture_ms=2.51	flags=FILLED|PICTURE|PTS	vo_drops=0
seek	S-B	target_ms=1000	seek_to_new_picture_ms=3.00	flags=FILLED|PICTURE|PTS	vo_drops=0
seek	S-B	target_ms=3000	seek_to_new_picture_ms=3.00	flags=FILLED|PICTURE|PTS	vo_drops=0
seek	S-B	target_ms=500	seek_to_new_picture_ms=2.43	flags=FILLED|PICTURE|PTS	vo_drops=0
OK

## 4. App controller, fixture B at 1x with audio (raw/mpvlog/trace-pacing-1-pace-B-1.0x.log)
[   0.149][v][cplayer] starting audio playback
[   0.149][v][cplayer] playback restart complete @ 0.500000, audio=playing, video=playing (paused)
[   0.458][d][cplayer] Run command: seek, flags=64, args=[target="0.504900", flags="absolute+exact", legacy="unused"]
[   0.467][v][cplayer] delaying audio start 0.512000 vs. 0.500000, diff=0.012000
[   0.467][v][cplayer] playback restart complete @ 0.500000, audio=ready, video=playing (paused)
[   0.620][v][cplayer] Set property: pause=false -> 1
[   1.071][v][cplayer] starting audio playback
[   1.526][w][cplayer] Audio/Video desynchronisation detected! Possible reasons include too slow
[   4.925][v][cplayer] Set property: pause=true -> 1

## 5. Same with initial-audio-sync=no (raw/mpvlog/trace-initial-audio-sync-no-pacing-1-pace-B-1.0x.log)
[   0.168][v][cplayer] starting audio playback
[   0.168][v][cplayer] playback restart complete @ 0.500000, audio=playing, video=playing (paused)
[   0.476][d][cplayer] Run command: seek, flags=64, args=[target="0.504900", flags="absolute+exact", legacy="unused"]
[   0.485][v][cplayer] starting audio playback
[   0.485][v][cplayer] playback restart complete @ 0.500000, audio=playing, video=playing (paused)
[   0.640][v][cplayer] Set property: pause=false -> 1
[   5.192][v][cplayer] Set property: pause=true -> 1

## 6. Polled audio clock, B at 1x (raw/events-trace-pacing-1.tsv), ms since play (sampled)
     0.3  poll time-pos=0.5000 audio-pts=na
    37.7  poll time-pos=0.5000 audio-pts=na
    75.6  poll time-pos=0.5000 audio-pts=na
   113.5  poll time-pos=0.5000 audio-pts=na
   151.4  poll time-pos=0.5000 audio-pts=na
   187.4  poll time-pos=0.5000 audio-pts=na
   225.2  poll time-pos=0.5000 audio-pts=na
   262.4  poll time-pos=0.5000 audio-pts=na
   299.5  poll time-pos=0.5000 audio-pts=na
   337.3  poll time-pos=0.5000 audio-pts=na
   375.1  poll time-pos=0.5000 audio-pts=na
   412.9  poll time-pos=0.5000 audio-pts=na
   444.3  poll time-pos=0.5000 audio-pts=na
   450.6  poll time-pos=0.5000 audio-pts=na
   456.9  poll time-pos=1.0000 audio-pts=0.5173
   463.2  poll time-pos=1.0000 audio-pts=0.5236
   469.5  poll time-pos=1.0000 audio-pts=0.5299
   475.8  poll time-pos=1.0000 audio-pts=0.5362
   488.4  poll time-pos=1.0000 audio-pts=0.5488
   501.8  PICTURE tagpts=1.0
   518.6  poll time-pos=1.0000 audio-pts=0.5790
   556.1  poll time-pos=1.0000 audio-pts=0.6165
   593.9  poll time-pos=1.0000 audio-pts=0.6543
   631.8  poll time-pos=1.0000 audio-pts=0.6922
   668.9  poll time-pos=1.0000 audio-pts=0.7293
   706.7  poll time-pos=1.0000 audio-pts=0.7671
   744.5  poll time-pos=1.0000 audio-pts=0.8049
   782.0  poll time-pos=1.0000 audio-pts=0.8423
   819.8  poll time-pos=1.0000 audio-pts=0.8802
   857.6  poll time-pos=1.0000 audio-pts=0.9180
   895.4  poll time-pos=1.0000 audio-pts=0.9558
   932.1  poll time-pos=0.9663 audio-pts=0.9925
   956.7  PICTURE tagpts=3.0
   963.3  poll time-pos=1.0174 audio-pts=1.0237
  1001.1  poll time-pos=1.0556 audio-pts=1.0615
  1038.8  poll time-pos=1.0556 audio-pts=1.0992
  1076.6  poll time-pos=1.1107 audio-pts=1.1370

## 7. Cold open, libmpv log (raw/mpvlog/trace-latency-1-open0-A.log)
[   0.024][d][cplayer] Run command: loadfile, flags=64, args=[url="/Users/sim/ProgrammingProjects/1-macOS/ScreenshotFromVideos/build/mkv-fix
[   0.026][v][vd] Opening decoder h264
[   0.027][v][vd] Requesting pixfmt 'videotoolbox_vld' from decoder.
[   0.103][d][ffmpeg/video] h264: Reinit context to 320x240, pix_fmt: videotoolbox_vld
[   0.127][v][vd] Selected decoder: h264 - H.264 / AVC / MPEG-4 AVC / MPEG-4 part 10
[   0.127][d][ffmpeg/video] h264: Reinit context to 320x240, pix_fmt: videotoolbox_vld
[   0.139][i][vd] Using hardware decoding (videotoolbox-copy).
[   0.142][i][cplayer] VO: [libmpv] 320x240 nv12
[   0.149][v][libmpv_render] Dither to 8.
[   0.170][v][cplayer] first video frame after restart shown
