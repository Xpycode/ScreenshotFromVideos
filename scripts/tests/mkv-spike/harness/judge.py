#!/usr/bin/env python3
"""Task 3.1 judge (verifier side). Only this file and the 1.1 marker-verifier read pixel markers or the manifest.

For every Copy/Save action it checks, independently of what the harness says it did:
  * the screen image (headless: the latched surface; visible: a crop of an Atlas window screenshot),
    the pasteboard image as read back by a separate process (pbread) and the saved PNG reopened from disk
    all exist, all carry a readable marker, and all three agree on track and ordinal;
  * that marker equals the manifest's expected marker for the reported key (stream -> marker track,
    ordinal, integer PTS against the manifest's pictures), and `want=` when the script fixes the picture;
  * pasteboard and disk images have the full source dimensions from the manifest;
  * the pasteboard was replaced exactly once;
  * the selection is unambiguous: one row per action, a resolved key, an ordinal from one named source.
Refusals (expect=ERR_...) must carry that status, leave no file and leave the pasteboard unchanged (change count
and content). Background reads must match their requested ordinals with the surface key unchanged.

Usage:
  judge.py actions MANIFEST VERIFIER TABLE_OUT MODE:DIR [MODE:DIR ...]     MODE = headless | visible
  judge.py background MANIFEST VERIFIER CASE_DIR
  judge.py direct CASE_DIR ALLOWED_PREFIXES_FILE EXPECT    EXPECT = isolated | must-see:SUBSTRING
  judge.py fifo FIFO_TSV EXPECT_HITS(0|>0)
  judge.py images IMAGES_TXT BUNDLE_PREFIX
Exit 0 only if every judgement passed. Lines start with PASS, FAIL or INFO.
"""
import json
import os
import struct
import subprocess
import sys

FAILS = 0


def say(kind, msg):
    global FAILS
    if kind == "FAIL":
        FAILS += 1
    print(f"{kind}  {msg}", flush=True)


def png_size(path):
    with open(path, "rb") as f:
        head = f.read(24)
    if head[:8] != b"\x89PNG\r\n\x1a\n":
        return None
    return struct.unpack(">II", head[16:24])


def read_markers(verifier, paths):
    out = {}
    paths = [p for p in paths if p and os.path.exists(p)]
    for i in range(0, len(paths), 200):
        chunk = paths[i:i + 200]
        r = subprocess.run([verifier, "read", *chunk], capture_output=True, text=True)
        for line in r.stdout.splitlines():
            parts = line.split("\t")
            if len(parts) >= 3 and parts[1].startswith("track="):
                out[parts[0]] = (int(parts[1][6:]), int(parts[2][8:]))
            elif len(parts) >= 2:
                out[parts[0]] = None
    return out


def load_manifest(path):
    m = json.load(open(path))
    by_name = {}
    for fx in m["fixtures"]:
        for kind, c in fx["containers"].items():
            tracks = {}
            for t in c["video_tracks"]:
                pics = t["pictures"]
                if isinstance(pics, str):
                    pics = json.loads(pics)
                tracks[t["index"]] = {"marker_track": t["marker_track"], "width": t["width"], "height": t["height"],
                                      "time_base": t["time_base"], "pictures": pics}
            by_name[os.path.basename(c["path"])] = {"fixture": fx["id"], "kind": kind, "sha256": c["sha256"], "tracks": tracks}
    return by_name


def parse_table(path):
    rows, opens, header = [], {}, None
    for line in open(path, encoding="utf-8"):
        line = line.rstrip("\n")
        if not line:
            continue
        f = line.split("\t")
        if f[0] == "#open":
            gen = int(f[1].split("=")[1])
            opens[gen] = f[3]
            continue
        if f[0] == "action":
            header = f
            continue
        if header is None:
            continue
        rows.append(dict(zip(header, f)))
    return rows, opens


def resolver(mode, d):
    if mode == "headless":
        return (lambda a: os.path.join(d, f"{a}.screen.png"), lambda a: os.path.join(d, f"{a}.pasteboard.png"),
                lambda a: os.path.join(d, f"{a}.png"))
    return (lambda a: os.path.join(d, "screens", f"{a}.png"), lambda a: os.path.join(d, "pasteboard", f"{a}.png"),
            lambda a: os.path.join(d, "disk", f"{a}.png"))


