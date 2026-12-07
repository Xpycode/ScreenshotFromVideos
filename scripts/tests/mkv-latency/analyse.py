#!/usr/bin/env python3
"""Task 3.2 analysis of run-mkv-latency.sh output (stdlib only; run with python3 -I).

Reads OUT_DIR/raw/events-*.tsv (probe), OUT_DIR/raw/mpvlog/*.log (libmpv debug logs of trace runs) and
OUT_DIR/spike/*.out + trace-*.tsv (experiment-adapter reproduction), prints min/median/max tables.
Exit 1 if an expected input is missing or a probe recorded no first picture / no seek result.
"""
import collections
import glob
import os
import re
import statistics
import sys

out = sys.argv[1]
raw = os.path.join(out, "raw")
problems = []


def stats(values):
    v = sorted(values)
    if not v:
        return "n=0"
    return f"{statistics.median(v):7.1f}  ({v[0]:.1f}–{v[-1]:.1f}, n={len(v)})"


rows = []
for path in sorted(glob.glob(os.path.join(raw, "events-*.tsv"))):
    with open(path, encoding="utf-8") as f:
        header = f.readline().rstrip("\n").split("\t")
        for line in f:
            parts = line.rstrip("\n").split("\t")
            if len(parts) < len(header):
                parts += [""] * (len(header) - len(parts))
            r = dict(zip(header, parts))
            r["ms"] = float(r["ms"])
            r["abs_ns"] = int(r["abs_ns"])
            rows.append(r)
if not rows:
    print("no event files under", raw)
    sys.exit(1)

by_op = collections.defaultdict(list)
for r in rows:
    by_op[(r["label"], r["session"], r["op"])].append(r)


def mode_of(label):
    return label.rsplit("-", 2)[-2]


def find(evs, event, detail_re=None):
    for e in evs:
        if e["event"] == event and (detail_re is None or re.search(detail_re, e["detail"])):
            return e
    return None


# ---------------------------------------------------------------- first picture and seeks (fixtures)
print("=" * 100)
print("FIRST PICTURE (ms from controller init to the first picture published on the main actor)")
print("cold = first open in a fresh process (fixture A); warm = later opens in the same process (A, A, B, SILENT)")
first = collections.defaultdict(lambda: collections.defaultdict(list))
seeks = collections.defaultdict(lambda: collections.defaultdict(list))
phases = collections.defaultdict(lambda: collections.defaultdict(list))
for (label, session, op), evs in by_op.items():
    variant = evs[0]["variant"]
    if mode_of(label) != "latency":
        continue
    if op == "open" and session.startswith("open"):
        m = find(evs, "milestone.first-picture-published")
        if not m:
            problems.append(f"{label}/{session}: no first picture")
            continue
        kind = "cold" if session.startswith("open0") else "warm"
        first[variant][kind].append(m["ms"])
        # Phases from the controller's own log lines (timestamped on arrival).
        gen = find(evs, "log", r"^open generation")
        vid = find(evs, "log", r"^vid=")
        loaded = find(evs, "log", r"^file loaded")
        rendered = next((e for e in evs if e["event"] == "present.rendered" and "PICTURE" in e["detail"]), None)
        if gen and vid and loaded and rendered:
            p = phases[variant]
            p[f"{kind} 1 init: mpv_create+options+initialize+GL/render context+self-check"].append(gen["ms"])
            p[f"{kind} 2 loadfile -> on_preloaded hook answered (demuxer open, main-actor hop)"].append(vid["ms"] - gen["ms"])
            p[f"{kind} 3 hook -> FILE_LOADED drained (decoder + hwdec open)"].append(loaded["ms"] - vid["ms"])
            p[f"{kind} 4 FILE_LOADED -> first render returned (decode, VO reconfig, shaders, dither, render)"].append(rendered["ms"] - loaded["ms"])
            p[f"{kind} 5 render returned -> published on main actor"].append(m["ms"] - rendered["ms"])
    elif op.startswith("seek#") and session in ("seeks-A", "seeks-B"):
        m = find(evs, "milestone.target-published")
        if not m:
            problems.append(f"{label}/{session}/{op}: target never published")
            continue
        seeks[variant][session].append(m["ms"])
        hit = re.search(r"seq=(\d+)", m["detail"]).group(1)
        r = next((e for e in evs if e["event"] == "present.rendered" and f"seq={hit} " in e["detail"] + " "), None)
        if r:
            phases[variant][f"seek {session[-1]} a seek call -> render returned"].append(r["ms"])
            phases[variant][f"seek {session[-1]} b render returned -> published"].append(m["ms"] - r["ms"])

