#!/bin/bash
# Task 1.1: build the two direct-MKV fixtures, their native equivalents, the
# manifest and the independent marker verifier into <run-dir>, then prove that
# the finished containers match intent and every decoded picture carries the
# expected track and ordinal marker. Exits nonzero on any mismatch.
#
# Usage: check.sh <run-dir>     (absolute path; created if missing)
# Outputs in <run-dir>:
#   Prüfung clips/            the fixtures (path deliberately has a space and non-ASCII)
#   manifest.json             finished-container manifest (consumed by tasks 2.x and 3.1)
#   decoded/                  every picture decoded by ffmpeg, PNG, named by ordinal
#   verify/                   expect/reject lists, controls and verifier results
#   bin/marker-verifier       independent marker reader (ImageIO)
# Developer-only tools: Homebrew ffmpeg/ffprobe, python3, swiftc. No GUI, no network.
set -euo pipefail
[[ $# == 1 && $1 == /* ]] || { echo 'Usage: check.sh <absolute-run-dir>' >&2; exit 2; }
here="$(cd "$(dirname "$0")" && pwd)"
run="$1"
mkdir -p "$run/bin"
export PATH="/opt/homebrew/bin:$PATH"
scratch="$(mktemp -d "${TMPDIR:-/tmp}/mkv-fixtures.XXXXXX")"
trap 'rm -rf "$scratch"' EXIT

echo "== tools"
ffmpeg -hide_banner -version | head -1
swiftc --version 2>&1 | head -1

echo "== build marker verifier"
swiftc -parse-as-library -swift-version 6 -strict-concurrency=complete -O \
    -module-cache-path "$scratch/module-cache" "$here/MarkerVerifier.swift" -o "$run/bin/marker-verifier"

echo "== generate fixtures"
python3 -I "$here/generate.py" "$run"

echo "== probe, decode and check finished containers"
python3 -I "$here/manifest.py" "$run"

verify() {  # mode, list, results file; prints failures and keeps the verifier's status
    local status=0
    "$run/bin/marker-verifier" "$1" "$2" > "$3" || status=$?
    if [[ $status != 0 ]]; then grep -v '^PASS' "$3" >&2 || true; echo "FAIL marker verifier $1 exited $status" >&2; exit 1; fi
}
echo "== marker verifier: decoded pictures and positive controls"
verify expect "$run/verify/expect.tsv" "$run/verify/expect-results.txt"
tail -1 "$run/verify/expect-results.txt"

echo "== marker verifier: negative controls must be rejected"
verify reject "$run/verify/reject.tsv" "$run/verify/reject-results.txt"
cat "$run/verify/reject-results.txt"

echo "== SHA-256 of finished fixtures"
(cd "$run" && shasum -a 256 "Prüfung clips/"* | tee "$run/verify/sha256.txt")
echo "PASS task 1.1 fixtures in $run"
