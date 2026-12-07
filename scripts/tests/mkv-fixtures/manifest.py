#!/usr/bin/env python3
"""Describe the finished fixture containers, check them against intent, and
write the verifier's expect/reject lists (plan task 1.3).

Usage: manifest.py <run-dir>

Reads <run-dir>/fixtures-work/intent.json (written by generate.py), probes every
finished container with ffprobe, decodes every picture with ffmpeg (display
orientation applied) into <run-dir>/decoded/, makes format and pasteboard-dump
controls, and writes:
  <run-dir>/manifest.json               all fixtures (schema mkv-fixtures/1)
  <run-dir>/manifests/<ID>.json         one manifest per fixture, same entry shape
  <run-dir>/verify/expect.tsv           pictures + positive controls (must read as listed)
  <run-dir>/verify/reject.tsv           negative controls (must be rejected)
  <run-dir>/verify/patches-expect.tsv   colour patches that must be within tolerance
  <run-dir>/verify/patches-reject.tsv   colour controls that must fail
Exits 1 if any finished container differs from the authored intent.
Pixel reading is left to the separate marker verifier; this script never reads pixels.
Started from scripts/tests/mkv-spike/fixtures/manifest.py (copied; the spike folder is frozen).
"""
import hashlib
import json
import os
import shutil
import subprocess
import sys
from fractions import Fraction

FFMPEG = os.environ.get("FFMPEG", "/opt/homebrew/bin/ffmpeg")
FFPROBE = os.environ.get("FFPROBE", "/opt/homebrew/bin/ffprobe")
SIPS = "/usr/bin/sips"
CWEBP = os.environ.get("CWEBP", "/opt/homebrew/bin/cwebp")
failures = []


def check(condition, message):
    print(("PASS " if condition else "FAIL ") + message)
    if not condition:
        failures.append(message)
    return condition


def run_tool(cmd):
    """Run a producer; its exit status is kept (CalledProcessError on failure)."""
    subprocess.run(cmd, check=True, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                   stderr=subprocess.PIPE)


def ffprobe_raw(path):
    p = subprocess.run([FFPROBE, "-v", "error", "-of", "json", "-show_format", "-show_streams",
                        "-show_packets", "-show_frames", path],
                       stdin=subprocess.DEVNULL, capture_output=True)
    probe = json.loads(p.stdout or b"{}")
    # With both -show_packets and -show_frames, ffprobe interleaves them in one list.
    mixed = probe.pop("packets_and_frames", [])
    probe["packets"] = [e for e in mixed if e.get("type") == "packet"]
    probe["frames"] = [e for e in mixed if e.get("type") == "frame"]
    probe["exit_status"] = p.returncode
    probe["stderr"] = p.stderr.decode(errors="replace").strip().splitlines()
    return probe


def ffprobe(path):
    probe = ffprobe_raw(path)
    if probe["exit_status"] != 0:
        raise subprocess.CalledProcessError(probe["exit_status"], [FFPROBE, path], stderr="\n".join(probe["stderr"]).encode())
    return probe


def ffmpeg(*args):
    run_tool([FFMPEG, "-nostdin", "-y", "-hide_banner", "-loglevel", "error", *args])