def judge_actions(manifest, verifier, table_out, specs):
    man = load_manifest(manifest)
    out = open(table_out, "w")
    out.write("run\tcase\taction\tkind\texpect\tstatus\tkey(gen/stream/ordinal/pts)\tordinal_source\tscreen\tpasteboard\tdisk\t"
              "pb_count\tsize(pb/disk)\twant\tverdict\n")
    for spec in specs:
        mode, d = spec.split(":", 1)
        case = os.path.basename(d.rstrip("/")) if mode == "headless" else "visible-" + os.path.basename(d.rstrip("/"))
        table = os.path.join(d, "actions.tsv")
        if not os.path.exists(table):
            say("FAIL", f"{case}: no actions.tsv in {d}")
            continue
        rows, opens = parse_table(table)
        scr, pbf, dsk = resolver(mode, d)
        acts = [r for r in rows if r["kind"] in ("copy", "request-finish", "stale-key")]
        ids = {}
        for r in acts:
            ids.setdefault(r["action"], []).append(r)
        paths = []
        for r in acts:
            a = r["action"]
            paths += [scr(a), pbf(a), dsk(a)]
        baseline = os.path.join(d, "pasteboard", "_baseline.png")   # visible: pasteboard before the first action
        marks = read_markers(verifier, paths + [baseline])
        # pasteboard content before this table's first publication: "absent" (no image) or the baseline's marker
        last_pub = "absent" if not os.path.exists(baseline) else (marks.get(baseline) or "unreadable-image")
        for r in acts:
            a = r["action"]
            v = []
            ok = True

            def bad(msg):
                nonlocal ok
                ok = False
                v.append(msg)
            if len(ids[a]) > 1:
                keys = {(x["key_gen"], x["key_stream"], x["key_ordinal"], x["key_pts"]) for x in ids[a]}
                bad(f"ambiguous selection: {len(ids[a])} rows for one action ({len(keys)} distinct keys)")
            expect, status = r["expect"], r["status"]
            gen = int(r["key_gen"]) if r["key_gen"] not in ("-", "") else 0
            clip = opens.get(gen, "")
            fx = man.get(os.path.basename(clip))
            pbc = f"{r['pb_before']}->{r['pb_after']}"
            sizes = "-"
            if r["kind"] == "stale-key":
                if status == "ERR_READ" and "ERR_STALE_GENERATION" in r["error"]:
                    v.append("new reader refused the old generation's key with ERR_STALE_GENERATION")
                else:
                    bad(f"old key not refused as stale: {status} {r['error']}")
            elif expect != "OK":
                if status != expect:
                    bad(f"expected {expect}, got {status}")
                if os.path.exists(dsk(a)):
                    bad("a file was written although the action had to fail")
                if r["pb_before"] != r["pb_after"]:
                    bad(f"pasteboard replaced although the action had to fail ({pbc})")
                pm = (marks.get(pbf(a)) or "unreadable-image") if os.path.exists(pbf(a)) else "absent"
                if pm != last_pub:
                    bad(f"pasteboard content changed: holds {pm}, before the action it held {last_pub}")
                if ok:
                    v.append(f"refused before writing: {status} ({r['error'][:90]}); pasteboard still {last_pub}")
            else:
                if status != "OK":
                    bad(f"status {status}: {r['error']}")
                if r["resolved"] != "1" or r["key_ordinal"] in ("-", "") or r["ordinal_source"] in ("-", ""):
                    bad("ambiguous selection: OK without an established key and ordinal source")
                ko, ro = int(r["key_ordinal"] or -9), int(r["read_ordinal"] or -9)
                if ko != -1 and ko != ro:
                    bad(f"player ordinal {ko} differs from the reader's {ro}")
                if ko == -1 and not r["ordinal_source"].startswith("reader-index"):
                    bad("ordinal pending but not resolved by the reader's index")
                imgs = {"screen": scr(a), "pasteboard": pbf(a), "disk": dsk(a)}
                got = {}
                for name, p in imgs.items():
                    if not os.path.exists(p):
                        bad(f"missing {name} image {os.path.basename(p)}")
                        continue
                    mk = marks.get(p)
                    if mk is None:
                        bad(f"{name} image has no readable marker")
                    got[name] = mk
                vals = {x for x in got.values() if x is not None}
                if len(vals) > 1:
                    bad(f"screen/pasteboard/disk disagree: {got}")
                if fx is None:
                    bad(f"clip of generation {gen} not in the manifest: {clip}")
                else:
                    st = int(r["key_stream"])
                    tr = fx["tracks"].get(st)
                    if not tr:
                        bad(f"stream {st} not a manifest video track")
                    else:
                        if not (0 <= ro < len(tr["pictures"])):
                            bad(f"ordinal {ro} outside the manifest")
                        else:
                            pic = tr["pictures"][ro]
                            exp = (pic["expected_marker"]["track"], pic["expected_marker"]["ordinal"])
                            if int(r["key_pts"]) != pic["pts"]:
                                bad(f"key pts {r['key_pts']} is not the manifest pts {pic['pts']} of ordinal {ro}")
                            if r["tb"] != tr["time_base"]:
                                bad(f"time base {r['tb']} vs manifest {tr['time_base']}")
                            for name, mk in got.items():
                                if mk is not None and mk != exp:
                                    bad(f"{name} marker {mk} is not the key's expected marker {exp}")
                        sz = []
                        for name in ("pasteboard", "disk"):
                            p = imgs[name]
                            if os.path.exists(p):
                                s = png_size(p)
                                sz.append(f"{s[0]}x{s[1]}" if s else "?")
                                if s != (tr["width"], tr["height"]):
                                    bad(f"{name} size {s} is not the full source size {tr['width']}x{tr['height']}")
                        sizes = "/".join(sz)
                        if mode == "visible" and os.path.exists(imgs["screen"]):
                            s = png_size(imgs["screen"])
                            if s != (tr["width"], tr["height"]):
                                bad(f"screen crop size {s} (expected 1:1 crop {tr['width']}x{tr['height']})")
                if r["want"] not in ("-", ""):
                    w = int(r["want"])
                    if vals and next(iter(vals))[1] != w:
                        bad(f"want ordinal {w}, images show {vals}")
                try:
                    if int(r["pb_after"]) != int(r["pb_before"]) + 1:
                        bad(f"pasteboard change count {pbc}: not exactly one replacement")
                except ValueError:
                    bad(f"pasteboard change count unreadable {pbc}")
                if "held" in a and "released" not in a and r["barrier_was_held"] != "1":
                    bad("pair action expected the barrier held with a request pending")
                if ok:
                    last_pub = next(iter(vals)) if vals else last_pub
                    v.append(f"screen=pasteboard=disk={next(iter(vals)) if vals else '?'}")
            say("PASS" if ok else "FAIL", f"{case} {a}: {'; '.join(v)}")
            key = f"{r['key_gen']}/{r['key_stream']}/{r['key_ordinal']}/{r['key_pts']}"

            def mk(p):
                return "absent" if not os.path.exists(p) else (str(marks.get(p)) if marks.get(p) else "unreadable")
            out.write("\t".join([mode, case, a, r["kind"], expect, status, key, r["ordinal_source"], mk(scr(a)), mk(pbf(a)),
                                 mk(dsk(a)), pbc, sizes, r["want"], "PASS" if ok else "FAIL: " + "; ".join(v)]) + "\n")
    out.close()


