#!/usr/bin/env python3
"""Verifier-side helpers for player/check.sh (task 2.1). Run with `python3 -I`.

compare   judge player-check output against the independent marker verifier and the fixture manifest.
stress    write a seeded random action script (overlapping seeks, holds, releases) for one fixture.

Only this tool and marker-verifier read pixel markers or the manifest. The adapter and driver never do.
"""
import csv
import json
import os
import re
import random
import subprocess
import sys


def load_manifest(path):
    with open(path, encoding="utf-8") as f:
        return json.load(f)


def container_for(manifest, clip_path):
    want = os.path.realpath(clip_path)
    for fx in manifest["fixtures"]:
        for c in fx["containers"].values():
            if os.path.realpath(c["absolute_path"]) == want:
                return fx["id"], c
    raise SystemExit(f"clip {clip_path} is not in the manifest")


def read_markers(verifier, pngs):
    """path -> (track, ordinal) or None when the verifier cannot read a marker."""
    out = {}
    pngs = list(pngs)
    for i in range(0, len(pngs), 200):
        chunk = pngs[i:i + 200]
        res = subprocess.run([verifier, "read", *chunk], capture_output=True, text=True)
        for line in res.stdout.splitlines():
            parts = line.split("\t")
            if len(parts) >= 3 and parts[1].startswith("track="):
                out[parts[0]] = (int(parts[1][6:]), int(parts[2][8:]))
            else:
                out[parts[0]] = None
    return out


def kv(cols):
    return {c.split("=", 1)[0]: c.split("=", 1)[1] for c in cols if "=" in c}


def parse_key(cols):
    """cols: 5 columns -> dict or None when UNRESOLVED."""
    if cols[0] == "UNRESOLVED":
        return None
    stream = int(cols[0].split("=")[1])
    ordinal = int(cols[1].split("=")[1])
    pts, num, den = (int(x) for x in cols[2].split("=")[1].split("/"))
    return {"stream": stream, "ordinal": ordinal, "pts": pts, "tb": (num, den),
            "clip_us": int(cols[3].split("=")[1]), "gen": int(cols[4].split("=")[1])}