per_target = collections.defaultdict(list)
for (label, session, op), evs in by_op.items():
    if mode_of(label) == "latency" and session == "seeks-A" and op.startswith("seek#"):
        m = find(evs, "milestone.target-published")
        if m:
            per_target[(evs[0]["variant"], int(op[5:]))].append(m["ms"])
KEYFRAMES_A = [0, 12, 24]  # fixture A's keyframe ordinals (manifest keyframe_ordinals)

for variant in sorted(first):
    print(f"\n  variant {variant}")
    for kind in ("cold", "warm"):
        print(f"    first picture {kind:4}: {stats(first[variant][kind])}")
    for s in ("seeks-A", "seeks-B"):
        print(f"    seek {s[-1]} (to keyed picture): {stats(seeks[variant][s])}")

print("\nSEEK ON FIXTURE A BY TARGET (median ms over runs; pictures from the preceding keyframe = target - keyframe + 1)")
for variant in sorted({v for v, _ in per_target}):
    cells = []
    for t in sorted({t for v, t in per_target if v == variant}):
        kf = max(k for k in KEYFRAMES_A if k <= t)
        cells.append(f"#{t}({t - kf + 1}):{statistics.median(per_target[(variant, t)]):.0f}")
    print(f"  {variant:22} " + " ".join(cells))

print("\nPHASES (median (min–max) ms, from the controller's log lines and render/publish stamps)")
for variant in sorted(phases):
    print(f"\n  variant {variant}")
    for name in sorted(phases[variant]):
        print(f"    {name:95} {stats(phases[variant][name])}")

# ---------------------------------------------------------------- libmpv internal milestones (trace runs)
MILESTONES = [
    ("loadfile command", r"Run command: loadfile"),
    ("demuxer: Matroska detected", r"Detected file format"),
    ("on_preloaded hook run", r"Running hook: main/on_preloaded"),
    ("decoder: opening h264", r"Opening decoder h264"),
    ("decoder: requesting hw pixfmt / sw", r"Requesting pixfmt|Using software decoding"),
    ("decoder: selected (VT session made if hw)", r"Selected decoder: h264"),
    ("first decoded picture format known", r"Using hardware decoding|Decoder format:"),
    ("VO configured", r"VO: \[libmpv\]"),
    ("renderer: dither setup", r"Dither to"),
    ("first frame shown (vo_wait_frame done)", r"first video frame after restart shown"),
]
SEEK_MILESTONES = [
    ("seek command", r"Run command: seek"),
    ("demuxer seek done", r"\] seek done"),
    ("decoder reset ('Reinit context')", r"Reinit context"),
    ("first decoded picture after seek", r"Decoder format:"),
    ("target frame shown (vo_wait_frame done)", r"first video frame after restart shown"),
    ("playback restart complete", r"playback restart complete"),
]
line_re = re.compile(r"^\[\s*([0-9.]+)\]\[(\w)\]\[([^\]]+)\] (.*)$")


def mpv_lines(path):
    with open(path, encoding="utf-8", errors="replace") as f:
        for line in f:
            m = line_re.match(line.rstrip("\n"))
            if m:
                yield float(m.group(1)), m.group(4)