def judge_background(manifest, verifier, d):
    p = os.path.join(d, "background.tsv")
    lines = [l.rstrip("\n").split("\t") for l in open(p, encoding="utf-8") if l.strip()]
    rows = [l for l in lines if l[0] == "bg"]
    summ = [l for l in lines if l[0] == "bg-summary"]
    if not rows or not summ:
        say("FAIL", f"background: no reads recorded in {p}")
        return
    files = [l[-1] for l in rows if l[-1] != "-"]
    marks = read_markers(verifier, files)
    for l in rows:
        o = int(l[1].split("=")[1])
        st = l[3].split("=")[1]
        f = l[-1]
        mk = marks.get(f)
        if st != "OK" or mk is None or mk[1] != o or png_size(f) != (320, 240):
            say("FAIL", f"background read ordinal {o}: status {st}, marker {mk}, size {png_size(f) if os.path.exists(f) else None}")
        else:
            say("PASS", f"background read ordinal {o}: marker {mk}, 320x240")
    for s in summ:
        kv = dict(x.split("=", 1) for x in s[2:] if "=" in x)
        a, b = kv["surface_seq"].split("->")
        ka, kb = kv["key_ordinal"].split("->")
        if a != b or ka != kb:
            say("FAIL", f"background reads moved the surface: seq {kv['surface_seq']}, key {kv['key_ordinal']}")
        else:
            say("PASS", f"player stayed on its picture during {kv['reads']} background reads: presentation #{a} unchanged, "
                        f"key ordinal {ka}, {kv['pumps_during']} pumps, {kv['renders_during']} renders")


