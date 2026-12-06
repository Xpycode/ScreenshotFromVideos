#!/bin/bash
# Task 2.2: build the FFmpeg reader driver, run every case against the task 1.1 fixtures, and have the
# independent fixture verifier (outside the reader) check each emitted PNG.
#
# Usage: check.sh <absolute-run-dir>
#   FIXTURE_RUN  task 1.1 run folder (default: newest build/mkv-spike/run-1.1-*)
#   LIBAV_RUN    task 1.2 run folder with universal/{include,lib} (default: newest build/mkv-spike/run-1.2-*)
# Outputs in <run-dir>: bin/mkvread, cases/{script.txt,expect.json}, results.txt, png/, verify/, check.log
# Exit status: 0 when every case passes, 1 on any failure, 2 on usage or setup errors.
# Developer-only tools: clang, python3. No GUI, no network, no Homebrew ffmpeg in the runtime path.
set -euo pipefail
[[ $# == 1 && $1 == /* ]] || { echo 'Usage: check.sh <absolute-run-dir>' >&2; exit 2; }
here="$(cd "$(dirname "$0")" && pwd)"
repo="$(cd "$here/../../../.." && pwd)"
run="$1"
newest() { ls -d "$repo"/build/mkv-spike/$1 2>/dev/null | sort | tail -1; }
fixture_run="${FIXTURE_RUN:-$(newest 'run-1.1-*')}"
libav_run="${LIBAV_RUN:-$(newest 'run-1.2-*')}"
[[ -f "$fixture_run/manifest.json" && -x "$fixture_run/bin/marker-verifier" ]] || { echo "task 1.1 run folder missing or incomplete: '$fixture_run'" >&2; exit 2; }
[[ -d "$libav_run/universal/lib" ]] || { echo "task 1.2 run folder missing: '$libav_run'" >&2; exit 2; }
[[ ! -e "$run/results.txt" ]] || { echo "run folder $run already holds results; use a fresh one" >&2; exit 2; }
mkdir -p "$run/png" "$run/verify"
exec > >(tee "$run/check.log") 2>&1

echo "== inputs"
echo "fixtures: $fixture_run"
echo "libav:    $libav_run"
echo "== build"
bash "$here/build.sh" "$run" "$libav_run"

echo "== generate cases from the manifest (test harness side only)"
python3 -I "$here/cases.py" generate "$fixture_run/manifest.json" "$run"

echo "== run driver"
driver_exit=0
"$run/bin/mkvread" "$run/png" "$run/cases/script.txt" > "$run/results.txt" || driver_exit=$?
echo "driver exit status: $driver_exit ($(grep -c '^RESULT' "$run/results.txt") result lines)"

echo "== evaluate (independent marker verifier on every PNG)"
eval_exit=0
python3 -I "$here/cases.py" evaluate "$fixture_run/manifest.json" "$run" "$fixture_run/bin/marker-verifier" "$driver_exit" || eval_exit=$?
echo "== libraries actually loaded by the driver"
otool -L "$run/bin/mkvread" | tail -n +2 | awk '{print "  " $1}'
exit "$eval_exit"