def compare(argv):
    manifest_path, verifier, table_path = argv[0], argv[1], argv[2]
    case_dirs = argv[3:]
    manifest = load_manifest(manifest_path)
    fails = passes = controls_ok = controls_weak = unresolved_info = audited = 0
    table = []
    for d in case_dirs:
        name = os.path.basename(d.rstrip("/"))
        clip = None
        shots = []
        results_path = os.path.join(d, "results.tsv")
        if os.path.exists(results_path):
            for row in csv.reader(open(results_path, encoding="utf-8"), delimiter="\t"):
                if not row:
                    continue
                if row[0] == "#open":
                    clip = row[1]
                else:
                    shots.append(row)
        pres = [r for r in csv.reader(open(os.path.join(d, "presentations.tsv"), encoding="utf-8"), delimiter="\t") if r] \
            if os.path.exists(os.path.join(d, "presentations.tsv")) else []
        if clip is None:
            print(f"FAIL {name}: no clip opened (driver failed)")
            fails += 1
            continue
        fid, cont = container_for(manifest, clip)
        tracks = {t["index"]: t for t in cont["video_tracks"]}
        pngs = [s[16] for s in shots] + [p[8] for p in pres if p[2] != "UNRESOLVED"] + [p[7] for p in pres if p[2] == "UNRESOLVED"]
        markers = read_markers(verifier, pngs)

        def expected_matches(key, marker):
            """Reported key vs independently read marker, plus the manifest's PTS for that ordinal."""
            t = tracks.get(key["stream"])
            if t is None:
                return f"stream {key['stream']} is not a video track of the container"
            if marker is None:
                return "verifier cannot read the surface"
            if marker != (t["marker_track"], key["ordinal"]):
                return f"surface marker track {marker[0]} ordinal {marker[1]}, key says stream {key['stream']} (marker track {t['marker_track']}) ordinal {key['ordinal']}"
            pic = t["pictures"][key["ordinal"]]
            if key["pts"] != pic["pts"] or key["tb"] != (1, 1000):
                return f"key pts {key['pts']} tb {key['tb']}, manifest pts {pic['pts']} tb 1/1000"
            if key["clip_us"] != pic["pts"] * 1000:
                return f"clip time {key['clip_us']} us, manifest {pic['pts'] * 1000}"
            return None

        for s in shots:
            sid, expect, control, request = s[0], s[1], s[2], s[3]
            key = parse_key(s[5:10])
            naive = parse_key(s[10:15])
            marker = markers.get(s[16])
            mark_txt = f"track {marker[0]} ordinal {marker[1]}" if marker else "unreadable"
            if expect == "unresolved":
                ok = key is None
                verdict = "PASS" if ok else "FAIL"
                detail = f"expected the adapter to refuse; reason: {s[15]}" if ok else f"adapter reported ordinal {key['ordinal']} while it should refuse"
            else:
                if key is None:
                    verdict, detail = "FAIL", f"UNRESOLVED ({s[15]}); surface shows {mark_txt}"
                else:
                    why = expected_matches(key, marker)
                    verdict = "PASS" if why is None else "FAIL"
                    detail = f"reported stream {key['stream']} ordinal {key['ordinal']} pts {key['pts']}/{key['tb'][0]}/{key['tb'][1]} clip {key['clip_us'] // 1000} ms == surface {mark_txt}" if why is None else why
            want = re.search(r"want=(\d+)", s[17])
            if want and verdict == "PASS" and expect != "unresolved" and marker is not None and marker[1] != int(want.group(1)):
                verdict, detail = "FAIL", f"README promises ordinal {want.group(1)} but the surface shows ordinal {marker[1]}"
            print(f"{verdict} {name} {sid} [{request}] {detail}")
            if verdict == "PASS":
                passes += 1
            else:
                fails += 1
            if control == "naive-differs":
                if naive is not None and marker is not None and (tracks[naive['stream']]["marker_track"], naive["ordinal"]) != marker:
                    controls_ok += 1
                    print(f"CONTROL {name} {sid}: a core-clock-only key would say ordinal {naive['ordinal']}, surface shows ordinal {marker[1]} (the naive key is wrong, as expected)")
                else:
                    controls_weak += 1
                    print(f"CONTROL-WEAK {name} {sid}: the core-clock key happened to equal the surface this run")
            table.append((name, sid, request, "UNRESOLVED" if key is None else f"stream {key['stream']} ordinal {key['ordinal']} pts {key['pts']}", mark_txt, verdict))
        for p in pres:
            audited += 1
            unresolved = p[2] == "UNRESOLVED"
            if unresolved:
                unresolved_info += 1
                continue
            key = parse_key(p[2:7])
            marker = markers.get(p[8])
            why = expected_matches(key, marker)
            if why is not None:
                fails += 1
                print(f"FAIL {name} presentation {p[0]}: {why} ({p[9]})")
            else:
                passes += 1
    with open(table_path, "w", encoding="utf-8") as f:
        f.write("case\taction\trequest\treported key\tsurface marker (verifier)\tverdict\n")
        for r in table:
            f.write("\t".join(r) + "\n")
    print(f"TOTAL pass={passes} fail={fails} presentations-audited={audited} (unresolved-by-adapter={unresolved_info}) "
          f"controls-discriminating={controls_ok} controls-weak={controls_weak}")
    return 1 if fails else 0


def stress(argv):
    out, clip, seed, mode = argv[0], argv[1], int(argv[2]), argv[3]
    rnd = random.Random(seed)
    ms = [0, 33, 100, 400, 1200, 2399, 2400, 2433, 2900, 2867] if "Fixture A" in clip else [0, 499, 500, 1000, 2999, 3000, 3999]
    lines = [f"open {clip}", "settle", "mode " + ("always" if mode == "always" else "update")]
    for _ in range(6):
        if mode == "hold" and rnd.random() < 0.5:
            lines.append("hold")
        lines.append(f"seek {rnd.choice(ms)}")
        gap = rnd.choice([0, 5, 20, 50, 100, 150, 200, 250, 300])
        lines.append(f"{'sleep' if mode == 'hold' else 'pump'} {gap if gap else 1}")
        if mode == "hold" and rnd.random() < 0.5:
            lines += ["release", f"pump {rnd.choice([1, 10, 50])}"]
    lines += ["release", "settle", "close"]
    with open(out, "w", encoding="utf-8") as f:
        f.write("\n".join(lines) + "\n")
    return 0


if __name__ == "__main__":
    cmd = sys.argv[1]
    sys.exit({"compare": compare, "stress": stress}[cmd](sys.argv[2:]))
