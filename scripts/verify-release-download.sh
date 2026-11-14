#!/bin/bash
# Explicit public-network verification. Does not edit or publish the feed.
set -euo pipefail
[ "$#" -eq 2 ] || { echo 'Usage: verify-release-download.sh /absolute/signed.dmg /absolute/appcast-item.xml' >&2; exit 2; }
SCRIPTS=$(cd "$(dirname "$0")" && pwd)
URL=$(python3 "$SCRIPTS/release-metadata.py" url "$2")
TEMP=$(mktemp -d "${TMPDIR:-/tmp}/verify-release-download.XXXXXXXX")
trap 'rm -rf "$TEMP"' EXIT
curl --fail --location --proto '=https' --proto-redir '=https' --silent --show-error --output "$TEMP/public.dmg" "$URL"
python3 "$SCRIPTS/release-metadata.py" download "$1" "$TEMP/public.dmg" "$2"
