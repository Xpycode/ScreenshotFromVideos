"""Test-harness side of task 2.2. The reader/driver never import this: only here are the fixture
manifest and the pixel-marker verifier consulted.

  cases.py generate <manifest.json> <run-dir>   write cases/script.txt and cases/expect.json
  cases.py evaluate <manifest.json> <run-dir> <verifier> <driver-exit>   compare results, run verifier, print PASS/FAIL

Exit status of evaluate: 0 when every case passed, 1 otherwise.
"""
import hashlib
import json
import os
import shlex
import subprocess
import sys

MS = "/1000"


def load(manifest):
    with open(manifest, encoding="utf-8") as f:
        return json.load(f)


def selected(fixture):
    mkv = fixture["containers"]["mkv"]
    sel = mkv["selected_video_index"]
    track = next(t for t in mkv["video_tracks"] if t["index"] == sel)
    other = [t for t in mkv["video_tracks"] if t["index"] != sel]
    return mkv, sel, track, other


def tb_of(track):
    n, d = track["time_base"].split("/")
    return int(n), int(d)


def picture_at(track, t_ms):
    """Expected ordinal for a clip instant (ms), from the manifest's own picture table: pts <= t < display end."""
    for p in track["pictures"]:
        if p["pts"] <= t_ms < p["display_end_pts"]:
            return p["ordinal"]
    if t_ms >= track["display_end_pts"]:
        return "ERR_AT_OR_AFTER_END"
    return "ERR_LEADING_GAP"