def judge_direct(d, allowed_file, expect):
    allowed = [l.strip() for l in open(allowed_file) if l.strip() and not l.startswith("#")]
    tr = os.path.join(d, "trace.tsv")
    if not os.path.exists(tr):
        say("FAIL", f"{d}: no trace.tsv")
        return
    seen, writes, sockets, unexpected = [], [], [], []
    for l in open(tr, encoding="utf-8"):
        f = l.rstrip("\n").split("\t")
        if l.startswith("#") or f[0] == "kind":
            continue
        kind, path, modes = f[0], f[1], f[2]
        if kind == "vnode":
            seen.append(path)
            if "w" in modes:
                writes.append(path)
            if not any(path.startswith(a) for a in allowed):
                unexpected.append(path)
        elif kind == "socket":
            sockets.append(path)
    name = os.path.basename(d)
    inet = [s for s in sockets if not s.startswith("family=1 ")]
    if inet:
        say("FAIL", f"{name}: network sockets observed: {inet}")
    else:
        say("PASS", f"{name}: no network sockets (only AF_UNIX: {sorted(set(sockets))})")
    if expect == "isolated":
        if unexpected:
            say("FAIL", f"{name}: files outside the selected clip, output and system paths were open: {unexpected}")
        else:
            say("PASS", f"{name}: every open file was the selected clip, harness output or a system path ({len(set(seen))} paths)")
    else:
        needle = expect.split(":", 1)[1]
        if any(needle in p for p in seen):
            say("PASS", f"{name}: positive control: the trace saw the sidecar *{needle} opened")
        else:
            say("FAIL", f"{name}: positive control: sidecar *{needle} never seen; the trace cannot detect it")
    inside = [w for w in set(writes) if w.startswith(d.rstrip("/") + "/")]
    outside = sorted(set(writes) - set(inside))
    print(f"INFO  {name}: write-mode files: {len(inside)} inside the case output folder (logs, PNGs, atomic .partial files); "
          f"outside it: {outside if outside else 'none'}")
    if expect == "isolated" and any(not w.startswith(("/private/var/folders/", "/var/folders/")) for w in outside):
        say("FAIL", f"{name}: temporary or other writes outside the output folder: {outside}")


def judge_fifo(p, expect):
    hits = 0
    opened = []
    for l in open(p, encoding="utf-8"):
        f = l.rstrip("\n").split("\t")
        if f[0] == "HITS":
            hits = int(f[1])
        if f[0] == "OPENED":
            opened.append(os.path.basename(f[1]))
    if expect == "0":
        say("PASS" if hits == 0 else "FAIL", f"{os.path.dirname(p).split('/')[-1]}: FIFO sidecar detector hits {hits} (expected 0) {opened}")
    else:
        say("PASS" if hits > 0 else "FAIL", f"{os.path.dirname(p).split('/')[-1]}: positive control FIFO hits {hits} {opened}")


def judge_images(p, prefix):
    bad, bundled = [], []
    for l in open(p):
        l = l.strip()
        if not l:
            continue
        if l.startswith(prefix):
            bundled.append(os.path.basename(l))
        elif not (l.startswith("/usr/lib/") or l.startswith("/System/")):
            bad.append(l)
    if bad:
        say("FAIL", f"loaded images outside the bundle and the OS: {bad}")
    else:
        say("PASS", f"loaded images: {len(bundled)} from the bundle ({', '.join(sorted(bundled))}); all others /usr/lib or /System")


def main():
    if len(sys.argv) < 2:
        print(__doc__)
        return 2
    cmd = sys.argv[1]
    a = sys.argv[2:]
    if cmd == "actions":
        judge_actions(a[0], a[1], a[2], a[3:])
    elif cmd == "background":
        judge_background(a[0], a[1], a[2])
    elif cmd == "direct":
        judge_direct(a[0], a[1], a[2])
    elif cmd == "fifo":
        judge_fifo(a[0], a[1])
    elif cmd == "images":
        judge_images(a[0], a[1])
    else:
        print(__doc__)
        return 2
    return 1 if FAILS else 0


if __name__ == "__main__":
    sys.exit(main())
