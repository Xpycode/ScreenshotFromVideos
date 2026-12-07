#!/usr/bin/env bash
# Build the LGPL corresponding-source archive that each GitHub Release carries next to the DMG
# (decision 25): StillsFromVideo-<version>-media-source.tar.
#
# Usage: source-archive.sh RUN_DIR VERSION OUT_DIR
#   RUN_DIR  the media-stack run the release links (build/mediastack-current points at RUN_DIR/dist)
#   VERSION  the app's marketing version, e.g. 1.2
#   OUT_DIR  where the .tar is written; an existing file of that name is never overwritten
#
# The archive holds every upstream archive from sources.lock (each SHA-256 re-checked here), the
# patches, sources.lock and the scripts and notes that rebuild the stack. It is a plain tar: the
# archives inside are already compressed.
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
RUN="$(cd "${1:?usage: source-archive.sh RUN_DIR VERSION OUT_DIR}" && pwd)"
VERSION="${2:?version missing}"
OUT_DIR="$(mkdir -p "${3:?output folder missing}" && cd "$3" && pwd)"
NAME="StillsFromVideo-$VERSION-media-source"
OUT="$OUT_DIR/$NAME.tar"
[ -e "$OUT" ] && { echo "refusing to overwrite $OUT" >&2; exit 1; }

STAGE="$(mktemp -d "${TMPDIR:-/tmp}/sfv-source.XXXXXX")"
trap 'rm -rf "$STAGE"' EXIT
D="$STAGE/$NAME"
mkdir -p "$D/downloads" "$D/MediaStack"

# Upstream archives: exactly the rows of sources.lock, each hash checked.
while IFS=$'\t' read -r name version file url sha licence; do
  case "$name" in ''|'#'*|patch) continue ;; esac
  src="$RUN/downloads/$file"
  [ -f "$src" ] || { echo "missing download: $src" >&2; exit 1; }
  got="$(shasum -a 256 "$src" | awk '{print $1}')"
  [ "$got" = "$sha" ] || { echo "SHA-256 mismatch for $file: $got != $sha" >&2; exit 1; }
  cp "$src" "$D/downloads/$file"
done < "$HERE/sources.lock"

# Patches (hash from the lock's patch rows) and the build recipe.
while IFS=$'\t' read -r kind component file sha purpose; do
  [ "$kind" = patch ] || continue
  got="$(shasum -a 256 "$HERE/$file" | awk '{print $1}')"
  [ "$got" = "$sha" ] || { echo "SHA-256 mismatch for $file" >&2; exit 1; }
done < "$HERE/sources.lock"
cp -R "$HERE/patches" "$HERE/notices" "$D/MediaStack/"
cp "$HERE/sources.lock" "$HERE/build.sh" "$HERE/check.sh" "$HERE/README.md" "$D/MediaStack/"

cat > "$D/README.txt" <<EOF
Stills From Video $VERSION: corresponding source for the bundled media libraries

The app ships FFmpeg, libmpv (modified), libplacebo, GNU FriBidi (LGPL-2.1-or-later), libass,
HarfBuzz and FreeType as separate dylibs in Contents/Frameworks. This archive holds:

  downloads/            the exact upstream source archives (URLs and SHA-256 in sources.lock)
  MediaStack/patches/   the local libmpv patch; each changed file carries a dated notice
  MediaStack/build.sh   the script that builds the libraries as shipped (arm64, macOS 15)

To rebuild: put MediaStack/ in a folder, then run
  MEDIASTACK_DOWNLOAD_CACHE="\$PWD/downloads" bash MediaStack/build.sh RUN_DIR fetch extract ffmpeg freetype fribidi harfbuzz libass libplacebo mpv dist
MediaStack/README.md lists the host tools. The app's Acknowledgements (About window) explain how to
use your own build of a library.
EOF

tar -cf "$OUT" -C "$STAGE" "$NAME"
echo "wrote $OUT ($(stat -f %z "$OUT") bytes, SHA-256 $(shasum -a 256 "$OUT" | awk '{print $1}'))"