def build(manifest, run):
    cases, script = [], []

    def add(line):
        script.append(line)

    def ok_read(label, fx, track, ordinal, extra=""):
        p = track["pictures"][ordinal]
        n, d = tb_of(track)
        add("read %s ordinal=%d pts=%d tb=%d/%d%s" % (label, ordinal, p["pts"], n, d, extra))
        cases.append({"label": label, "status": "OK", "stream": track["index"], "ordinal": ordinal, "pts": p["pts"],
                      "tb": "%d/%d" % (n, d), "clip_pts": p["pts"], "w": track["width"], "h": track["height"],
                      "marker": p["expected_marker"]})

    def err_read(label, status, ordinal, pts, tb, extra=""):
        add("read %s ordinal=%d pts=%d tb=%s%s" % (label, ordinal, pts, tb, extra))
        cases.append({"label": label, "status": status})

    gen = 0
    m = load(manifest)
    for fx in m["fixtures"]:
        fid = fx["id"]
        mkv, sel, track, other = selected(fx)
        n, d = tb_of(track)
        tb = "%d/%d" % (n, d)
        pics = track["pictures"]
        count = len(pics)
        gen += 1
        add("# ---- fixture %s, generation %d" % (fid, gen))
        add("open %d %s" % (gen, mkv["absolute_path"]))
        add("index")
        cases.append({"label": "index", "fixture": fid, "kind": "index", "gen": gen, "stream": sel,
                      "pictures": count, "first_pts": pics[0]["pts"], "end_pts": track["display_end_pts"],
                      "keyframes": len(track["keyframe_ordinals"]), "w": track["width"], "h": track["height"]})
        cases[-1]["label"] = "index"  # replaced with a fixture-specific label below
        cases[-1]["label"] = "%s-index" % fid
        # nonsequential order: last, first, held/adjacent, middle, repeat
        if fid == "A":
            order = [29, 0, 12, 13, 11, 24, 17, 3, 28, 1, 15, 12]
        else:
            order = [2, 0, 1, 2, 0]
        for i, o in enumerate(order):
            ok_read("%s-read%02d-o%d" % (fid, i, o), fx, track, o)
        # clip-relative instants: the manifest's own samples plus boundary instants around every picture edge
        samples = [int(s["t_s"] * 1000) for s in mkv["selected_samples"]["every_1_second_from_clip_zero"]]
        edges = []
        for p in pics:
            edges += [p["pts"] - 1, p["pts"]]
        edges += [track["display_end_pts"] - 1, track["display_end_pts"], track["display_end_pts"] + 1000]
        for t_ms in samples + [e for e in edges if e >= 0 and e not in samples]:
            label = "%s-at-%dms" % (fid, t_ms)
            add("at %s t=%d%s" % (label, t_ms, MS))
            exp = picture_at(track, t_ms)
            if isinstance(exp, str):
                cases.append({"label": label, "status": exp})
            else:
                p = pics[exp]
                cases.append({"label": label, "status": "OK", "stream": sel, "ordinal": exp, "pts": p["pts"], "tb": tb,
                              "clip_pts": p["pts"], "w": track["width"], "h": track["height"], "marker": p["expected_marker"]})
        # manifest-declared second samples must agree with the same table
        for s in mkv["selected_samples"]["every_1_second_from_clip_zero"]:
            want = s["result"]
            got = picture_at(track, int(s["t_s"] * 1000))
            mapped = {"gap": "ERR_LEADING_GAP", "endpoint_excluded": "ERR_AT_OR_AFTER_END"}.get(want, want)
            if got != mapped:
                cases.append({"label": "%s-manifest-sample-%s" % (fid, s["t_s"]), "status": "MANIFEST_DISAGREES_WITH_ITSELF"})
        # every second frame
        add("stride %s-stride step=2" % fid)
        for o in mkv["selected_samples"]["every_2nd_frame_ordinals"]:
            p = pics[o]
            cases.append({"label": "%s-stride-%03d" % (fid, o), "status": "OK", "stream": sel, "ordinal": o, "pts": p["pts"],
                          "tb": tb, "clip_pts": p["pts"], "w": track["width"], "h": track["height"], "marker": p["expected_marker"]})
        cases.append({"label": "%s-stride-set" % fid, "kind": "stride_set", "prefix": "%s-stride-" % fid,
                      "ordinals": mkv["selected_samples"]["every_2nd_frame_ordinals"]})
        # rejections: never a silent nearest frame
        p0 = pics[0]
        bad_stream = other[0]["index"] if other else sel + 1
        err_read("%s-rej-wrong-stream" % fid, "ERR_WRONG_TRACK", 0, p0["pts"], tb, " stream=%d" % bad_stream)
        err_read("%s-rej-wrong-fingerprint" % fid, "ERR_WRONG_TRACK", 0, p0["pts"], tb, " fp=1")
        err_read("%s-rej-wrong-size" % fid, "ERR_WRONG_TRACK", 0, p0["pts"], tb, " w=%d" % (track["width"] + 2))
        err_read("%s-rej-ordinal-high" % fid, "ERR_ORDINAL_RANGE", count, pics[-1]["pts"], tb)
        err_read("%s-rej-ordinal-neg" % fid, "ERR_ORDINAL_RANGE", -1, p0["pts"], tb)
        err_read("%s-rej-pts-off-by-one" % fid, "ERR_KEY_MISMATCH", 1, pics[1]["pts"] + 1, tb)
        err_read("%s-rej-pts-of-neighbour" % fid, "ERR_KEY_MISMATCH", 1, pics[0]["pts"], tb)
        err_read("%s-rej-timebase" % fid, "ERR_KEY_MISMATCH", 0, p0["pts"], "1/90000")
        err_read("%s-rej-stale-generation" % fid, "ERR_STALE_GENERATION", 0, p0["pts"], tb, " gen=%d" % (gen + 100))
        add("at %s-rej-at-wrong-stream t=1%s stream=%d" % (fid, MS, bad_stream))
        cases.append({"label": "%s-rej-at-wrong-stream" % fid, "status": "ERR_WRONG_TRACK"})
        # cancellation mid-decode, then a fresh request on the same reader
        last = count - 1
        if fid == "A":
            err_read("A-cancel-mid-decode", "ERR_CANCELLED", last, pics[last]["pts"], tb, " cancel_after=2")
            add("stats")
            cases.append({"label": "stats", "kind": "stats_open", "gen": gen})
            ok_read("A-after-cancel-last", fx, track, last)
            ok_read("A-after-cancel-first", fx, track, 0)

    # Replacing the clip releases the old generation; its generation can no longer publish.
    a = load(manifest)["fixtures"][0]
    b = load(manifest)["fixtures"][1]
    _, _, ta, _ = selected(a)
    mb, sb, tbk, _ = selected(b)
    add("# ---- replace clip: B generation 7 after A")
    add("open 6 %s" % a["containers"]["mkv"]["absolute_path"])
    add("open 7 %s" % mb["absolute_path"])
    n, d = tb_of(tbk)
    err_read("B-stale-after-replace", "ERR_STALE_GENERATION", 0, tbk["pictures"][0]["pts"], "%d/%d" % (n, d), " gen=6")
    # cancel mid-decode then unload immediately: nothing may stay open
    err_read("B-cancel-then-close", "ERR_CANCELLED", 2, tbk["pictures"][2]["pts"], "%d/%d" % (n, d), " cancel_after=2")
    add("close")
    cases.append({"label": "after-close", "kind": "stats_zero", "tag": "after-close"})
    add("ties-selftest")
    cases.append({"label": "ties-selftest", "kind": "selftest", "status": "OK"})
    return script, cases


