#!/usr/bin/env python3
"""Author the production direct-MKV fixture set (plan task 1.3).

Usage: generate.py <run-dir>

Writes <run-dir>/Prüfung clips/ (the folder name deliberately has a space and
non-ASCII text) and <run-dir>/fixtures-work/intent.json, which records what was
authored and is consumed by manifest.py. Nothing here decodes video or reads
pixels; the separate marker verifier does that.

Started from scripts/tests/mkv-spike/fixtures/generate.py (copied, not imported;
the spike folder is frozen). Fixtures A and B keep the spike's timing exactly.

Every picture carries a block code (see paint()). All authored times are whole
milliseconds and every encoder and muxer runs on a 1/1000 time base, so
Matroska's 1 ms clock holds them exactly; manifest.py fails if any collapsed.
Output is bit-for-bit reproducible: single-threaded encoders, +bitexact,
no global metadata, no creation time, fixed attachment names.
"""
import json
import os
import shutil
import subprocess
import sys

FFMPEG = os.environ.get("FFMPEG", "/opt/homebrew/bin/ffmpeg")
W, H = 320, 240                       # display size of every video fixture
CELL, MARGIN_X, MARGIN_Y = 18, 16, 16  # marker: 16 cells x 2 rows of 18 px
SYNC = [1, 0, 1, 1]

# Marker track IDs (4 bits). Each fixture has its own, so a picture from the
# wrong fixture or track can never pass as the expected one.
TRACK = {"A": 1, "B_ALT": 2, "B_DEFAULT": 3, "F28": 4, "CUT20": 5, "ORIENTED": 6,
         "SILENT": 7, "HEVC": 9, "EQPTS": 10, "COVER": 15}
BACKGROUND = {1: (60, 110, 60), 2: (40, 60, 160), 3: (200, 110, 30), 4: (90, 60, 120),
              6: (96, 96, 96), 7: (70, 100, 130), 9: (120, 90, 50), 10: (50, 120, 120),
              15: (150, 40, 150)}
CUT_BACKGROUND = ((40, 45, 70), (215, 200, 120))   # before / from the cut

# Fixture A (spike timing): 30 pictures, mixed 17/33/34/50 ms steps, ordinal 12
# held for 2000 ms, last picture (29) displayed 40 ms.
A_TIMES = [0, 33, 67, 100, 117, 133, 167, 217, 267, 300, 333, 367, 400,
           2400, 2433, 2467, 2483, 2500, 2533, 2583, 2633, 2667, 2700, 2733,
           2767, 2800, 2817, 2833, 2867, 2900]
A_LAST_MS = 40
# Fixture B (spike timing): default (second) track has pictures at 0.5, 1, 3 s
# and ends at 4 s; the alternate track's different timing exposes a wrong pick.
B_DEFAULT_TIMES = [500, 1000, 3000]
B_ALT_TIMES = [0, 1000, 2000, 3000]
B_LAST_MS = 1000
B_END_MS = 4000
AUDIO_RATE = 32000            # 125 AAC frames x 1024 samples = exactly 4.000 s
AAC_PRIMING = 1024
BEEPS_S = [0.5, 1.0, 3.0]     # 1 kHz, 100 ms, on the default track's pictures

F28_TIMES = [1000 * n for n in range(28)]          # 1 fps, end 28 s
CUT20_TIMES = [40 * n for n in range(20)]          # 25 fps, cut at ordinal 10, end 800 ms
CUT_AT = 10
ORIENTED_TIMES = [100 * n for n in range(10)]      # 10 fps, end 1000 ms
SILENT_TIMES = [40 * n for n in range(50)]         # 25 fps, end 2000 ms
HEVC_TIMES = [40 * n for n in range(10)]
# Equal PTS: authored at 0..280 ms, then the muxer is given ordinal 5 at
# ordinal 4's timestamp and everything after it shifted back one step.
EQ_ENCODED_TIMES = [40 * n for n in range(8)]
EQ_PTS = [0, 40, 80, 120, 160, 160, 200, 240]
EQ_ORDINALS = [4, 5]
ORIENTED_ROTATION = 90        # display-matrix rotation (ffmpeg convention, degrees counterclockwise)

