#!/bin/bash
# Plan task 1.3: build the production direct-MKV fixture set, its manifests and
# the independent marker verifier into <run-dir>, then prove that
#   - every finished container matches the authored intent (manifest.py),
#   - every decoded picture and every format/pasteboard control carries the
#     expected track and ordinal marker, and the colour patches are in tolerance,
#   - the negative controls are rejected (wrong track, adjacent frame, equal-PTS
#     neighbour, cover art, blank, scaled, damaged, mis-oriented, wrong colours),
#   - a second, independent generation is byte-identical (SHA-256 per fixture).
# Exits nonzero on any mismatch.
#
# Usage: check.sh <run-dir>     (absolute path; created if missing; e.g. build/mkv-fixtures/run-<stamp>)
# Outputs in <run-dir>:
#   Prüfung clips/            the fixtures (path deliberately has a space and non-ASCII)
#   manifest.json             all fixtures; manifests/<ID>.json one per fixture
#   decoded/                  every picture decoded by ffmpeg (display orientation), PNG, named by ordinal
#   verify/                   expect/reject/patch lists, controls, verifier results, sha256.txt
#   rerun/                    the second generation used for the determinism check
#   bin/                      marker-verifier and pasteboard-dump
# Developer-only tools: Homebrew ffmpeg/ffprobe (libx264, libx265) and cwebp,
# python3, swiftc, /usr/bin/sips. No GUI, no network, no pasteboard access.
set -euo pipefail
[[ $# == 1 && $1 == /* ]] || { echo 'Usage: check.sh <absolute-run-dir>' >&2; exit 2; }
here="$(cd "$(dirname "$0")" && pwd)"
run="$1"
mkdir -p "$run/bin"
export PATH="/opt/homebrew/bin:$PATH"
scratch="$(mktemp -d "${TMPDIR:-/tmp}/mkv-fixtures.XXXXXX")"
trap 'rm -rf "$scratch"' EXIT

echo "== tools"
for tool in ffmpeg ffprobe cwebp python3 swiftc /usr/bin/sips; do
    command -v "$tool" > /dev/null || { echo "FAIL missing tool: $tool" >&2; exit 1; }
done
ffmpeg -hide_banner -version | head -1
ffmpeg -hide_banner -encoders 2> /dev/null | grep -Eq ' libx264 ' || { echo 'FAIL ffmpeg lacks libx264' >&2; exit 1; }
ffmpeg -hide_banner -encoders 2> /dev/null | grep -Eq ' libx265 ' || { echo 'FAIL ffmpeg lacks libx265' >&2; exit 1; }
cwebp -version | head -1
swiftc --version 2>&1 | head -1

echo "== build marker verifier and pasteboard-dump tool"
for tool in MarkerVerifier:marker-verifier PasteboardDump:pasteboard-dump; do
    swiftc -parse-as-library -swift-version 6 -strict-concurrency=complete -warnings-as-errors -O \
        -module-cache-path "$scratch/module-cache" "$here/${tool%%:*}.swift" -o "$run/bin/${tool##*:}"
done

echo "== generate fixtures"
python3 -I "$here/generate.py" "$run" > "$scratch/generate.log"
tail -1 "$scratch/generate.log"

echo "== probe, decode and check finished containers; make controls"
python3 -I "$here/manifest.py" "$run"

verify() {  # mode, list, results file; prints failures and stops on the verifier's status
    local status=0
    "$run/bin/marker-verifier" "$1" "$2" > "$3" || status=$?
    if [[ $status != 0 ]]; then
        while IFS= read -r line; do [[ $line == FAIL* ]] && echo "$line" >&2; done < "$3"
        echo "FAIL marker verifier $1 exited $status" >&2
        exit 1
    fi
}
echo "== marker verifier: decoded pictures and positive controls"
verify expect "$run/verify/expect.tsv" "$run/verify/expect-results.txt"
tail -1 "$run/verify/expect-results.txt"

echo "== marker verifier: negative controls must be rejected"
verify reject "$run/verify/reject.tsv" "$run/verify/reject-results.txt"
cat "$run/verify/reject-results.txt"

echo "== colour patches within the manifest's tolerance"
verify patches-expect "$run/verify/patches-expect.tsv" "$run/verify/patches-expect-results.txt"
cat "$run/verify/patches-expect-results.txt"

echo "== colour controls must be rejected"
verify patches-reject "$run/verify/patches-reject.tsv" "$run/verify/patches-reject-results.txt"
cat "$run/verify/patches-reject-results.txt"

echo "== SHA-256 of finished fixtures"
(cd "$run" && shasum -a 256 "Prüfung clips/"* > "$run/verify/sha256.txt")
cat "$run/verify/sha256.txt"
python3 -I - "$run" <<'EOF'
import json, os, sys
run = sys.argv[1]
listed = {}
for line in open(os.path.join(run, "verify", "sha256.txt"), encoding="utf-8"):
    digest, path = line.rstrip("\n").split("  ", 1)
    listed[path] = digest
manifest = json.load(open(os.path.join(run, "manifest.json"), encoding="utf-8"))
recorded = {c["path"]: c["sha256"] for f in manifest["fixtures"] for c in f["containers"].values()}
if recorded != listed:
    sys.exit("FAIL manifest SHA-256 values differ from the files on disk")
print("PASS manifest records the SHA-256 of all %d fixture files" % len(recorded))
EOF

echo "== determinism: second independent generation"
rm -rf "$run/rerun"
mkdir -p "$run/rerun"
python3 -I "$here/generate.py" "$run/rerun" > "$scratch/rerun.log"
(cd "$run/rerun" && shasum -a 256 "Prüfung clips/"* > "$run/verify/sha256-rerun.txt")
if ! cmp -s "$run/verify/sha256.txt" "$run/verify/sha256-rerun.txt"; then
    diff "$run/verify/sha256.txt" "$run/verify/sha256-rerun.txt" >&2
    echo "FAIL a second generation produced different bytes" >&2
    exit 1
fi
echo "PASS second generation is byte-identical ($(wc -l < "$run/verify/sha256.txt" | tr -d ' ') files)"
echo "PASS task 1.3 fixtures in $run"