def sha256(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def to_ticks(ms, time_base):
    """Exact conversion of an authored ms value into stream ticks, or None if inexact."""
    ticks = Fraction(ms, 1000) / Fraction(time_base)
    return ticks.numerator if ticks.denominator == 1 else None


def ticks_to_ms(ticks, time_base):
    value = Fraction(ticks) * Fraction(time_base) * 1000
    return int(value) if value.denominator == 1 else float(value)


def num(value):
    return None if value in (None, "N/A") else int(value)


def rotation_of(stream):
    for side in stream.get("side_data_list", []):
        if "rotation" in side:
            return int(side["rotation"])
    return 0


def describe_video(probe, stream, intended, decoded_dir, run_dir):
    idx, tb = stream["index"], stream["time_base"]
    packets = [p for p in probe["packets"] if p["stream_index"] == idx]
    frames = [f for f in probe["frames"] if f["stream_index"] == idx]
    decode_order = [{"decode_index": i, "pts": num(p.get("pts")), "dts_reported": num(p.get("dts")),
                     "duration": num(p.get("duration")), "keyframe": "K" in p.get("flags", ""),
                     "size": int(p["size"])} for i, p in enumerate(packets)]
    # Stable sort: pictures sharing a PTS keep decode order, which is also the
    # order the decoder outputs them in (no reordering in the equal-PTS fixture).
    by_pts = sorted(decode_order, key=lambda p: p["pts"])
    # Display end of the last picture. Matroska stores it as the last block's
    # duration. MOV/MP4 sample durations are DTS deltas, so with reordering the
    # last-PTS sample's duration is not its display time; the track (edit) end is.
    if "matroska" in probe["format"]["format_name"]:
        end_pts_last, end_source = by_pts[-1]["pts"] + by_pts[-1]["duration"], "last PTS + block duration"
    else:
        end_pts_last = int(stream["start_pts"]) + int(stream["duration_ts"])
        end_source = "stream start_pts + duration_ts (track end)"
    rotation = rotation_of(stream)
    coded = [stream["width"], stream["height"]]
    sar = stream.get("sample_aspect_ratio", "1:1")
    sar_n, sar_d = (int(x) for x in sar.split(":")) if sar not in ("0:1", "N/A") else (1, 1)
    upright = [Fraction(coded[0] * sar_n, sar_d), coded[1]]
    display = [int(upright[1]), int(upright[0])] if rotation % 180 else [int(upright[0]), int(upright[1])]
    pictures = []
    for ordinal, p in enumerate(by_pts):
        # A picture lasts until the next distinct PTS (packet durations are not trusted).
        later = [q["pts"] for q in by_pts[ordinal + 1:] if q["pts"] > p["pts"]]
        end = later[0] if later else end_pts_last
        same = [o for o, q in enumerate(by_pts) if q["pts"] == p["pts"] and o != ordinal]
        frame = frames[ordinal] if len(frames) == len(by_pts) else {}
        pictures.append({
            "ordinal": ordinal, "pts": p["pts"], "time_ms": ticks_to_ms(p["pts"], tb),
            "display_end_pts": end, "display_end_ms": ticks_to_ms(end, tb),
            "decode_index": p["decode_index"], "keyframe": p["keyframe"],
            "decoded_pict_type": frame.get("pict_type"), "shares_pts_with_ordinals": same,
            "expected_marker": {"track": intended["marker_track"], "ordinal": ordinal},
            "decoded_png": os.path.relpath(os.path.join(decoded_dir, "%04d.png" % ordinal), run_dir)})
    pts_decode = [p["pts"] for p in decode_order]
    reordered = [p["decode_index"] for p in decode_order
                 if any(q["pts"] > p["pts"] for q in decode_order[:p["decode_index"]])]
    return {
        "index": idx, "codec": stream["codec_name"], "profile": stream.get("profile"),
        "pix_fmt": stream.get("pix_fmt"), "bits_per_raw_sample": stream.get("bits_per_raw_sample"),
        "width": coded[0], "height": coded[1], "coded_size": coded, "sample_aspect_ratio": sar,
        "rotation_deg_ccw": rotation, "display_size": display,
        "colour": {k: stream.get(k) for k in ("color_range", "color_space", "color_primaries", "color_transfer")},
        "time_base": tb, "role": intended["role"], "marker_track": intended["marker_track"],
        "title": stream.get("tags", {}).get("title"),
        "disposition": {"default": stream["disposition"]["default"],
                        "attached_pic": stream["disposition"]["attached_pic"]},
        "stream_start_time_reported": stream.get("start_time"),
        "first_pts": by_pts[0]["pts"], "leading_gap_ms": ticks_to_ms(by_pts[0]["pts"], tb),
        "display_end_pts": end_pts_last, "display_end_ms": ticks_to_ms(end_pts_last, tb),
        "display_end_source": end_source,
        "pts": [p["pts"] for p in by_pts], "ordinals": list(range(len(by_pts))),
        "keyframe_ordinals": [pic["ordinal"] for pic in pictures if pic["keyframe"]],
        "reordering": {"decode_order_pts": pts_decode, "reordered": pts_decode != sorted(pts_decode),
                       "decode_indices_after_a_later_pts": reordered,
                       "b_frames_decoded": sum(1 for f in frames if f.get("pict_type") == "B")},
        "decoded_frame_pts": [num(f.get("pts", f.get("best_effort_timestamp"))) for f in frames],
        "pictures": pictures,
    }


def instant(track, t_ms):
    """The picture held at clip instant t (ms from clip zero, leading gap included)."""
    pics = track["pictures"]
    if t_ms >= track["display_end_ms"]:
        return "endpoint_excluded"
    hit = [p["ordinal"] for p in pics if p["time_ms"] <= t_ms < p["display_end_ms"]]
    return "gap" if not hit else hit[0] if len(hit) == 1 else {"ambiguous": hit}


def samples(track, step_s=1):
    """Every step_s seconds from clip zero (endpoint excluded), and every second frame."""
    end = track["display_end_ms"]
    seconds = [{"t_s": s, "result": instant(track, s * 1000)}
               for s in range(0, int(end // 1000) + 1, step_s)]
    return {"every_%d_second%s_from_clip_zero" % (step_s, "" if step_s == 1 else "s"): seconds,
            "every_2nd_frame_ordinals": [p["ordinal"] for p in track["pictures"]][::2]}


def decode_track(path, index, out_dir, autorotate=True):
    """Independent full decode: every picture in presentation order, no frame-rate conversion."""
    os.makedirs(out_dir)
    ffmpeg(*([] if autorotate else ["-noautorotate"]), "-i", path, "-map", "0:%d" % index,
           "-fps_mode", "passthrough", "-enc_time_base:v", "1:1000", "-start_number", "0",
           os.path.join(out_dir, "%04d.png"))
    return sorted(f for f in os.listdir(out_dir) if f.endswith(".png"))


def describe_video_container(run_dir, fixture, kind, rows, path, probe, container):
    label = "%s/%s" % (fixture["id"], kind)
    streams = probe["streams"]
    videos = [s for s in streams if s["codec_type"] == "video" and not s["disposition"]["attached_pic"]]
    covers = [s for s in streams if s["codec_type"] == "video" and s["disposition"]["attached_pic"]]
    check(len(videos) == len(fixture["video"]),
          "%s has %d moving-picture tracks (intended %d)" % (label, len(videos), len(fixture["video"])))
    orient = fixture.get("orientation")
    want_coded = orient["coded_size"] if orient else intent_display
    want_display = orient["display_size"] if orient else intent_display
    want_rotation = orient["rotation_deg_ccw"] if orient else 0
    for stream, intended in zip(videos, fixture["video"]):
        decoded = os.path.join(run_dir, "decoded", "%s-%s" % (fixture["id"], kind), "stream%d" % stream["index"])
        files = decode_track(path, stream["index"], decoded)
        track = describe_video(probe, stream, intended, decoded, run_dir)
        container["video_tracks"].append(track)
        name = "%s stream %d (marker track %d)" % (label, track["index"], track["marker_track"])
        tb = track["time_base"]
        want = [to_ticks(ms, tb) for ms in intended["pts_ms"]]
        got = track["pts"]
        check(None not in want, "%s authored times are exact in time base %s" % (name, tb))
        if fixture["id"] != "EQPTS":
            check(len(set(got)) == len(got), "%s has no collapsed (duplicate) PTS" % name)
        check(got == want, "%s PTS %s match authored %s" % (name, got, want))
        check(track["decoded_frame_pts"] == got,
              "%s decoder output %d pictures in PTS order" % (name, len(track["decoded_frame_pts"])))
        check(len(files) == len(want), "%s decoded to %d PNGs (intended %d)" % (name, len(files), len(want)))
        check(track["display_end_pts"] == to_ticks(intended["display_end_ms"], tb),
              "%s display end %s ms (intended %d)" % (name, track["display_end_ms"], intended["display_end_ms"]))
        if fixture["codec"] == "h264":
            check((track["codec"], track["profile"], track["pix_fmt"]) == ("h264", "High", "yuv420p"),
                  "%s is H.264 High 8-bit 4:2:0 (%s %s %s)" % (name, track["codec"], track["profile"], track["pix_fmt"]))
        else:
            check((track["codec"], track["profile"], track["pix_fmt"]) == ("hevc", "Main", "yuv420p"),
                  "%s is HEVC Main 8-bit 4:2:0 (%s %s %s)" % (name, track["codec"], track["profile"], track["pix_fmt"]))
        check(track["coded_size"] == want_coded and track["display_size"] == want_display
              and track["rotation_deg_ccw"] == want_rotation,
              "%s coded %s, rotation %d, display %s (intended %s, %d, %s)"
              % (name, track["coded_size"], track["rotation_deg_ccw"], track["display_size"],
                 want_coded, want_rotation, want_display))
        check(track["colour"] == {"color_range": "tv", "color_space": "bt709", "color_primaries": "bt709",
                                  "color_transfer": "bt709"},
              "%s is tagged BT.709 video range (%s)" % (name, track["colour"]))
        check(track["disposition"]["default"] == (1 if intended["role"] == "default" else 0),
              "%s default flag %d for role %s" % (name, track["disposition"]["default"], intended["role"]))
        if fixture["expect_reordering"]:
            r = track["reordering"]
            check(r["reordered"] and r["b_frames_decoded"] > 0,
                  "%s decode order differs from presentation order (%d B-frames, %d packets after a later PTS)"
                  % (name, r["b_frames_decoded"], len(r["decode_indices_after_a_later_pts"])))
        w, h = want_display
        for pic in track["pictures"]:
            rows.append((os.path.join(run_dir, pic["decoded_png"]), track["marker_track"], pic["ordinal"],
                         w, h, "%s ordinal %d" % (name, pic["ordinal"])))
    if len(videos) > 1:
        check(len({(t["codec"], t["profile"], t["pix_fmt"]) for t in container["video_tracks"]}) == 1,
              "%s moving-picture tracks share one codec profile" % label)
    defaults = [t for t in container["video_tracks"] if t["disposition"]["default"]]
    selected = defaults[0] if defaults else container["video_tracks"][0]
    container["selected_video_index"] = selected["index"]
    container["selection_rule"] = "default supported moving-picture track, else first in file order; cover art excluded"
    container["selected_samples"] = samples(selected)
    intended_default = next(v for v in fixture["video"] if v["role"] == "default")
    check(selected["marker_track"] == intended_default["marker_track"],
          "%s selection rule picks marker track %d" % (label, selected["marker_track"]))

    if fixture["cover_art"]:
        intent = fixture["cover_art"]
        if check(len(covers) == 1, "%s has one attached-picture (cover art) stream, excluded from selection" % label):
            cover = covers[0]
            png = os.path.join(run_dir, "decoded", "%s-%s" % (fixture["id"], kind), "cover.png")
            ffmpeg("-i", path, "-map", "0:%d" % cover["index"], "-frames:v", "1", "-update", "1", png)
            container["cover_art"] = {"index": cover["index"], "codec": cover["codec_name"],
                                      "attached_pic": 1, "tags": cover.get("tags", {}),
                                      "expected_marker": {"track": intent["marker_track"], "ordinal": intent["marker_ordinal"]},
                                      "decoded_png": os.path.relpath(png, run_dir)}
            rows.append((png, intent["marker_track"], intent["marker_ordinal"], 320, 240, "%s cover art" % label))
            if kind == "mkv":
                check(cover.get("tags", {}).get("mimetype") == intent["mimetype"],
                      "%s cover art is a Matroska attachment with mimetype %s" % (label, intent["mimetype"]))
    else:
        check(not covers, "%s has no cover art" % label)


def describe_audio(probe, label, intent, container):
    audios = [s for s in probe["streams"] if s["codec_type"] == "audio"]
    if not intent:
        check(not audios, "%s is silent (no audio stream)" % label)
        return
    if check(len(audios) == 1, "%s has one audio track" % label):
        a = audios[0]
        pk = [p for p in probe["packets"] if p["stream_index"] == a["index"]]
        start = ticks_to_ms(num(pk[0]["pts"]), a["time_base"])
        end = ticks_to_ms(num(pk[-1]["pts"]) + num(pk[-1]["duration"]), a["time_base"])
        container["audio"] = {"index": a["index"], "codec": a["codec_name"], "profile": a.get("profile"),
                              "sample_rate": int(a["sample_rate"]), "time_base": a["time_base"],
                              "default": a["disposition"]["default"], "packets": len(pk),
                              "first_pts_ms": start, "end_ms": end, "beeps_s": intent["beeps_s"],
                              "beep_note": intent["note"]}
        check((a["codec_name"], int(a["sample_rate"])) == (intent["codec"], intent["sample_rate"]),
              "%s audio is %s %d Hz" % (label, a["codec_name"], int(a["sample_rate"])))
        check(start == intent["start_ms"] and end == intent["end_ms"],
              "%s audio spans %s–%s ms (intended %d–%d)" % (label, start, end, intent["start_ms"], intent["end_ms"]))


def describe_container(run_dir, fixture, kind, rows):
    rel = fixture["files"][kind]
    path = os.path.join(run_dir, rel)
    label = "%s/%s" % (fixture["id"], kind)
    container = {"kind": kind, "path": rel, "absolute_path": path, "sha256": sha256(path),
                 "size_bytes": os.path.getsize(path), "expected_open": fixture["expected_open"],
                 "video_tracks": [], "cover_art": None, "audio": None}
    if fixture.get("truncation"):
        return describe_corrupt(run_dir, fixture, label, path, container)
    probe = ffprobe(path)
    container["format"] = probe["format"]["format_name"]
    container["format_duration_s"] = probe["format"].get("duration")
    if fixture["video"]:
        describe_video_container(run_dir, fixture, kind, rows, path, probe, container)
    else:
        check(not [s for s in probe["streams"] if s["codec_type"] == "video"], "%s has no video stream" % label)
        container["selected_video_index"] = None
    describe_audio(probe, label, fixture["audio"], container)
    duration_ms = round(float(probe["format"]["duration"]) * 1000, 3)
    check(duration_ms == fixture["end_ms"], "%s container duration %s ms (intended %d)" % (label, duration_ms, fixture["end_ms"]))
    return container


def describe_corrupt(run_dir, fixture, label, path, container):
    t = fixture["truncation"]
    check(container["size_bytes"] == t["kept_bytes"] < t["source_size_bytes"],
          "%s keeps %d of %d bytes" % (label, container["size_bytes"], t["source_size_bytes"]))
    probe = ffprobe_raw(path)
    pictures = [f for f in probe["frames"] if f.get("media_type") == "video"]
    container["ffprobe"] = {"exit_status": probe["exit_status"], "stderr": probe["stderr"][:6],
                            "streams": len(probe.get("streams", [])), "packets": len(probe["packets"]),
                            "decoded_pictures": len(pictures)}
    if fixture["id"] == "CORRUPT_HEADER":
        check(probe["exit_status"] != 0 and not probe.get("streams"),
              "%s cannot be opened (ffprobe exit %d: %s)" % (label, probe["exit_status"], probe["stderr"][-1:]))
    else:
        check(probe["exit_status"] == 0 and 0 < len(pictures) < 50 and
              any("ended prematurely" in line for line in probe["stderr"]),
              "%s opens but ends prematurely: %d of 50 pictures decodable (%s)"
              % (label, len(pictures), probe["stderr"][:1]))
    return container


def controls(run_dir, manifest, positives, negatives, patch_pass, patch_fail, bin_dir):
    """Format, pasteboard and orientation controls the verifier must read, and ones it must reject."""
    ctl = os.path.join(run_dir, "verify", "controls")
    os.makedirs(ctl)
    fx = {f["id"]: f for f in manifest["fixtures"]}
    tracks = lambda fid: fx[fid]["containers"]["mkv"]["video_tracks"]
    a, (b_alt, b_def) = tracks("A")[0], tracks("B")
    png = lambda track, n: os.path.join(run_dir, track["pictures"][n]["decoded_png"])
    oriented = tracks("ORIENTED")[0]
    # Positive: the lossless authored picture, and a 2x nearest-neighbour upscale
    # (the size a Retina screenshot of a cropped video surface would have).
    authored = os.path.join(ctl, "authored-A-ordinal-29.png")
    ffmpeg("-i", os.path.join(run_dir, "fixtures-work", "trackA", "0029.ppm"), "-update", "1", authored)
    positives.append((authored, 1, 29, 320, 240, "control: authored lossless A ordinal 29"))
    upscaled = os.path.join(ctl, "upscaled-2x-A-ordinal-12.png")
    ffmpeg("-i", png(a, 12), "-vf", "scale=640:480:flags=neighbor", "-update", "1", upscaled)
    positives.append((upscaled, 1, 12, 0, 0, "control: 2x upscaled A ordinal 12"))

    # Every export format and the pasteboard dump, on pictures that matter downstream.
    def formats(src, stem):
        out = {}
        for fmt, ext, opts in (("jpeg", "jpg", ["-s", "formatOptions", "80"]), ("heic", "heic", ["-s", "formatOptions", "80"])):
            out[fmt] = os.path.join(ctl, "%s.%s" % (stem, ext))
            run_tool([SIPS, "-s", "format", fmt, *opts, src, "--out", out[fmt]])
        out["webp-lossy"] = os.path.join(ctl, "%s-lossy.webp" % stem)
        run_tool([CWEBP, "-quiet", "-q", "80", src, "-o", out["webp-lossy"]])
        out["webp-lossless"] = os.path.join(ctl, "%s-lossless.webp" % stem)
        run_tool([CWEBP, "-quiet", "-lossless", src, "-o", out["webp-lossless"]])
        out["pasteboard-tiff"] = os.path.join(ctl, "%s.pasteboard.tiff" % stem)
        run_tool([os.path.join(bin_dir, "pasteboard-dump"), src, out["pasteboard-tiff"]])
        out["pasteboard-raw"] = os.path.join(ctl, "%s.pbdump" % stem)   # same bytes, no extension hint
        shutil.copyfile(out["pasteboard-tiff"], out["pasteboard-raw"])
        return out

    picks = [("A", a, 12), ("A", a, 29), ("B", b_def, 1), ("F28", tracks("F28")[0], 27),
             ("CUT20", tracks("CUT20")[0], 10), ("EQPTS", tracks("EQPTS")[0], 5), ("ORIENTED", oriented, 0)]
    converted = {}
    for fid, track, n in picks:
        stem = "%s-ordinal-%d" % (fid, n)
        converted[stem] = formats(png(track, n), stem)
        for fmt, path in converted[stem].items():
            positives.append((path, track["marker_track"], n, 320, 240, "control: %s %s" % (fmt, stem)))

    # Negative controls: right image with the wrong expectation, and damaged,
    # blank, scaled or mis-oriented images.
    negatives.append((png(b_alt, 1), 3, 1, 320, 240, "wrong track: B alternate ordinal 1 offered as default track"))
    negatives.append((png(b_def, 1), 2, 1, 320, 240, "wrong track: B default ordinal 1 offered as alternate track"))
    negatives.append((converted["B-ordinal-1"]["pasteboard-raw"], 2, 1, 320, 240,
                      "wrong track: B default ordinal 1 pasteboard dump offered as alternate track"))
    negatives.append((png(a, 13), 1, 12, 320, 240, "adjacent frame: A ordinal 13 offered as held ordinal 12"))
    negatives.append((png(a, 28), 1, 29, 320, 240, "adjacent frame: A ordinal 28 offered as last ordinal 29"))
    negatives.append((converted["A-ordinal-12"]["jpeg"], 1, 13, 320, 240, "adjacent frame: A ordinal 12 JPEG offered as ordinal 13"))
    negatives.append((png(b_def, 2), 3, 1, 320, 240, "adjacent frame: B default ordinal 2 offered as ordinal 1"))
    negatives.append((png(tracks("F28")[0], 26), 4, 27, 320, 240, "adjacent frame: 28-frame ordinal 26 offered as last ordinal 27"))
    negatives.append((png(tracks("CUT20")[0], 9), 5, 10, 320, 240, "adjacent frame: cut ordinal 9 offered as first after the cut (10)"))
    negatives.append((png(tracks("EQPTS")[0], 5), 10, 4, 320, 240, "equal PTS: ordinal 5 offered as ordinal 4 (same timestamp)"))
    negatives.append((converted["EQPTS-ordinal-5"]["heic"], 10, 4, 320, 240, "equal PTS: ordinal 5 HEIC offered as ordinal 4"))
    cover = os.path.join(run_dir, fx["B"]["containers"]["mkv"]["cover_art"]["decoded_png"])
    negatives.append((cover, 3, 0, 320, 240, "cover art offered as B default ordinal 0"))
    negatives.append((upscaled, 1, 12, 320, 240, "scaled image where full 320x240 resolution is required"))
    blank = os.path.join(ctl, "blank-gray.png")
    ffmpeg("-f", "lavfi", "-i", "color=c=gray:s=320x240:d=1", "-frames:v", "1", "-update", "1", blank)
    negatives.append((blank, 1, 0, 320, 240, "blank gray image"))
    black = os.path.join(ctl, "black.png")
    ffmpeg("-f", "lavfi", "-i", "color=c=black:s=320x240:d=1", "-frames:v", "1", "-update", "1", black)
    negatives.append((black, 1, 0, 320, 240, "solid black image (all-zero code)"))
    broken = os.path.join(ctl, "broken-complement-A-ordinal-5.png")
    # Row 1 cell 0 is black (complement of sync bit 1); paint it white.
    ffmpeg("-i", png(a, 5), "-vf", "drawbox=x=16:y=34:w=18:h=18:color=white:t=fill", "-update", "1", broken)
    negatives.append((broken, 1, 5, 320, 240, "damaged complement row on A ordinal 5"))
    # Orientation: the coded picture without its rotation, and the picture upside down.
    mkv = os.path.join(run_dir, fx["ORIENTED"]["containers"]["mkv"]["path"])
    unrotated_dir = os.path.join(ctl, "oriented-unrotated")
    decode_track(mkv, oriented["index"], unrotated_dir, autorotate=False)
    unrotated = os.path.join(unrotated_dir, "0000.png")
    negatives.append((unrotated, 6, 0, 0, 0, "orientation ignored: oriented ordinal 0 as coded (240x320)"))
    flipped = os.path.join(ctl, "oriented-ordinal-0-rotated-180.png")
    ffmpeg("-i", png(oriented, 0), "-vf", "hflip,vflip", "-update", "1", flipped)
    negatives.append((flipped, 6, 0, 0, 0, "wrong orientation: oriented ordinal 0 rotated 180°"))

    # Colour patches: every decoded picture, every format of ordinal 0.
    colour = fx["ORIENTED"]["intended"]["colour"]
    def patch_rows(path, label):
        inset = colour["sample_inset_px"]
        return [(path, label, p["name"], p["x"] + inset, p["y"] + inset, p["w"] - 2 * inset, p["h"] - 2 * inset,
                 *p["rgb"], p["tolerance"]) for p in colour["patches"]]
    for pic in oriented["pictures"]:
        patch_pass += patch_rows(os.path.join(run_dir, pic["decoded_png"]), "ORIENTED/mkv ordinal %d" % pic["ordinal"])
    for fmt, path in converted["ORIENTED-ordinal-0"].items():
        patch_pass += patch_rows(path, "control: %s ORIENTED ordinal 0" % fmt)
    swapped = os.path.join(ctl, "oriented-ordinal-0-rgb-to-bgr.png")
    ffmpeg("-i", png(oriented, 0), "-vf", "format=rgb24,colorchannelmixer=rr=0:rb=1:bb=0:br=1", "-update", "1", swapped)
    patch_fail += patch_rows(swapped, "red and blue swapped")
    full_range = os.path.join(ctl, "oriented-ordinal-0-range-as-full.png")
    # Video-range levels shown as full range: black 16, white 235.
    ffmpeg("-i", png(oriented, 0), "-vf", "lutrgb=r='16+val*219/255':g='16+val*219/255':b='16+val*219/255'",
           "-update", "1", full_range)
    patch_fail += patch_rows(full_range, "video range not expanded (black 16, white 235)")
    bt601 = os.path.join(ctl, "oriented-ordinal-0-decoded-bt601.png")
    ffmpeg("-i", mkv, "-frames:v", "1", "-vf", "scale=in_color_matrix=bt601:in_range=tv,format=rgb24",
           "-update", "1", bt601)
    patch_fail += patch_rows(bt601, "decoded with the BT.601 matrix instead of BT.709")
    patch_fail += patch_rows(unrotated, "orientation ignored (240x320)")
    patch_fail += patch_rows(blank, "blank gray image")


def write_tsv(path, header, rows):
    with open(path, "w") as f:
        f.write("# " + "\t".join(header) + "\n")
        for r in rows:
            f.write("\t".join(str(x) for x in r) + "\n")


intent_display = None


def main():
    global intent_display
    run_dir = os.path.abspath(sys.argv[1])
    bin_dir = os.path.join(run_dir, "bin")
    with open(os.path.join(run_dir, "fixtures-work", "intent.json")) as f:
        intent = json.load(f)
    intent_display = intent["display_size"]
    for sub in ("decoded", "verify", "manifests"):
        if os.path.isdir(os.path.join(run_dir, sub)):
            shutil.rmtree(os.path.join(run_dir, sub))
    os.makedirs(os.path.join(run_dir, "manifests"))
    positives, negatives, patch_pass, patch_fail = [], [], [], []
    tools = {"ffmpeg": subprocess.run([FFMPEG, "-version"], capture_output=True, text=True).stdout.split("\n")[0],
             "cwebp": subprocess.run([CWEBP, "-version"], capture_output=True, text=True).stdout.split("\n")[0]}
    manifest = {"schema": "mkv-fixtures/1", "run_dir": run_dir,
                "generator": "scripts/tests/mkv-fixtures/generate.py", "tools": tools,
                "time_base_note": "all fixtures are authored and muxed on a 1/1000 time base; pts are integers in each "
                                  "track's time_base; a picture lasts until the next distinct PTS",
                "marker_layout": intent["marker_layout"], "fixtures": []}
    for fixture in intent["fixtures"]:
        entry = {k: fixture.get(k) for k in ("id", "description", "codec", "end_ms", "expected_open")}
        entry["intended"] = {k: fixture.get(k) for k in ("video", "audio", "cover_art", "orientation", "colour",
                                                         "expectations", "truncation", "background_rgb")
                             if fixture.get(k) is not None}
        entry["containers"] = {kind: describe_container(run_dir, fixture, kind, positives) for kind in fixture["files"]}
        if "native" in entry["containers"]:
            mkv, native = entry["containers"]["mkv"], entry["containers"]["native"]
            same = [t["pts"] for t in mkv["video_tracks"]] == [t["pts"] for t in native["video_tracks"]]
            check(same, "%s native %s has the same presentation times as the MKV" % (fixture["id"], native["format"]))
            check(mkv["selected_samples"] == native["selected_samples"],
                  "%s native and MKV give the same sampling expectations" % fixture["id"])
        if fixture.get("equal_pts_attempt"):
            entry["equal_pts"] = equal_pts(fixture, entry["containers"]["mkv"])
        manifest["fixtures"].append(entry)

    fx = {f["id"]: f for f in manifest["fixtures"]}
    sel = lambda fid: next(t for t in fx[fid]["containers"]["mkv"]["video_tracks"]
                           if t["index"] == fx[fid]["containers"]["mkv"]["selected_video_index"])
    b = fx["B"]["containers"]["mkv"]["selected_samples"]
    check([s["result"] for s in b["every_1_second_from_clip_zero"]] == fx["B"]["intended"]["expectations"]["every_1_s_results"],
          "B selected track sampled at 0,1,2,3,4 s gives gap, 1, 1, 2, endpoint excluded")
    check(b["every_2nd_frame_ordinals"] == [0, 2], "B selected track every second frame gives 0, 2")
    f28 = samples(sel("F28"), 10)
    fx["F28"]["containers"]["mkv"]["selected_samples"].update(f28)
    check([s["result"] for s in f28["every_10_seconds_from_clip_zero"]] == [0, 10, 20],
          "28-frame every 10 s from clip zero gives ordinals 0, 10, 20 (28 s endpoint not reached)")
    check(sel("F28")["ordinals"][-1] == 27 and instant(sel("F28"), 28000) == "endpoint_excluded",
          "28-frame last ordinal is 27 and the 28 s endpoint resolves to no picture")
    cut = sel("CUT20")
    check(len(cut["pictures"]) == 20, "cut fixture has 20 pictures (scenes 0-9 and 10-19 by authored background)")

    os.makedirs(os.path.join(run_dir, "verify"), exist_ok=True)
    controls(run_dir, manifest, positives, negatives, patch_pass, patch_fail, bin_dir)
    marker_cols = ["path", "track", "ordinal", "width", "height", "label"]
    patch_cols = ["path", "label", "name", "x", "y", "w", "h", "r", "g", "b", "tolerance"]
    write_tsv(os.path.join(run_dir, "verify", "expect.tsv"), marker_cols, positives)
    write_tsv(os.path.join(run_dir, "verify", "reject.tsv"), marker_cols, negatives)
    write_tsv(os.path.join(run_dir, "verify", "patches-expect.tsv"), patch_cols, patch_pass)
    write_tsv(os.path.join(run_dir, "verify", "patches-reject.tsv"), patch_cols, patch_fail)
    manifest["verification"] = {"expect_tsv": "verify/expect.tsv", "reject_tsv": "verify/reject.tsv",
                                "patches_expect_tsv": "verify/patches-expect.tsv",
                                "patches_reject_tsv": "verify/patches-reject.tsv",
                                "verifier": "scripts/tests/mkv-fixtures/MarkerVerifier.swift (bin/marker-verifier)"}
    for entry in manifest["fixtures"]:
        with open(os.path.join(run_dir, "manifests", "%s.json" % entry["id"]), "w") as f:
            json.dump({"schema": manifest["schema"], "marker_layout": manifest["marker_layout"],
                       "fixture": entry}, f, indent=2, ensure_ascii=False)
    with open(os.path.join(run_dir, "manifest.json"), "w") as f:
        json.dump(manifest, f, indent=2, ensure_ascii=False)
    print("%s manifest: %d checks failed; %d expected reads, %d negative controls, %d patch images, %d patch controls"
          % ("FAIL" if failures else "PASS", len(failures), len(positives), len(negatives),
             len({(r[0], r[1]) for r in patch_pass}), len({(r[0], r[1]) for r in patch_fail})))
    sys.exit(1 if failures else 0)


def equal_pts(fixture, container):
    """Record whether two distinct pictures really share one PTS in the finished file."""
    attempt = fixture["equal_pts_attempt"]
    track = container["video_tracks"][0]
    pts = to_ticks(attempt["pts_ms"], track["time_base"])
    sharing = [p["ordinal"] for p in track["pictures"] if p["pts"] == pts]
    decoded = track["decoded_frame_pts"].count(pts)
    reproduced = sharing == attempt["ordinals"] and decoded == len(sharing)
    result = {"outcome": "reproduced" if reproduced else "not_reproducible",
              "ordinals": sharing, "pts": pts, "time_base": track["time_base"],
              "packets_with_that_pts": len(sharing), "decoded_pictures_with_that_pts": decoded,
              "method": attempt["method"], "command": attempt["command"],
              "evidence": "ffprobe packet and frame PTS of the finished MKV; the marker verifier reads ordinals "
                          "%s as distinct pictures (verify/expect.tsv)" % sharing,
              "note": "both pictures span [%d, next distinct PTS); which one is on screen there is the player's "
                      "choice, so selection must key them by ordinal, not by time" % pts}
    if not reproduced:
        result["reason"] = ("the finished file has ordinals %s at PTS %d and %d decoded pictures there; "
                            "Matroska or the muxer did not keep two distinct pictures on one timestamp"
                            % (sharing, pts, decoded))
    check(reproduced, "EQPTS ordinals %s share PTS %d in the finished MKV and decode as %d distinct pictures (%s)"
          % (sharing, pts, decoded, result["outcome"]))
    return result


if __name__ == "__main__":
    try:
        main()
    except subprocess.CalledProcessError as e:
        sys.stderr.write("FAIL command exited %d: %s\n%s" % (e.returncode, " ".join(map(str, e.cmd)),
                         (e.stderr or b"").decode(errors="replace") if isinstance(e.stderr, bytes) else ""))
        sys.exit(1)
