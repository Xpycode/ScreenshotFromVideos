#!/usr/bin/env python3
"""Task 3.1 measurement report: summarises recorded timings and cache use. No thresholds are applied.
Usage: measure_report.py EVIDENCE_DIR   (reads cases/*/measurements.tsv, cases/*/actions.tsv, native-*.tsv)"""
import glob
import os
import statistics
import sys

ev = sys.argv[1]


def kv(fields):
    return {f.split("=", 1)[0]: f.split("=", 1)[1] for f in fields if "=" in f}


def med(xs):
    xs = [x for x in xs if x >= 0]
    return f"{statistics.median(xs):.1f}" if xs else "n/a"


def rng(xs):
    xs = [x for x in xs if x >= 0]
    return f"{min(xs):.1f}–{max(xs):.1f}" if xs else "n/a"


rows = []
first = {}
seeks = {}
for p in glob.glob(os.path.join(ev, "cases", "measure", "measurements.tsv")):
    for l in open(p):
        f = l.rstrip("\n").split("\t")
        d = kv(f)
        if f[0] == "first-picture":
            fx = "A" if "Fixture A" in f[3] else "B"
            first.setdefault((fx, d["index"]), []).append(float(d["first_picture_ms"]))
        elif f[0] == "seek":
            fx = f[1].split("-")[1]
            seeks.setdefault(fx, []).append(float(d["seek_to_new_picture_ms"]))
nat_first, nat_seek, nat_read = {}, {}, {}
for fx in ("A", "B"):
    p = os.path.join(ev, f"native-{fx}.tsv")
    if not os.path.exists(p):
        continue
    for l in open(p):
        f = l.rstrip("\n").split("\t")
        d = kv(f)
        if f[0] == "first-picture":
            nat_first.setdefault(fx, []).append(float(d["first_picture_ms"]))
        elif f[0] == "seek":
            nat_seek.setdefault(fx, []).append(float(d["seek_to_new_picture_ms"]))
        elif f[0] == "read":
            nat_read.setdefault(fx, []).append(float(d["ms"]))
reads, peaks = {}, []
for p in glob.glob(os.path.join(ev, "cases", "*", "actions.tsv")):
    hdr = None
    for l in open(p):
        f = l.rstrip("\n").split("\t")
        if f[0] == "action":
            hdr = f
            continue
        if not hdr or f[0].startswith("#"):
            continue
        r = dict(zip(hdr, f))
        if r.get("status") == "OK" and r.get("kind") == "copy":
            fx = "B" if r["key_stream"] == "1" else "A"
            reads.setdefault(fx, []).append(float(r["ms_read"]))
            peaks.append(int(r["peak_cache"]))
bg_peaks = []
for p in glob.glob(os.path.join(ev, "cases", "*", "background.tsv")):
    for l in open(p):
        f = l.rstrip("\n").split("\t")
        if f[0] == "bg":
            bg_peaks.append(int(kv(f)["peak"]))
rss = []
for p in glob.glob(os.path.join(ev, "cases", "*", "measurements.tsv")):
    for l in open(p):
        if l.startswith("process"):
            rss.append((os.path.basename(os.path.dirname(p)), int(kv(l.split("\t"))["max_rss_bytes"])))

print("# Task 3.1 measurements (M1 Max, native arm64; recorded only, no thresholds)\n")
print("Milliseconds, median (range). MKV: libmpv adapter, update-driven host, software decode, paused. Native: AVPlayer + "
      "AVPlayerItemVideoOutput (first picture / seek) and AVAssetImageGenerator with zero tolerance (single-picture read). "
      "The first native repetition includes framework warm-up; MKV repetitions run in one process too.\n")
print("| Measure | Fixture | MKV path | Native path (same content, .mov/.mp4) |")
print("|---|---|---|---|")
for fx in ("A", "B"):
    b = first.get((fx, "built"), [])
    s = first.get((fx, "suspended"), [])
    print(f"| Open to first picture, full index built at open | {fx} | {med(b)} ({rng(b)}), n={len(b)} | {med(nat_first.get(fx, []))} ({rng(nat_first.get(fx, []))}), n={len(nat_first.get(fx, []))} |")
    print(f"| Open to first picture, index suspended | {fx} | {med(s)} ({rng(s)}), n={len(s)} | n/a |")
    print(f"| Seek request to new picture presented | {fx} | {med(seeks.get(fx, []))} ({rng(seeks.get(fx, []))}), n={len(seeks.get(fx, []))} | {med(nat_seek.get(fx, []))} ({rng(nat_seek.get(fx, []))}), n={len(nat_seek.get(fx, []))} |")
    print(f"| Exact single-picture read for Copy (reader vs image generator) | {fx} | {med(reads.get(fx, []))} ({rng(reads.get(fx, []))}), n={len(reads.get(fx, []))} | {med(nat_read.get(fx, []))} ({rng(nat_read.get(fx, []))}), n={len(nat_read.get(fx, []))} |")
print()
print(f"Peak decoded-cache use of the FFmpeg reader: {max(peaks) if peaks else 'n/a'} bytes per Copy read "
      f"(max over {len(peaks)} reads), {max(bg_peaks) if bg_peaks else 'n/a'} bytes per background read. The player's own decoded "
      "frames live inside libmpv (not exposed); its host surface is two 320x240 RGBA buffers (614,400 bytes).")
print()
print("Process peak resident memory (getrusage, whole driver process incl. libmpv, OpenGL and two readers): " +
      ", ".join(f"{n} {v / 1048576:.1f} MiB" for n, v in sorted(rss)))
print()
print("Notes: (1) Native Fixture B has no first picture at time 0: its default track starts at 500 ms (leading gap), so "
      "AVPlayer delivers no picture there; the MKV path shows the 500 ms picture at open (mpv behaviour, 2.1/2.4). "
      "(2) The MKV seek figure is wall time from the seek command to the return of the render call that drew the new "
      "picture, with the 2.4 adapter's settings (hr-seek exact, BLOCK_FOR_TARGET_TIME on, update-driven host); "
      "the adapter's log shows the drawing render call returning about 210 ms after the seek even on these tiny clips; whether mpv delays the frame or the render call waits for its target time was not separated. It was "
      "not tuned or profiled in this spike. (3) Exact reads: the FFmpeg reader decodes from the preceding keyframe "
      "with a warm handle; AVAssetImageGenerator times include its own per-request setup.")
