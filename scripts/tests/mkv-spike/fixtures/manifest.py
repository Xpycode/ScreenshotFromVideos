#!/usr/bin/env python3
"""Describe the finished fixture containers and check them against intent.

Usage: manifest.py <run-dir>

Reads <run-dir>/fixtures-work/intent.json (written by generate.py), probes every
finished container with ffprobe, decodes every picture with ffmpeg into
<run-dir>/decoded/, and writes:
  <run-dir>/manifest.json             the fixture manifest consumed by later tasks
  <run-dir>/verify/expect.tsv         decoded pictures + positive controls (must read as listed)
  <run-dir>/verify/reject.tsv         negative controls (the marker verifier must reject them)
Exits 1 if any finished container differs from the authored intent.
Marker reading is left to the separate marker verifier; this script never reads pixels.
"""
import hashlib
import json
import os
import subprocess
import sys
from fractions import Fraction

FFMPEG = os.environ.get("FFMPEG", "/opt/homebrew/bin/ffmpeg")
FFPROBE = os.environ.get("FFPROBE", "/opt/homebrew/bin/ffprobe")
failures = []


def check(condition, message):
    print(("PASS " if condition else "FAIL ") + message)
    if not condition:
        failures.append(message)
    return condition


def ffprobe(path):
    out = subprocess.run([FFPROBE, "-v", "error", "-of", "json", "-show_format", "-show_streams",
                          "-show_packets", "-show_frames", path],
                         check=True, stdin=subprocess.DEVNULL, capture_output=True).stdout
    probe = json.loads(out)
    # With both -show_packets and -show_frames, ffprobe interleaves them in one list.
    mixed = probe.pop("packets_and_frames", [])
    probe["packets"] = [e for e in mixed if e.get("type") == "packet"]
    probe["frames"] = [e for e in mixed if e.get("type") == "frame"]
    return probe


def ffmpeg(*args):
    subprocess.run([FFMPEG, "-nostdin", "-y", "-hide_banner", "-loglevel", "error", *args],
                   check=True, stdin=subprocess.DEVNULL)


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


def describe_video(probe, stream, intended, decoded_dir, run_dir):
    idx, tb = stream["index"], stream["time_base"]
    packets = [p for p in probe["packets"] if p["stream_index"] == idx]
    frames = [f for f in probe["frames"] if f["stream_index"] == idx]
    decode_order = [{"decode_index": i, "pts": num(p.get("pts")), "dts_reported": num(p.get("dts")),
                     "duration": num(p.get("duration")), "keyframe": "K" in p.get("flags", ""),
                     "size": int(p["size"])} for i, p in enumerate(packets)]
    by_pts = sorted(decode_order, key=lambda p: p["pts"])
    # Display end of the last picture. Matroska stores it as the last block's
    # duration. MOV/MP4 sample durations are DTS deltas, so with reordering the
    # last-PTS sample's duration is not its display time; the track (edit) end is.
    if "matroska" in probe["format"]["format_name"]:
        end_pts_last, end_source = by_pts[-1]["pts"] + by_pts[-1]["duration"], "last PTS + block duration"
    else:
        end_pts_last = int(stream["start_pts"]) + int(stream["duration_ts"])
        end_source = "stream start_pts + duration_ts (track end)"
    frame_by_pts = {num(f.get("pts", f.get("best_effort_timestamp"))): f for f in frames}
    pictures = []
    for ordinal, p in enumerate(by_pts):
        end = by_pts[ordinal + 1]["pts"] if ordinal + 1 < len(by_pts) else end_pts_last
        frame = frame_by_pts.get(p["pts"], {})
        pictures.append({
            "ordinal": ordinal, "pts": p["pts"], "time_ms": ticks_to_ms(p["pts"], tb),
            "display_end_pts": end, "display_end_ms": ticks_to_ms(end, tb),
            "decode_index": p["decode_index"], "keyframe": p["keyframe"],
            "decoded_pict_type": frame.get("pict_type"),
            "expected_marker": {"track": intended["marker_track"], "ordinal": ordinal},
            "decoded_png": os.path.relpath(os.path.join(decoded_dir, "%04d.png" % ordinal), run_dir)})
    pts_decode = [p["pts"] for p in decode_order]
    reordered = [p["decode_index"] for p in decode_order
                 if any(q["pts"] > p["pts"] for q in decode_order[:p["decode_index"]])]
    return {
        "index": idx, "codec": stream["codec_name"], "profile": stream.get("profile"),
        "pix_fmt": stream.get("pix_fmt"), "width": stream["width"], "height": stream["height"],
        "time_base": tb, "role": intended["role"], "marker_track": intended["marker_track"],
        "title": stream.get("tags", {}).get("title"),
        "disposition": {"default": stream["disposition"]["default"],
                        "attached_pic": stream["disposition"]["attached_pic"]},
        "stream_start_time_reported": stream.get("start_time"),
        "first_pts": by_pts[0]["pts"], "display_end_pts": end_pts_last,
        "display_end_ms": ticks_to_ms(end_pts_last, tb), "display_end_source": end_source,
        "keyframe_ordinals": [pic["ordinal"] for pic in pictures if pic["keyframe"]],
        "reordering": {"decode_order_pts": pts_decode, "reordered": pts_decode != sorted(pts_decode),
                       "decode_indices_after_a_later_pts": reordered,
                       "b_frames_decoded": sum(1 for f in frames if f.get("pict_type") == "B")},
        "decoded_frame_pts": [num(f.get("pts", f.get("best_effort_timestamp"))) for f in frames],
        "pictures": pictures,
    }