def generate(manifest, run):
    script, cases = build(manifest, run)
    d = os.path.join(run, "cases")
    os.makedirs(d, exist_ok=True)
    with open(os.path.join(d, "script.txt"), "w", encoding="utf-8") as f:
        f.write("\n".join(script) + "\n")
    with open(os.path.join(d, "expect.json"), "w", encoding="utf-8") as f:
        json.dump(cases, f, indent=1)
    print("generated %d script lines, %d expectations" % (len(script), len(cases)))


def parse(path):
    results, infos, stats = {}, [], []
    with open(path, encoding="utf-8") as f:
        for line in f:
            kind, _, rest = line.rstrip("\n").partition(" ")
            if kind not in ("RESULT", "INFO", "STATS"):
                continue
            kv = {}
            for tok in shlex.split(rest):
                if "=" in tok:
                    k, _, v = tok.partition("=")
                    kv[k] = v
                elif kind == "STATS":
                    kv["tag"] = tok
            if kind == "RESULT":
                results[kv["label"]] = kv
            elif kind == "INFO":
                infos.append(kv)
            else:
                stats.append(kv)
    return results, infos, stats


def run_verifier(verifier, tsv_path, rows, mode):
    with open(tsv_path, "w", encoding="utf-8") as f:
        f.write("\n".join("\t".join(str(c) for c in r) for r in rows) + "\n")
    p = subprocess.run([verifier, mode, tsv_path], capture_output=True, text=True)
    return p.returncode, (p.stdout + p.stderr).strip()