print("\n" + "=" * 100)
print("LIBMPV INTERNAL TIMELINE (trace runs: libmpv debug log, aligned on the loadfile command; ms from the op start)")
trace_logs = sorted(glob.glob(os.path.join(raw, "mpvlog", "*.log")))
seek_internal = collections.defaultdict(lambda: collections.defaultdict(list))
for path in trace_logs:
    base = os.path.basename(path)[:-4]
    label = next((l for l in {r["label"] for r in rows} if base.startswith(l + "-")), None)
    if not label or mode_of(label) not in ("latency", "clips"):
        continue
    session = base[len(label) + 1:]
    open_evs = by_op.get((label, session, "open"))
    if not open_evs:
        continue
    gen = find(open_evs, "log", r"^open generation")
    lines = list(mpv_lines(path))
    lf = next((t for t, text in lines if "Run command: loadfile" in text), None)
    if gen is None or lf is None:
        continue
    offset_ns = gen["abs_ns"] - int(lf * 1e9)  # mpv clock -> harness clock (error <= ~1 ms)
    t0 = open_evs[0]["abs_ns"] - int(open_evs[0]["ms"] * 1e6)
    if session.startswith("open") or session.startswith("clip"):
        print(f"\n  {label} {session} (first picture published at {find(open_evs, 'milestone.first-picture-published')['ms']:.1f} ms)")
        for name, pat in MILESTONES:
            t = next((t for t, text in lines if re.search(pat, text)), None)
            if t is not None:
                print(f"    {name:45} {(t * 1e9 + offset_ns - t0) / 1e6:8.1f}")
    # Seeks: each "Run command: seek" starts a block until the next one.
    seek_blocks = [i for i, (t, text) in enumerate(lines) if "Run command: seek" in text]
    seek_ops = sorted((k for k in by_op if k[0] == label and k[1] == session and k[2].startswith("seek#")),
                      key=lambda k: by_op[k][0]["abs_ns"])
    for n, i in enumerate(seek_blocks):
        if n >= len(seek_ops):
            break
        evs = by_op[seek_ops[n]]
        call = find(evs, "harness.seek-call")
        end = seek_blocks[n + 1] if n + 1 < len(seek_blocks) else len(lines)
        block = lines[i:end]
        rel = {}
        for name, pat in SEEK_MILESTONES:
            t = next((t for t, text in block if re.search(pat, text)), None)
            if t is not None:
                rel[name] = (t * 1e9 + offset_ns - call["abs_ns"]) / 1e6
        for name, v in rel.items():
            seek_internal[(label, session)][name].append(v)
for key in sorted(seek_internal):
    print(f"\n  {key[0]} seeks in {key[1]} (ms after the seek call; median (min–max) over its seeks)")
    for name, _ in SEEK_MILESTONES:
        if seek_internal[key][name]:
            print(f"    {name:45} {stats(seek_internal[key][name])}")

# ---------------------------------------------------------------- larger clips
print("\n" + "=" * 100)
print("1080p30 SYNTHETIC CLIPS (ffmpeg testsrc2, libx264 veryfast, B-frames 2; GOP 2 s or 20 s)")
clip = collections.defaultdict(lambda: collections.defaultdict(list))
cpu = collections.defaultdict(lambda: collections.defaultdict(list))
for (label, session, op), evs in by_op.items():
    if mode_of(label) != "clips":
        continue
    variant = evs[0]["variant"]
    if op == "open":
        m = find(evs, "milestone.first-picture-published")
        if m:
            clip[(variant, session)]["first picture (process's first open)" if "gop2s" in session else "first picture (2nd open)"].append(m["ms"])
    elif op.startswith("seek#"):
        m = find(evs, "milestone.target-published")
        if m:
            clip[(variant, session)][op].append(m["ms"])
    c = find(evs, "cost.cpu-seconds")
    if c:
        sec, pics = c["detail"].split(" pictures=")
        cpu[(variant, session)]["cpu"].append(float(sec))
        cpu[(variant, session)]["pictures"].append(float(pics))
for key in sorted(clip):
    print(f"\n  variant {key[0]}  {key[1]}")
    for name in sorted(clip[key], key=lambda s: (not s.startswith("first"), int(s[5:]) if s.startswith("seek#") else 0)):
        print(f"    {name:40} {stats(clip[key][name])}")
    if key in cpu:
        print(f"    {'3 s play at 1x: process CPU seconds':40} {stats(cpu[key]['cpu'])}")
        print(f"    {'3 s play at 1x: distinct pictures':40} {stats(cpu[key]['pictures'])}")

# ---------------------------------------------------------------- the app's own open path before the player
print("\n  app open path (MKVBackend.openClip = FFmpeg probe; MKVClip.frameIndex = full index scan), ms from start")
app = collections.defaultdict(list)
for r in rows:
    if r["event"] in ("app.backend-openClip", "app.frameIndex-built"):
        app[(r["session"], r["event"])].append(r["ms"])
for key in sorted(app):
    print(f"    {key[0]:28} {key[1]:24} {stats(app[key])}")