def samples(track):
    """Plan task 2.2 expectations on the selected track: every whole second and every second frame."""
    pics = track["pictures"]
    end = track["display_end_ms"]
    seconds = []
    for s in range(0, int(end // 1000) + 1):
        t = s * 1000
        if t >= end:
            seconds.append({"t_s": s, "result": "endpoint_excluded"})
        elif t < pics[0]["time_ms"]:
            seconds.append({"t_s": s, "result": "gap"})
        else:
            hit = [p["ordinal"] for p in pics if p["time_ms"] <= t < p["display_end_ms"]]
            seconds.append({"t_s": s, "result": hit[0] if len(hit) == 1 else "gap"})
    return {"every_1_second_from_clip_zero": seconds,
            "every_2nd_frame_ordinals": [p["ordinal"] for p in pics][::2]}


def describe_container(run_dir, fixture, kind, rows):
    rel = fixture["files"][kind]
    path = os.path.join(run_dir, rel)
    probe = ffprobe(path)
    label = "%s/%s" % (fixture["id"], kind)
    streams = probe["streams"]
    videos = [s for s in streams if s["codec_type"] == "video" and not s["disposition"]["attached_pic"]]
    covers = [s for s in streams if s["codec_type"] == "video" and s["disposition"]["attached_pic"]]
    audios = [s for s in streams if s["codec_type"] == "audio"]
    container = {"kind": kind, "path": rel, "absolute_path": path, "sha256": sha256(path),
                 "size_bytes": os.path.getsize(path), "format": probe["format"]["format_name"],
                 "format_duration_s": probe["format"].get("duration"), "video_tracks": [],
                 "cover_art": None, "audio": None}
    check(len(videos) == len(fixture["video"]),
          "%s has %d moving-picture tracks (intended %d)" % (label, len(videos), len(fixture["video"])))
    for stream, intended in zip(videos, fixture["video"]):
        decoded = os.path.join(run_dir, "decoded", "%s-%s" % (fixture["id"], kind), "stream%d" % stream["index"])
        os.makedirs(decoded)
        # Independent full decode: every picture in presentation order, no frame-rate conversion.
        ffmpeg("-i", path, "-map", "0:%d" % stream["index"], "-fps_mode", "passthrough",
               "-enc_time_base:v", "1:1000", "-start_number", "0", os.path.join(decoded, "%04d.png"))
        track = describe_video(probe, stream, intended, decoded, run_dir)
        container["video_tracks"].append(track)
        name = "%s stream %d (marker track %d)" % (label, track["index"], track["marker_track"])
        tb = track["time_base"]
        want = [to_ticks(ms, tb) for ms in intended["pts_ms"]]
        got = [p["pts"] for p in track["pictures"]]
        check(None not in want, "%s authored times are exact in time base %s" % (name, tb))
        check(len(set(got)) == len(got), "%s has no collapsed (duplicate) PTS" % name)
        check(got == want, "%s PTS %s match authored %s" % (name, got, want))
        check(track["decoded_frame_pts"] == got,
              "%s decoder output %d pictures in PTS order" % (name, len(track["decoded_frame_pts"])))
        files = sorted(f for f in os.listdir(decoded) if f.endswith(".png"))
        check(len(files) == len(want), "%s decoded to %d PNGs (intended %d)" % (name, len(files), len(want)))
        check(track["display_end_pts"] == to_ticks(intended["display_end_ms"], tb),
              "%s display end %s ms (intended %d)" % (name, track["display_end_ms"], intended["display_end_ms"]))
        check((track["codec"], track["pix_fmt"], track["width"], track["height"]) == ("h264", "yuv420p", 320, 240),
              "%s is H.264 8-bit 4:2:0 320x240 (%s %s %s)" % (name, track["codec"], track["profile"], track["pix_fmt"]))
        check(track["disposition"]["default"] == (1 if intended["role"] == "default" else 0),
              "%s default flag %d for role %s" % (name, track["disposition"]["default"], intended["role"]))
        if fixture["expect_reordering"]:
            r = track["reordering"]
            check(r["reordered"] and r["b_frames_decoded"] > 0,
                  "%s decode order differs from presentation order (%d B-frames, %d packets after a later PTS)"
                  % (name, r["b_frames_decoded"], len(r["decode_indices_after_a_later_pts"])))
        for pic in track["pictures"]:
            rows.append((os.path.join(run_dir, pic["decoded_png"]), track["marker_track"], pic["ordinal"],
                         320, 240, "%s ordinal %d" % (name, pic["ordinal"])))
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
        ok = check(len(covers) == 1, "%s has one attached-picture (cover art) stream, excluded from selection" % label)
        if ok:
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

    if fixture["audio"]:
        intent = fixture["audio"]
        ok = check(len(audios) == 1, "%s has one audio track" % label)
        if ok:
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
    else:
        check(not audios, "%s is silent" % label)
    duration_ms = round(float(probe["format"]["duration"]) * 1000, 3)
    check(duration_ms == fixture["end_ms"], "%s container duration %s ms (intended %d)" % (label, duration_ms, fixture["end_ms"]))
    return container


def controls(run_dir, manifest, positives, negatives):
    """Positive controls the verifier must read, and negative ones it must reject."""
    ctl = os.path.join(run_dir, "verify", "controls")
    os.makedirs(ctl)
    a = manifest["fixtures"][0]["containers"]["mkv"]["video_tracks"][0]
    b_alt, b_def = manifest["fixtures"][1]["containers"]["mkv"]["video_tracks"]
    png = lambda track, n: os.path.join(run_dir, track["pictures"][n]["decoded_png"])
    # Positive: the lossless authored picture, and a 2x nearest-neighbour upscale
    # (the size a Retina screenshot of a cropped video surface would have).
    authored = os.path.join(ctl, "authored-A-ordinal-29.png")
    ffmpeg("-i", os.path.join(run_dir, "fixtures-work", "trackA", "0029.ppm"), "-update", "1", authored)
    positives.append((authored, 1, 29, 320, 240, "control: authored lossless A ordinal 29"))
    upscaled = os.path.join(ctl, "upscaled-2x-A-ordinal-12.png")
    ffmpeg("-i", png(a, 12), "-vf", "scale=640:480:flags=neighbor", "-update", "1", upscaled)
    positives.append((upscaled, 1, 12, 0, 0, "control: 2x upscaled A ordinal 12"))
    # Negative controls: right image, wrong expectation; and damaged or blank images.
    negatives.append((png(b_alt, 1), 3, 1, 320, 240, "wrong track: B alternate ordinal 1 offered as default track"))
    negatives.append((png(b_def, 1), 2, 1, 320, 240, "wrong track: B default ordinal 1 offered as alternate track"))
    negatives.append((png(a, 13), 1, 12, 320, 240, "adjacent frame: A ordinal 13 offered as held ordinal 12"))
    negatives.append((png(a, 28), 1, 29, 320, 240, "adjacent frame: A ordinal 28 offered as last ordinal 29"))
    negatives.append((png(b_def, 2), 3, 1, 320, 240, "adjacent frame: B default ordinal 2 offered as ordinal 1"))
    cover = os.path.join(run_dir, manifest["fixtures"][1]["containers"]["mkv"]["cover_art"]["decoded_png"])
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


def write_tsv(path, rows):
    with open(path, "w") as f:
        f.write("# path\ttrack\tordinal\twidth\theight\tlabel\n")
        for r in rows:
            f.write("\t".join(str(x) for x in r) + "\n")


def main():
    run_dir = os.path.abspath(sys.argv[1])
    with open(os.path.join(run_dir, "fixtures-work", "intent.json")) as f:
        intent = json.load(f)
    for sub in ("decoded", "verify"):
        if os.path.isdir(os.path.join(run_dir, sub)):
            subprocess.run(["rm", "-rf", os.path.join(run_dir, sub)], check=True)
    positives, negatives = [], []
    manifest = {"schema": "mkv-spike-fixtures/1", "run_dir": run_dir,
                "generator": "scripts/tests/mkv-spike/fixtures/generate.py",
                "tools": {"ffmpeg": subprocess.run([FFMPEG, "-version"], capture_output=True, text=True).stdout.split("\n")[0]},
                "marker_layout": intent["marker_layout"], "fixtures": []}
    for fixture in intent["fixtures"]:
        entry = {k: fixture[k] for k in ("id", "description", "end_ms")}
        entry["intended"] = {"video": fixture["video"], "audio": fixture["audio"], "cover_art": fixture["cover_art"]}
        entry["containers"] = {kind: describe_container(run_dir, fixture, kind, positives)
                               for kind in ("mkv", "native")}
        mkv, native = entry["containers"]["mkv"], entry["containers"]["native"]
        same = [[p["time_ms"] for p in t["pictures"]] for t in mkv["video_tracks"]] == \
               [[p["time_ms"] for p in t["pictures"]] for t in native["video_tracks"]]
        check(same, "%s native %s has the same presentation times as the MKV" % (fixture["id"], native["format"]))
        check(mkv["selected_samples"] == native["selected_samples"],
              "%s native and MKV give the same sampling expectations" % fixture["id"])
        manifest["fixtures"].append(entry)

    b = manifest["fixtures"][1]["containers"]["mkv"]["selected_samples"]
    check([s["result"] for s in b["every_1_second_from_clip_zero"]] == ["gap", 1, 1, 2, "endpoint_excluded"],
          "B selected track sampled at 0,1,2,3,4 s gives gap, 1, 1, 2, endpoint excluded")
    check(b["every_2nd_frame_ordinals"] == [0, 2], "B selected track every second frame gives 0, 2")

    os.makedirs(os.path.join(run_dir, "verify"), exist_ok=True)
    controls(run_dir, manifest, positives, negatives)
    write_tsv(os.path.join(run_dir, "verify", "expect.tsv"), positives)
    write_tsv(os.path.join(run_dir, "verify", "reject.tsv"), negatives)
    manifest["verification"] = {"expect_tsv": "verify/expect.tsv", "reject_tsv": "verify/reject.tsv",
                                "verifier": "scripts/tests/mkv-spike/fixtures/MarkerVerifier.swift"}
    with open(os.path.join(run_dir, "manifest.json"), "w") as f:
        json.dump(manifest, f, indent=2, ensure_ascii=False)
    print("%s manifest: %d checks failed; %d expected reads, %d negative controls"
          % ("FAIL" if failures else "PASS", len(failures), len(positives), len(negatives)))
    sys.exit(1 if failures else 0)


if __name__ == "__main__":
    try:
        main()
    except subprocess.CalledProcessError as e:
        sys.stderr.write("FAIL command exited %d: %s\n%s" % (e.returncode, " ".join(e.cmd),
                         (e.stderr or b"").decode(errors="replace") if isinstance(e.stderr, bytes) else ""))
        sys.exit(1)