# Colour patches of the oriented fixture, in display pixels of the 320x240
# picture: (name, rgb, x, y, w, h, tolerance). The verifier averages the inner
# rectangle (inset INSET px) and compares each sRGB channel with the authored
# value. Black and 100% white are pinned tightly (colour management cannot move
# them; a video/full range mix-up moves them by 16-20). The 75% patches and grey
# allow for a BT.709 transfer to sRGB conversion, which moves mid-tones by up to ~12.
PATCH_W, PATCH_H, INSET = 60, 56, 10
PATCHES = []
for i, (name, rgb, tol) in enumerate([
        ("white100", (255, 255, 255), 10), ("black", (0, 0, 0), 10),
        ("grey50", (128, 128, 128), 16), ("red75", (191, 0, 0), 16),
        ("green75", (0, 191, 0), 16), ("blue75", (0, 0, 191), 16),
        ("yellow75", (191, 191, 0), 16), ("cyan75", (0, 191, 191), 16)]):
    PATCHES.append({"name": name, "rgb": list(rgb), "x": 16 + (i % 4) * 76, "y": 84 + (i // 4) * 76,
                    "w": PATCH_W, "h": PATCH_H, "tolerance": tol})

X264_A = "bframes=2:b-adapt=0:b-pyramid=none:keyint=12:min-keyint=12:scenecut=0:open-gop=0"
# No B-frames in B: MP4 derives sample durations from DTS deltas, and with
# reordering the 3-picture default track's display end would become 3.0 s.
X264_B = "bframes=0:keyint=12:min-keyint=12:scenecut=0:open-gop=0"
X264_PLAIN = "bframes=0:keyint=10:min-keyint=10:scenecut=0:open-gop=0"
X264_SILENT = "bframes=3:b-adapt=0:keyint=25:min-keyint=25:scenecut=0:open-gop=0"
X265 = ("pools=none:frame-threads=1:wpp=0:info=0:log-level=error:"
        "bframes=0:keyint=10:min-keyint=10:scenecut=0:open-gop=0")
BITEXACT = ["-fflags", "+bitexact", "-flags:v", "+bitexact", "-flags:a", "+bitexact",
            "-map_metadata", "-1", "-map_chapters", "-1"]
BASE = [FFMPEG, "-nostdin", "-y", "-hide_banner", "-loglevel", "error"]
# Convert painted sRGB with the BT.709 matrix into video range, matching the
# tags written below (ffmpeg's default RGB->YUV matrix would be BT.601).
# setparams tags the frames themselves; the encoder options alone were
# overridden by the (unspecified) frame primaries and transfer.
TO_YUV = ("scale=out_color_matrix=bt709:out_range=tv,format=yuv420p,"
          "setparams=range=tv:colorspace=bt709:color_primaries=bt709:color_trc=bt709")
COLOUR_TAGS = ["-color_range", "tv", "-colorspace", "bt709", "-color_primaries", "bt709",
               "-color_trc", "bt709"]


def code_bits(track, ordinal):
    assert 0 <= track < 16 and 0 <= ordinal < 256
    row0 = SYNC + [(track >> (3 - i)) & 1 for i in range(4)] + \
        [(ordinal >> (7 - i)) & 1 for i in range(8)]
    return row0, [1 - b for b in row0]


def paint(track, ordinal, background=None, bar=True, patches=()):
    """Return a W x H RGB display picture: background, optional moving bar,
    optional colour patches, and the code.

    Code: two rows of 16 cells (18 px) from (16, 16). Row 0 = sync 1011, track
    (4 bits MSB first), ordinal (8 bits MSB first); row 1 = its complement.
    1 = white (255), 0 = black (0)."""
    bg = bytes(background or BACKGROUND[track])
    row = bytearray(bg * W)
    body = bytearray(row)
    if bar:
        bar_x = 20 + (ordinal * 37) % (W - 40)
        body[3 * bar_x:3 * (bar_x + 16)] = b"\xe6" * 48
    frame = bytearray()
    rows = code_bits(track, ordinal)
    for y in range(H):
        if MARGIN_Y <= y < MARGIN_Y + 2 * CELL:
            bits = rows[(y - MARGIN_Y) // CELL]
            line = bytearray(row)
            for i, bit in enumerate(bits):
                x0 = MARGIN_X + i * CELL
                line[3 * x0:3 * (x0 + CELL)] = (b"\xff" if bit else b"\x00") * (3 * CELL)
        elif y >= 80:
            line = bytearray(body)
        else:
            line = bytearray(row)
        for p in patches:
            if p["y"] <= y < p["y"] + p["h"]:
                line[3 * p["x"]:3 * (p["x"] + p["w"])] = bytes(p["rgb"]) * p["w"]
        frame += line
    return bytes(frame)


def write_ppm(path, pixels):
    with open(path, "wb") as f:
        f.write(b"P6\n%d %d\n255\n" % (W, H))
        f.write(pixels)


def run(cmd):
    print("+ " + " ".join(cmd), flush=True)
    subprocess.run(cmd, check=True, stdin=subprocess.DEVNULL,
                   stdout=subprocess.DEVNULL, stderr=subprocess.PIPE)


def pts_expr(times):
    step = times[1] - times[0] if len(times) > 1 else 0
    if all(t == times[0] + n * step for n, t in enumerate(times)):
        return "%d+N*%d" % (times[0], step)
    expr = str(times[-1])
    for n in range(len(times) - 2, -1, -1):
        expr = "if(eq(N,%d),%d,%s)" % (n, times[n], expr)
    return expr


def encode_track(work, name, times, last_ms, params, painter, codec="h264", extra_vf=""):
    """Paint and encode one video track with exact ms PTS on a 1/1000 time base."""
    frames = os.path.join(work, name)
    os.makedirs(frames)
    for ordinal in range(len(times)):
        write_ppm(os.path.join(frames, "%04d.ppm" % ordinal), painter(ordinal))
    out = os.path.join(work, name + ".mkv")
    if codec == "h264":
        enc = ["-c:v", "libx264", "-profile:v", "high", "-crf", "14", "-preset", "medium",
               "-threads", "1", "-x264-params", params]
    else:
        enc = ["-c:v", "libx265", "-profile:v", "main", "-crf", "16", "-preset", "medium",
               "-x265-params", params]
    vf = "settb=1/1000,setpts='%s'%s,%s" % (pts_expr(times), extra_vf, TO_YUV)
    # The input frame rate sets each frame's duration; only the last one is not
    # superseded by the next PTS, so it defines the display end.
    run(BASE + ["-framerate", "%d/%d" % (1000, last_ms), "-start_number", "0",
                "-i", os.path.join(frames, "%04d.ppm"),
                "-vf", vf, "-fps_mode", "passthrough",
                "-enc_time_base:v", "1:1000",  # else the encoder uses 1/framerate and PTS collapse
                *enc, "-pix_fmt", "yuv420p", *COLOUR_TAGS, *BITEXACT, out])
    return out


def mux_mkv(out, inputs, maps, extra=()):
    run(BASE + ["-copyts"] + inputs + maps + ["-c", "copy", "-default_mode", "passthrough",
                                               *extra, *BITEXACT, out])


def video_intent(marker, times, last_ms, role="default", pts=None):
    pts = pts or times
    return {"marker_track": marker, "role": role, "pts_ms": pts,
            "display_end_ms": pts[-1] + last_ms, "ordinals": list(range(len(pts)))}


def truncate(src, dst, size):
    with open(src, "rb") as f:
        data = f.read(size)
    with open(dst, "wb") as f:
        f.write(data)
    return size


def element_offset(path, element_id):
    """Offset of the element itself, skipping SeekHead entries that merely name it
    (a SeekID payload is preceded by its ID 0x53AB and size byte 0x84)."""
    with open(path, "rb") as f:
        data = f.read()
    at = data.find(element_id)
    while at >= 0 and data[at - 3:at] == b"\x53\xab\x84":
        at = data.find(element_id, at + 1)
    if at < 0:
        raise SystemExit("FAIL generator: element %s not found in %s" % (element_id.hex(), path))
    return at


def main():
    run_dir = os.path.abspath(sys.argv[1])
    work = os.path.join(run_dir, "fixtures-work")
    clips = os.path.join(run_dir, "Prüfung clips")
    for d in (work, clips):
        if os.path.isdir(d):
            shutil.rmtree(d)
        os.makedirs(d)
    clip = lambda name: os.path.join(clips, name)
    rel = lambda p: os.path.relpath(p, run_dir)
    fixtures = []

    def std(track):
        return lambda n: paint(track, n)

    # ---- A: VFR, 2 s hold, B-frames, known last picture (silent). MKV + MOV.
    a_track = encode_track(work, "trackA", A_TIMES, A_LAST_MS, X264_A, std(TRACK["A"]))
    a_mkv, a_mov = clip("Fixture A – VFR hold.mkv"), clip("Fixture A – VFR hold.mov")
    mux_mkv(a_mkv, ["-i", a_track], ["-map", "0:v"], ["-disposition:v:0", "default"])
    run(BASE + ["-copyts", "-i", a_track, "-map", "0:v", "-c", "copy", "-video_track_timescale", "1000",
                "-disposition:v:0", "default", *BITEXACT, a_mov])
    fixtures.append({"id": "A", "description": "Silent H.264 8-bit VFR, 2 s hold on ordinal 12, B-frame reordering, known last picture (ordinal 29)",
                     "files": {"mkv": rel(a_mkv), "native": rel(a_mov)}, "codec": "h264",
                     "video": [video_intent(TRACK["A"], A_TIMES, A_LAST_MS)],
                     "audio": None, "cover_art": None, "expect_reordering": True,
                     "end_ms": A_TIMES[-1] + A_LAST_MS, "expected_open": "ok"})

    # ---- B: offset default track (0.5/1/3 s, end 4 s), alternate track, cover art, AAC. MKV + MP4.
    b_alt = encode_track(work, "trackB-alt", B_ALT_TIMES, B_LAST_MS, X264_B, std(TRACK["B_ALT"]))
    b_def = encode_track(work, "trackB-default", B_DEFAULT_TIMES, B_LAST_MS, X264_B, std(TRACK["B_DEFAULT"]))
    cover_ppm = os.path.join(work, "cover.ppm")
    write_ppm(cover_ppm, paint(TRACK["COVER"], 0))
    cover = os.path.join(work, "cover.jpg")
    run(BASE + ["-i", cover_ppm, "-frames:v", "1", "-c:v", "mjpeg", "-q:v", "2", "-pix_fmt", "yuvj444p",
                *BITEXACT, cover])
    # Beeps placed 1024 samples early so they sound at BEEPS_S when the AAC
    # priming frame is played (ADTS and Matroska carry no skip information).
    shift = AAC_PRIMING / AUDIO_RATE
    cond = "+".join("between(t,%.6f,%.6f)" % (b - shift, b - shift + 0.1) for b in BEEPS_S)
    source_samples = B_END_MS * AUDIO_RATE // 1000 - AAC_PRIMING
    audio = os.path.join(work, "audio.aac")
    run(BASE + ["-f", "lavfi", "-i", "aevalsrc='0.5*sin(2*PI*1000*t)*gt(%s,0)':s=%d:c=mono:n=1024" % (cond, AUDIO_RATE),
                "-af", "atrim=end_sample=%d" % source_samples, "-c:a", "aac", "-b:a", "96k",
                *BITEXACT, "-f", "adts", audio])
    b_mkv, b_mp4 = clip("Fixture B – offset tracks.mkv"), clip("Fixture B – offset tracks.mp4")
    b_inputs = ["-i", b_alt, "-i", b_def, "-i", audio]
    b_flags = ["-disposition:v:0", "0", "-disposition:v:1", "default", "-disposition:a:0", "default",
               "-metadata:s:v:0", "title=B alternate (marker track 2)",
               "-metadata:s:v:1", "title=B default (marker track 3)"]
    mux_mkv(b_mkv, b_inputs, ["-map", "0:v", "-map", "1:v", "-map", "2:a"],
            ["-attach", cover, "-metadata:s:t:0", "mimetype=image/jpeg",
             "-metadata:s:t:0", "filename=cover.jpg", *b_flags])
    run(BASE + ["-copyts"] + b_inputs + ["-i", cover, "-map", "0:v", "-map", "1:v", "-map", "2:a", "-map", "3:v",
                                         "-c", "copy", "-video_track_timescale", "1000", *b_flags,
                                         "-disposition:v:2", "attached_pic", *BITEXACT, b_mp4])
    b_audio = {"codec": "aac", "sample_rate": AUDIO_RATE, "start_ms": 0, "end_ms": B_END_MS,
               "beeps_s": BEEPS_S, "beep_hz": 1000, "beep_ms": 100,
               "note": "beeps authored 1024 samples (32 ms) early so they sound at beeps_s when the AAC "
                       "priming frame is played (priming is unsignalled in ADTS/Matroska)"}
    fixtures.append({"id": "B", "description": "AAC from 0, cover art attachment, two H.264 tracks; the second is default and offset (pictures at 0.5, 1, 3 s, end 4 s)",
                     "files": {"mkv": rel(b_mkv), "native": rel(b_mp4)}, "codec": "h264",
                     "video": [video_intent(TRACK["B_ALT"], B_ALT_TIMES, B_LAST_MS, "alternate"),
                               video_intent(TRACK["B_DEFAULT"], B_DEFAULT_TIMES, B_LAST_MS, "default")],
                     "audio": b_audio,
                     "cover_art": {"marker_track": TRACK["COVER"], "marker_ordinal": 0, "mimetype": "image/jpeg",
                                   "filename": "cover.jpg"},
                     "expect_reordering": False, "end_ms": B_END_MS, "expected_open": "ok",
                     "expectations": {"every_1_s_results": ["gap", 1, 1, 2, "endpoint_excluded"],
                                      "every_2nd_frame_ordinals": [0, 2]}})

    # ---- 28 frames at 1 fps.
    f28 = encode_track(work, "track28", F28_TIMES, 1000, X264_PLAIN, std(TRACK["F28"]))
    f28_mkv = clip("28 frames – 1 fps.mkv")
    mux_mkv(f28_mkv, ["-i", f28], ["-map", "0:v"], ["-disposition:v:0", "default"])
    fixtures.append({"id": "F28", "description": "Silent H.264 8-bit, 28 pictures at 1 fps, end 28 s",
                     "files": {"mkv": rel(f28_mkv)}, "codec": "h264",
                     "video": [video_intent(TRACK["F28"], F28_TIMES, 1000)],
                     "audio": None, "cover_art": None, "expect_reordering": False,
                     "end_ms": 28000, "expected_open": "ok",
                     "expectations": {"interval_every_10_s_ordinals": [0, 10, 20],
                                      "manual_first_last_ordinals": [0, 27], "never_ordinal": 28}})

    # ---- 20 frames with a hard cut at ordinal 10 (no moving bar, so only the cut changes the scene grid).
    cut = encode_track(work, "trackCut20", CUT20_TIMES, 40, X264_PLAIN,
                       lambda n: paint(TRACK["CUT20"], n, CUT_BACKGROUND[n >= CUT_AT], bar=False))
    cut_mkv = clip("20 frames – cut at 10.mkv")
    mux_mkv(cut_mkv, ["-i", cut], ["-map", "0:v"], ["-disposition:v:0", "default"])
    fixtures.append({"id": "CUT20", "description": "Silent H.264 8-bit, 20 pictures at 25 fps, hard cut (dark to bright background) at ordinal 10",
                     "files": {"mkv": rel(cut_mkv)}, "codec": "h264",
                     "video": [video_intent(TRACK["CUT20"], CUT20_TIMES, 40)],
                     "audio": None, "cover_art": None, "expect_reordering": False,
                     "end_ms": 800, "expected_open": "ok",
                     "background_rgb": {"before_cut": list(CUT_BACKGROUND[0]), "from_cut": list(CUT_BACKGROUND[1])},
                     "expectations": {"scenes": [[0, 9], [10, 19]],
                                      "every_4th_frame_per_scene": [[0, 4, 8], [10, 14, 18]],
                                      "range_12_to_18_step_3": [12, 15, 18]}})

    # ---- Oriented: coded 240x320 portrait, rotation metadata turns it into the
    # upright 320x240 display picture that carries the marker and colour patches.
    oriented_raw = encode_track(work, "trackOriented", ORIENTED_TIMES, 100, X264_PLAIN,
                                lambda n: paint(TRACK["ORIENTED"], n, bar=False, patches=PATCHES),
                                extra_vf=",transpose=clock")
    oriented_mkv = clip("Oriented – rotated 90, colour patches.mkv")
    run(BASE + ["-display_rotation:v:0", str(ORIENTED_ROTATION), "-copyts", "-i", oriented_raw,
                "-map", "0:v", "-c", "copy", "-default_mode", "passthrough", "-disposition:v:0", "default",
                *BITEXACT, oriented_mkv])
    fixtures.append({"id": "ORIENTED", "description": "Silent H.264 8-bit, coded 240x320 with a 90° display rotation (shown 320x240 upright), BT.709 video range, colour patches",
                     "files": {"mkv": rel(oriented_mkv)}, "codec": "h264",
                     "video": [video_intent(TRACK["ORIENTED"], ORIENTED_TIMES, 100)],
                     "audio": None, "cover_art": None, "expect_reordering": False,
                     "end_ms": 1000, "expected_open": "ok",
                     "orientation": {"coded_size": [H, W], "rotation_deg_ccw": ORIENTED_ROTATION,
                                     "display_size": [W, H], "sample_aspect_ratio": "1:1",
                                     "authoring": "display picture rotated 90° clockwise before encoding; "
                                                  "the Matroska Projection (pose roll) restores it"},
                     "colour": {"matrix": "bt709", "range": "tv", "primaries": "bt709", "transfer": "bt709",
                                "patch_space": "display pixels of the upright 320x240 picture",
                                "sample_inset_px": INSET, "compare": "per-channel mean of the inset rectangle, "
                                "rendered into sRGB, within tolerance of the authored rgb",
                                "patches": PATCHES}})

    # ---- Silent: plain 25 fps clip with B-frames, no audio stream at all.
    silent = encode_track(work, "trackSilent", SILENT_TIMES, 40, X264_SILENT, std(TRACK["SILENT"]))
    silent_mkv = clip("Silent – 25 fps.mkv")
    mux_mkv(silent_mkv, ["-i", silent], ["-map", "0:v"], ["-disposition:v:0", "default"])
    fixtures.append({"id": "SILENT", "description": "H.264 8-bit, 50 pictures at 25 fps with B-frames, no audio stream",
                     "files": {"mkv": rel(silent_mkv)}, "codec": "h264",
                     "video": [video_intent(TRACK["SILENT"], SILENT_TIMES, 40)],
                     "audio": None, "cover_art": None, "expect_reordering": True,
                     "end_ms": 2000, "expected_open": "ok"})

    # ---- Equal PTS: two distinct pictures (ordinals 4 and 5) share one timestamp.
    eq_raw = encode_track(work, "trackEqualPTS", EQ_ENCODED_TIMES, 40, X264_PLAIN, std(TRACK["EQPTS"]))
    eq_mkv = clip("Equal PTS – ordinals 4 and 5.mkv")
    # No B-frames, so packet N is picture N and DTS = PTS; setts rewrites both.
    remap = "if(lte(N,4),N*40,(N-1)*40)"
    eq_cmd = BASE + ["-copyts", "-i", eq_raw, "-map", "0:v", "-c", "copy",
                     "-bsf:v", "setts=pts='%s':dts='%s'" % (remap, remap),
                     "-default_mode", "passthrough", "-disposition:v:0", "default", *BITEXACT, eq_mkv]
    run(eq_cmd)
    fixtures.append({"id": "EQPTS", "description": "Silent H.264 8-bit, 8 distinct pictures; ordinals 4 and 5 share PTS 160 ms",
                     "files": {"mkv": rel(eq_mkv)}, "codec": "h264",
                     "video": [video_intent(TRACK["EQPTS"], EQ_ENCODED_TIMES, 40, pts=EQ_PTS)],
                     "audio": None, "cover_art": None, "expect_reordering": False,
                     "end_ms": EQ_PTS[-1] + 40, "expected_open": "ok",
                     "equal_pts_attempt": {"ordinals": EQ_ORDINALS, "pts_ms": EQ_PTS[EQ_ORDINALS[0]],
                                           "method": "encode 8 pictures at distinct 40 ms steps with libx264 "
                                                     "(no B-frames), then remux with the setts bitstream filter "
                                                     "so packet 5 gets packet 4's PTS/DTS; Matroska's muxer is "
                                                     "AVFMT_TS_NONSTRICT and accepts equal timestamps",
                                           "command": eq_cmd}})

    # ---- HEVC: must be refused by the first release (H.264 only).
    hevc = encode_track(work, "trackHEVC", HEVC_TIMES, 40, X265, std(TRACK["HEVC"]), codec="hevc")
    hevc_mkv = clip("HEVC – unsupported.mkv")
    mux_mkv(hevc_mkv, ["-i", hevc], ["-map", "0:v"], ["-disposition:v:0", "default"])
    fixtures.append({"id": "HEVC", "description": "Silent HEVC Main 8-bit, 10 pictures at 25 fps; the first release must refuse it as an unsupported codec",
                     "files": {"mkv": rel(hevc_mkv)}, "codec": "hevc",
                     "video": [video_intent(TRACK["HEVC"], HEVC_TIMES, 40)],
                     "audio": None, "cover_art": None, "expect_reordering": False,
                     "end_ms": 400, "expected_open": "unsupported_codec"})

    # ---- Audio only: the same 4 s AAC stream, no video.
    audio_mkv = clip("Audio only – AAC.mkv")
    mux_mkv(audio_mkv, ["-i", audio], ["-map", "0:a"], ["-disposition:a:0", "default"])
    fixtures.append({"id": "AUDIO_ONLY", "description": "AAC 32 kHz mono, 4 s, no video track",
                     "files": {"mkv": rel(audio_mkv)}, "codec": None, "video": [],
                     "audio": dict(b_audio), "cover_art": None, "expect_reordering": False,
                     "end_ms": B_END_MS, "expected_open": "audio_only"})

    # ---- Corrupt: truncated copies of the silent clip.
    head_mkv = clip("Corrupt – truncated header.mkv")
    tracks_at = element_offset(silent_mkv, bytes.fromhex("1654AE6B"))     # Tracks element ID
    head_size = truncate(silent_mkv, head_mkv, tracks_at + 24)
    mid_mkv = clip("Corrupt – truncated mid-stream.mkv")
    mid_size = truncate(silent_mkv, mid_mkv, os.path.getsize(silent_mkv) // 2)
    for fid, path, size, where, expected in (
            ("CORRUPT_HEADER", head_mkv, head_size, "24 bytes into the Tracks element", "corrupt"),
            ("CORRUPT_MID", mid_mkv, mid_size, "half of the file, inside the cluster data", "corrupt_or_partial")):
        fixtures.append({"id": fid, "description": "Silent – 25 fps.mkv truncated at byte %d (%s)" % (size, where),
                         "files": {"mkv": rel(path)}, "codec": "h264", "video": [], "audio": None,
                         "cover_art": None, "expect_reordering": False, "end_ms": None,
                         "expected_open": expected,
                         "truncation": {"source": rel(silent_mkv), "source_size_bytes": os.path.getsize(silent_mkv),
                                        "kept_bytes": size, "cut_point": where}})

    intent = {
        "time_base_ms": "1/1000",
        "display_size": [W, H],
        "marker_layout": {"cell_px": CELL, "origin_px": [MARGIN_X, MARGIN_Y], "cells_per_row": 16,
                          "reference_size_px": [W, H],
                          "rows": "row0 = sync 1011 + track(4, MSB first) + ordinal(8, MSB first); row1 = complement",
                          "white_bit": 1, "marker_tracks": TRACK},
        "fixtures": fixtures,
    }
    with open(os.path.join(work, "intent.json"), "w") as f:
        json.dump(intent, f, indent=2, ensure_ascii=False)
    print("generated %d fixtures in %s" % (len(fixtures), clips))


if __name__ == "__main__":
    try:
        main()
    except subprocess.CalledProcessError as e:
        sys.stderr.write((e.stderr or b"").decode(errors="replace"))
        sys.stderr.write("FAIL generator command exited %d\n" % e.returncode)
        sys.exit(1)
