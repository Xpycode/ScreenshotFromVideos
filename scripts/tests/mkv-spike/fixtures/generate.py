#!/usr/bin/env python3
"""Author the two direct-MKV fixtures and their native equivalents.

Usage: generate.py <run-dir>

Writes into <run-dir>:
  Prüfung clips/Fixture A – VFR hold.mkv   silent H.264, VFR, 2 s hold, B-frames
  Prüfung clips/Fixture A – VFR hold.mov   same bitstream and timing (native)
  Prüfung clips/Fixture B – offset tracks.mkv  AAC from 0, cover art, two H.264
                                           tracks; the second is default and
                                           shows pictures at 0.5, 1, 3 s, end 4 s
  Prüfung clips/Fixture B – offset tracks.mp4  same streams and timing (native)
  fixtures-work/intent.json                what was authored (consumed by manifest.py)

Each picture carries a block code (see paint()). The marker verifier decodes it
with its own constants and ImageIO; nothing here decodes video.
All authored times are whole milliseconds, so Matroska's 1 ms time base can
hold them exactly; manifest.py fails if any collapsed during muxing.
"""
import json
import os
import shutil
import subprocess
import sys

FFMPEG = os.environ.get("FFMPEG", "/opt/homebrew/bin/ffmpeg")
W, H = 320, 240
CELL, MARGIN_X, MARGIN_Y = 18, 16, 16          # 16 cells x 2 rows of 18 px
SYNC = [1, 0, 1, 1]

# Marker track IDs. Cover art gets its own ID so a player that shows it is caught.
TRACK_A, TRACK_B_ALT, TRACK_B_DEFAULT, TRACK_COVER = 1, 2, 3, 15

# Fixture A: 30 pictures in whole ms, mixed 17/33/34/50 ms steps, ordinal 12 held
# for 2000 ms, last picture (ordinal 29) displayed 40 ms (input frame rate 25).
A_TIMES = [0, 33, 67, 100, 117, 133, 167, 217, 267, 300, 333, 367, 400,
           2400, 2433, 2467, 2483, 2500, 2533, 2583, 2633, 2667, 2700, 2733,
           2767, 2800, 2817, 2833, 2867, 2900]
A_LAST_MS = 40
# Fixture B: the default track (second video) has pictures at 0.5, 1, 3 s, end 4 s.
# The non-default track has different timing so a wrong-track pick shows up in time too.
B_DEFAULT_TIMES = [500, 1000, 3000]
B_ALT_TIMES = [0, 1000, 2000, 3000]
B_LAST_MS = 1000
B_END_MS = 4000
AUDIO_RATE = 32000            # 125 AAC frames x 1024 samples = exactly 4.000 s
AAC_PRIMING = 1024
BEEPS_S = [0.5, 1.0, 3.0]     # 1 kHz, 100 ms, aligned to the default track's pictures

BACKGROUND = {TRACK_A: (60, 110, 60), TRACK_B_ALT: (40, 60, 160),
              TRACK_B_DEFAULT: (200, 110, 30), TRACK_COVER: (150, 40, 150)}

X264_A = "bframes=2:b-adapt=0:b-pyramid=none:keyint=12:min-keyint=12:scenecut=0:open-gop=0"
# B has no B-frames: with reordering, MP4 derives sample durations from DTS
# deltas and the 3-picture default track's display end becomes 3.0 s, not 4.0 s.
X264_B = "bframes=0:keyint=12:min-keyint=12:scenecut=0:open-gop=0"
BITEXACT = ["-fflags", "+bitexact", "-flags:v", "+bitexact", "-flags:a", "+bitexact",
            "-map_metadata", "-1", "-map_chapters", "-1"]


def code_bits(track, ordinal):
    assert 0 <= track < 16 and 0 <= ordinal < 256
    row0 = SYNC + [(track >> (3 - i)) & 1 for i in range(4)] + \
        [(ordinal >> (7 - i)) & 1 for i in range(8)]
    return row0, [1 - b for b in row0]