# ---------------------------------------------------------------- pacing
print("\n" + "=" * 100)
print("PACING (each distinct picture while playing: actual ms since the previous one vs PTS distance / rate;")
print("the first transition is timed from the play call)")
pacing = collections.defaultdict(lambda: collections.defaultdict(list))
for (label, session, op), evs in by_op.items():
    if mode_of(label) != "pacing" or not op.startswith("play"):
        continue
    variant = evs[0]["variant"]
    rate = float(op[4:-1])
    call = find(evs, "harness.play-call")
    prev_t, prev_pts = call["ms"], None
    # The paused picture before play: the last published key in the preceding seek op.
    seek_evs = by_op.get((label, session, "seek#0"), [])
    for e in seek_evs:
        mm = re.search(r"pts=(-?\d+) paused", e["detail"])
        if e["event"] == "present.rendered" and mm:
            prev_pts = int(mm.group(1))
    n = 0
    for e in evs:
        if e["event"] != "present.rendered" or "paused=false" not in e["detail"]:
            continue
        mm = re.search(r"pts=(-?\d+) paused", e["detail"])
        if not mm:
            continue
        pts = int(mm.group(1))
        if prev_pts is not None and pts == prev_pts:
            continue
        n += 1
        expected = (pts - prev_pts) / rate if prev_pts is not None else float("nan")
        pacing[(variant, session)][f"{n:02d} {prev_pts}->{pts} (want {expected:.0f})"].append(e["ms"] - prev_t)
        prev_t, prev_pts = e["ms"], pts
for key in sorted(pacing):
    if not key[1].startswith(("pace-B", "pace-F28")):
        continue
    print(f"\n  variant {key[0]}  {key[1]}")
    for name in sorted(pacing[key])[:6]:
        print(f"    {name:40} {stats(pacing[key][name])}")
worst = collections.defaultdict(lambda: collections.defaultdict(list))
for key, d in pacing.items():
    for name, vals in d.items():
        want = float(re.search(r"want (-?[0-9.]+|nan)", name).group(1))
        if want == want:
            for v in vals:
                worst[key[0]][key[1]].append(abs(v - want))
print("\n  worst |actual - want| per session over all runs (ms)")
for variant in sorted(worst):
    print(f"    {variant:28} " + "  ".join(f"{s[5:]}={max(v):.0f}" for s, v in sorted(worst[variant].items())))

# Audio clock against the picture (poll runs).
polls = [r for r in rows if r["event"] == "poll" and r["session"] == "pace-B-1.0x"]
if polls:
    print("\n  audio clock when each new picture appeared (poll runs, B at 1x): audio-pts sampled within 6 ms")
    for label in sorted({r["label"] for r in polls}):
        evs = by_op[(label, "pace-B-1.0x", "play1.0x")]
        pr = [r for r in polls if r["label"] == label]
        start = next((r for r in pr if "audio-pts=na" not in r["detail"]), None)
        if start:
            print(f"    {label}: audio first reported {start['ms']:.0f} ms after play at {re.search(r'audio-pts=([0-9.]+)', start['detail']).group(1)} s")
        for e in evs:
            if e["event"] == "present.rendered" and "paused=false" in e["detail"] and "SAME" not in e["detail"]:
                near = min(pr, key=lambda r: abs(r["ms"] - e["ms"]))
                a = re.search(r"audio-pts=([0-9.na]+)", near["detail"]).group(1)
                print(f"      picture {re.search(r'tagpts=([0-9.]+)', e['detail']).group(1)} s at {e['ms']:.0f} ms; audio-pts {a}")

# ---------------------------------------------------------------- spike reproduction
print("\n" + "=" * 100)
print("EXPERIMENT ADAPTER REPRODUCTION (scripts/tests/mkv-spike/player/mkv_player.c unchanged, hx_cli loops)")
spike = collections.defaultdict(lambda: collections.defaultdict(list))
for path in sorted(glob.glob(os.path.join(out, "spike", "*.out"))):
    variant = os.path.basename(path).rsplit("-", 1)[0]
    with open(path, encoding="utf-8") as f:
        for line in f:
            p = line.rstrip("\n").split("\t")
            if p[0] == "first-picture":
                spike[variant]["open call (ms)"].append(float(p[2].split("=")[1]))
                spike[variant]["first picture (ms)"].append(float(p[3].split("=")[1]))
            elif p[0] == "seek":
                spike[variant][f"seek {p[1]} (ms)"].append(float(p[3].split("=")[1]))
                spike[variant]["vo drops after seek"].append(float(p[5].split("=")[1]))
    trace = path[:-4] + ".trace.tsv"
    if os.path.exists(trace):
        with open(trace, encoding="utf-8") as f:
            for line in f:
                p = line.rstrip("\n").split("\t")
                if len(p) == 3 and p[1] == "get_property":
                    us = float(p[2].split("dur_us=")[1])
                    if us > 1000:
                        spike[variant]["get_property calls >1 ms (ms each)"].append(us / 1000)
for variant in sorted(spike):
    print(f"\n  {variant}")
    for name in sorted(spike[variant]):
        print(f"    {name:40} {stats(spike[variant][name])}")

if problems:
    print("\nPROBLEMS:")
    for p in problems:
        print("  " + p)
    sys.exit(1)