def evaluate(manifest, run, verifier, driver_exit):
    cases = json.load(open(os.path.join(run, "cases", "expect.json"), encoding="utf-8"))
    results, infos, stats = parse(os.path.join(run, "results.txt"))
    out_dir = os.path.join(run, "png")
    vdir = os.path.join(run, "verify")
    os.makedirs(vdir, exist_ok=True)
    npass = nfail = 0
    peak = 0

    def report(ok, label, detail):
        nonlocal npass, nfail
        if ok:
            npass += 1
        else:
            nfail += 1
        print("%s %s: %s" % ("PASS" if ok else "FAIL", label, detail))

    report(driver_exit == 0, "driver-exit", "driver exited %s (nonzero = failed or leaked handles at exit)" % driver_exit)
    info_iter = iter(infos)
    for c in cases:
        label = c["label"]
        kind = c.get("kind")
        if kind == "index":
            i = next(info_iter, None)
            ok = (i is not None and int(i["stream"]) == c["stream"] and int(i["pictures"]) == c["pictures"] and
                  int(i["first_pts"]) == c["first_pts"] and int(i["end_pts"]) == c["end_pts"] and
                  int(i["keyframes"]) == c["keyframes"] and int(i["w"]) == c["w"] and int(i["h"]) == c["h"] and
                  int(i["tie_groups"]) == 0)
            report(ok, label, "info %s" % ({k: i[k] for k in ("stream", "pictures", "first_pts", "leading_gap_ticks", "clip_zero_pts", "end_pts", "end_source", "keyframes", "tie_groups")} if i else None))
        elif kind == "stride_set":
            got = sorted(int(k[len(c["prefix"]):]) for k in results if k.startswith(c["prefix"]) and k[len(c["prefix"]):].isdigit())
            report(got == c["ordinals"], label, "ordinals %s" % got)
        elif kind == "selftest":
            r = results.get(label)
            report(bool(r) and r["status"] == "OK", label, "tie ordering by decode order, tie groups=%s" % (r or {}).get("tie_groups"))
        elif kind == "stats_open":
            s = [x for x in stats if x.get("tag") == "now"]
            report(bool(s) and s[0]["format_ctx"] == "1" and s[0]["codec_ctx"] == "1" and s[0]["frames"] == "0" and
                   s[0]["packets"] == "0" and s[0]["buffers"] == "0", label, "after cancel, one reader open: %s" % (s[0] if s else None))
        elif kind == "stats_zero":
            s = [x for x in stats if x.get("tag") == c["tag"]]
            zero = bool(s) and all(s[0][k] == "0" for k in ("format_ctx", "codec_ctx", "frames", "packets", "sws_ctx", "buffers"))
            report(zero, label, "live handles after cancel+close: %s" % ({k: s[0][k] for k in s[0] if k != "tag"} if s else None))
        else:
            r = results.get(label)
            if r is None:
                report(False, label, "no result line")
                continue
            if r["status"] != c["status"]:
                report(False, label, "status %s, expected %s" % (r["status"], c["status"]))
                continue
            if c["status"] != "OK":
                if "png" in r:
                    report(False, label, "emitted a picture on a rejected request")
                else:
                    report(True, label, "rejected as %s, no picture" % r["status"])
                continue
            key_ok = (int(r["stream"]) == c["stream"] and int(r["ordinal"]) == c["ordinal"] and int(r["pts"]) == c["pts"] and
                      r["tb"] == c["tb"] and int(r["clip_pts"]) == c["clip_pts"] and int(r["w"]) == c["w"] and int(r["h"]) == c["h"])
            png = os.path.join(out_dir, label + ".png")
            if not key_ok or not os.path.isfile(png):
                report(False, label, "key %s (expected stream=%d ordinal=%d pts=%d tb=%s)" % (r, c["stream"], c["ordinal"], c["pts"], c["tb"]))
                continue
            peak = max(peak, int(r["peak_cache"]))
            mk = c["marker"]
            rc, text = run_verifier(verifier, os.path.join(vdir, label + ".tsv"),
                                    [(png, mk["track"], mk["ordinal"], c["w"], c["h"], label)], "expect")
            rc2, text2 = run_verifier(verifier, os.path.join(vdir, label + ".neg.tsv"),
                                      [(png, mk["track"], mk["ordinal"] + 1, c["w"], c["h"], label + " (adjacent must be rejected)")], "reject")
            detail = "stream=%s ordinal=%s pts=%s tb=%s clip=%s s peak_cache=%s marker(track=%d,ordinal=%d)" % (
                r["stream"], r["ordinal"], r["pts"], r["tb"], r["clip_s"], r["peak_cache"], mk["track"], mk["ordinal"])
            report(rc == 0 and rc2 == 0, label, detail + ("" if rc == 0 and rc2 == 0 else " verifier: %s | %s" % (text, text2)))
    # source files must be unchanged by reading
    m = load(manifest)
    for fx in m["fixtures"]:
        c = fx["containers"]["mkv"]
        h = hashlib.sha256(open(c["absolute_path"], "rb").read()).hexdigest()
        report(h == c["sha256"], "%s-source-sha256" % fx["id"], "unchanged after reading" if h == c["sha256"] else "MODIFIED")
    print("PEAK_CACHE_BYTES %d" % peak)
    print("TOTAL: %d PASS, %d FAIL" % (npass, nfail))
    return 0 if nfail == 0 else 1


if __name__ == "__main__":
    if sys.argv[1] == "generate":
        generate(sys.argv[2], sys.argv[3])
    elif sys.argv[1] == "evaluate":
        sys.exit(evaluate(sys.argv[2], sys.argv[3], sys.argv[4], int(sys.argv[5])))
    else:
        sys.exit(2)