def paint(track, ordinal):
    """Return a W x H RGB frame: track-coloured background, a moving bar and the code.

    Code: two rows of 16 cells (18 px) from (16, 16). Row 0 = sync 1011, track
    (4 bits MSB first), ordinal (8 bits MSB first); row 1 = its complement.
    1 = white (255), 0 = black (0)."""
    bg = bytes(BACKGROUND[track])
    row = bytearray(bg * W)
    bar_x = 20 + (ordinal * 37) % (W - 40)
    bar_row = bytearray(row)
    bar_row[3 * bar_x:3 * (bar_x + 16)] = b"\xe6" * 48
    frame = bytearray()
    rows = code_bits(track, ordinal)
    for y in range(H):
        if MARGIN_Y <= y < MARGIN_Y + 2 * CELL:
            bits = rows[(y - MARGIN_Y) // CELL]
            line = bytearray(row)
            for i, bit in enumerate(bits):
                x0 = MARGIN_X + i * CELL
                line[3 * x0:3 * (x0 + CELL)] = (b"\xff" if bit else b"\x00") * (3 * CELL)
            frame += line
        elif y >= 80:
            frame += bar_row
        else:
            frame += row
    return bytes(frame)


def write_ppm(path, pixels):
    with open(path, "wb") as f:
        f.write(b"P6\n%d %d\n255\n" % (W, H))
        f.write(pixels)


def run(cmd):
    print("+ " + " ".join(cmd), flush=True)
    subprocess.run(cmd, check=True, stdin=subprocess.DEVNULL,
                   stdout=subprocess.DEVNULL, stderr=subprocess.PIPE)


def encode_track(work, name, track, times, last_ms, x264):
    """Paint and encode one H.264 track with exact ms PTS via setpts on a 1/1000 base."""
    frames = os.path.join(work, name)
    os.makedirs(frames)
    for ordinal in range(len(times)):
        write_ppm(os.path.join(frames, "%04d.ppm" % ordinal), paint(track, ordinal))
    expr = str(times[-1])
    for n in range(len(times) - 2, -1, -1):
        expr = "if(eq(N,%d),%d,%s)" % (n, times[n], expr)
    out = os.path.join(work, name + ".mkv")
    # Input frame rate sets every frame's duration; only the last one is not
    # superseded by the next PTS, so it defines the display end.
    run([FFMPEG, "-nostdin", "-y", "-hide_banner", "-loglevel", "error",
         "-framerate", "%d/%d" % (1000, last_ms), "-start_number", "0",
         "-i", os.path.join(frames, "%04d.ppm"),
         "-vf", "settb=1/1000,setpts='%s'" % expr, "-fps_mode", "passthrough",
         "-enc_time_base:v", "1:1000",  # else libx264 uses 1/framerate and PTS collapse
         "-c:v", "libx264", "-profile:v", "high", "-pix_fmt", "yuv420p", "-crf", "14",
         "-preset", "medium", "-threads", "1", "-x264-params", x264,
         "-color_range", "tv", "-colorspace", "bt709", "-color_primaries", "bt709",
         "-color_trc", "bt709", *BITEXACT, out])
    return out


def main():
    run_dir = os.path.abspath(sys.argv[1])
    work = os.path.join(run_dir, "fixtures-work")
    clips = os.path.join(run_dir, "Prüfung clips")
    for d in (work, clips):
        if os.path.isdir(d):
            shutil.rmtree(d)
        os.makedirs(d)

    a_track = encode_track(work, "trackA", TRACK_A, A_TIMES, A_LAST_MS, X264_A)
    b_alt = encode_track(work, "trackB-alt", TRACK_B_ALT, B_ALT_TIMES, B_LAST_MS, X264_B)
    b_def = encode_track(work, "trackB-default", TRACK_B_DEFAULT, B_DEFAULT_TIMES, B_LAST_MS, X264_B)

    cover_ppm = os.path.join(work, "cover.ppm")
    write_ppm(cover_ppm, paint(TRACK_COVER, 0))
    cover = os.path.join(work, "cover.jpg")
    run([FFMPEG, "-nostdin", "-y", "-hide_banner", "-loglevel", "error", "-i", cover_ppm,
         "-frames:v", "1", "-c:v", "mjpeg", "-q:v", "2", "-pix_fmt", "yuvj444p", *BITEXACT, cover])

    # Audio: beeps placed 1024 samples early so they sound at BEEPS_S when the
    # AAC priming is played (ADTS carries no skip information). ADTS keeps the
    # first packet at PTS 0, so no stream is shifted by negative-timestamp avoidance.
    shift = AAC_PRIMING / AUDIO_RATE
    cond = "+".join("between(t,%.6f,%.6f)" % (b - shift, b - shift + 0.1) for b in BEEPS_S)
    source_samples = B_END_MS * AUDIO_RATE // 1000 - AAC_PRIMING
    audio = os.path.join(work, "audio.aac")
    run([FFMPEG, "-nostdin", "-y", "-hide_banner", "-loglevel", "error", "-f", "lavfi",
         "-i", "aevalsrc='0.5*sin(2*PI*1000*t)*gt(%s,0)':s=%d:c=mono:n=1024" % (cond, AUDIO_RATE),
         "-af", "atrim=end_sample=%d" % source_samples, "-c:a", "aac", "-b:a", "96k",
         *BITEXACT, "-f", "adts", audio])

    base = [FFMPEG, "-nostdin", "-y", "-hide_banner", "-loglevel", "error", "-copyts"]
    a_mkv = os.path.join(clips, "Fixture A – VFR hold.mkv")
    a_mov = os.path.join(clips, "Fixture A – VFR hold.mov")
    run(base + ["-i", a_track, "-map", "0:v", "-c", "copy", "-default_mode", "passthrough",
                "-disposition:v:0", "default", *BITEXACT, a_mkv])
    run(base + ["-i", a_track, "-map", "0:v", "-c", "copy", "-video_track_timescale", "1000",
                "-disposition:v:0", "default", *BITEXACT, a_mov])

    b_mkv = os.path.join(clips, "Fixture B – offset tracks.mkv")
    b_mp4 = os.path.join(clips, "Fixture B – offset tracks.mp4")
    b_inputs = ["-i", b_alt, "-i", b_def, "-i", audio]
    b_flags = ["-disposition:v:0", "0", "-disposition:v:1", "default", "-disposition:a:0", "default",
               "-metadata:s:v:0", "title=B alternate (marker track 2)",
               "-metadata:s:v:1", "title=B default (marker track 3)"]
    run(base + b_inputs + ["-map", "0:v", "-map", "1:v", "-map", "2:a", "-c", "copy",
                           "-attach", cover, "-metadata:s:t:0", "mimetype=image/jpeg",
                           "-metadata:s:t:0", "filename=cover.jpg",
                           "-default_mode", "passthrough", *b_flags, *BITEXACT, b_mkv])
    run(base + b_inputs + ["-i", cover, "-map", "0:v", "-map", "1:v", "-map", "2:a", "-map", "3:v",
                           "-c", "copy", "-video_track_timescale", "1000", *b_flags,
                           "-disposition:v:2", "attached_pic", *BITEXACT, b_mp4])

    def track(marker, times, last_ms, role):
        return {"marker_track": marker, "role": role, "pts_ms": times,
                "display_end_ms": times[-1] + last_ms,
                "ordinals": list(range(len(times)))}

    rel = lambda p: os.path.relpath(p, run_dir)
    intent = {
        "time_base_ms": "1/1000",
        "dimensions": [W, H],
        "marker_layout": {"cell_px": CELL, "origin_px": [MARGIN_X, MARGIN_Y], "cells_per_row": 16,
                          "rows": "row0 = sync 1011 + track(4, MSB first) + ordinal(8, MSB first); row1 = complement",
                          "white_bit": 1},
        "fixtures": [
            {"id": "A", "description": "Silent H.264 8-bit VFR with a 2 s hold, B-frame reordering, known last frame",
             "files": {"mkv": rel(a_mkv), "native": rel(a_mov)},
             "video": [track(TRACK_A, A_TIMES, A_LAST_MS, "default")],
             "audio": None, "cover_art": None, "expect_reordering": True,
             "end_ms": A_TIMES[-1] + A_LAST_MS},
            {"id": "B", "description": "AAC from 0, cover art, two H.264 tracks; second is default and offset",
             "files": {"mkv": rel(b_mkv), "native": rel(b_mp4)},
             "video": [track(TRACK_B_ALT, B_ALT_TIMES, B_LAST_MS, "alternate"),
                       track(TRACK_B_DEFAULT, B_DEFAULT_TIMES, B_LAST_MS, "default")],
             "audio": {"codec": "aac", "sample_rate": AUDIO_RATE, "start_ms": 0, "end_ms": B_END_MS,
                       "beeps_s": BEEPS_S, "beep_hz": 1000, "beep_ms": 100,
                       "note": "beeps authored 1024 samples early so they sound at beeps_s when "
                               "the AAC priming frame is played (no skip info in ADTS/MKV)"},
             "cover_art": {"marker_track": TRACK_COVER, "marker_ordinal": 0, "mimetype": "image/jpeg",
                           "filename": "cover.jpg"},
             "expect_reordering": False, "end_ms": B_END_MS},
        ],
    }
    with open(os.path.join(work, "intent.json"), "w") as f:
        json.dump(intent, f, indent=2, ensure_ascii=False)
    print("generated fixtures in %s" % clips)


if __name__ == "__main__":
    try:
        main()
    except subprocess.CalledProcessError as e:
        sys.stderr.write((e.stderr or b"").decode(errors="replace"))
        sys.stderr.write("FAIL generator command exited %d\n" % e.returncode)
        sys.exit(1)
