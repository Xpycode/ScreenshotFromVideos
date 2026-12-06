#!/bin/bash
# Build the 2.2 reader driver against the pinned FFmpeg set from task 1.2.
# Usage: build.sh <run-dir> <libav-run-dir>   (writes <run-dir>/bin/mkvread)
# Links only the pinned universal dylibs (@rpath, rpath = their lib dir). Ad-hoc signed: a
# hardened Developer ID variant is not needed for this headless driver.
set -euo pipefail
[[ $# == 2 && $1 == /* && $2 == /* ]] || { echo 'Usage: build.sh <abs-run-dir> <abs-libav-run-dir>' >&2; exit 2; }
here="$(cd "$(dirname "$0")" && pwd)"
run="$1"; libav="$2/universal"
[[ -f "$libav/lib/libavformat.63.dylib" ]] || { echo "pinned FFmpeg not found in $libav" >&2; exit 2; }
mkdir -p "$run/bin"
clang -std=c11 -O2 -Wall -Wextra -Wno-unused-parameter -mmacosx-version-min=15.0 \
    -I"$libav/include" -I"$here" "$here/reader.c" "$here/driver.c" \
    -L"$libav/lib" -lavformat.63 -lavcodec.63 -lavutil.61 -lswscale.10 \
    -Wl,-rpath,"$libav/lib" -o "$run/bin/mkvread"
codesign --force --sign - "$run/bin/mkvread"
echo "built $run/bin/mkvread"
otool -L "$run/bin/mkvread" | tail -n +2 | awk '{print "  " $1}'
