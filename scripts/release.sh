#!/bin/bash
# Explicit release preparation only: signing/notarization happen here; publication does not.
set -euo pipefail
cd "$(dirname "$0")/.."
PROJECT_ROOT=$(pwd)
PROJECT_NAME=ScreenshotFromVideos
DISPLAY_NAME='Stills From Video'
METADATA="$PROJECT_ROOT/scripts/release-metadata.py"
CONFIG=$(python3 "$METADATA" config 01_Project/project.yml "${1:-}")
read -r VERSION BUILD_NUMBER <<< "$CONFIG"
mkdir -p "$PROJECT_ROOT/build/release-staging"
BUILD=$(mktemp -d "$PROJECT_ROOT/build/release-staging/$VERSION-$BUILD_NUMBER-XXXXXXXX")
echo "Release staging and complete logs: $BUILD"
trap 'status=$?; echo "Preparation exit: $status; retained staging: $BUILD" >&2' EXIT
ARCHIVE_PATH="$BUILD/$PROJECT_NAME.xcarchive"
EXPORT_PATH="$BUILD/export"
APP_PATH="$EXPORT_PATH/$DISPLAY_NAME.app"
DMG_NAME="StillsFromVideo-$VERSION.dmg"
DMG_PATH="$BUILD/$DMG_NAME"
RELEASES_DIR="$PROJECT_ROOT/releases"

# Capture both streams, preserve the producer's exact exit status, and fail on log errors.
run_logged() {
    local log=$1
    shift
    local statuses
    set +e
    "$@" 2>&1 | tee "$BUILD/$log"
    statuses=("${PIPESTATUS[@]}")
    set -e
    if [ "${statuses[0]}" -ne 0 ]; then return "${statuses[0]}"; fi
    return "${statuses[1]}"
}
run_logged xcodegen.log bash -c 'cd 01_Project && xcodegen generate'
# SPARKLE_BIN can select an already resolved toolchain explicitly.
if [ -z "${SPARKLE_BIN:-}" ]; then
    SPARKLE_BIN=$(find "$HOME/Library/Developer/Xcode/DerivedData" -path "*$PROJECT_NAME*/SourcePackages/artifacts/sparkle/Sparkle/bin" -type d -print -quit)
fi
[ -n "$SPARKLE_BIN" ] || { echo 'Resolve Sparkle tools before release preparation.' >&2; exit 1; }
run_logged sparkle-key.log "$SPARKLE_BIN/generate_keys" -p
[ "$(cat "$BUILD/sparkle-key.log")" = 'eH6joIk0G+i5Hur25e/9B4hF3jN8q5lBqXzMxuOfcxw=' ] || { echo 'Sparkle public key mismatch' >&2; exit 1; }
run_logged archive.log xcodebuild archive -project "01_Project/$PROJECT_NAME.xcodeproj" -scheme "$PROJECT_NAME" -archivePath "$ARCHIVE_PATH" -configuration Release -destination 'generic/platform=macOS'
python3 "$METADATA" app "$ARCHIVE_PATH/Products/Applications/$DISPLAY_NAME.app" "$VERSION" "$BUILD_NUMBER"
cat > "$BUILD/ExportOptions.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict><key>method</key><string>developer-id</string><key>signingStyle</key><string>automatic</string></dict></plist>
PLIST
run_logged export.log xcodebuild -exportArchive -archivePath "$ARCHIVE_PATH" -exportPath "$EXPORT_PATH" -exportOptionsPlist "$BUILD/ExportOptions.plist"
python3 "$METADATA" app "$APP_PATH" "$VERSION" "$BUILD_NUMBER"
run_logged codesign.log codesign --verify --deep --strict "$APP_PATH"
mkdir "$BUILD/dmg-stage"
cp -R "$APP_PATH" "$BUILD/dmg-stage/"
ln -s /Applications "$BUILD/dmg-stage/Applications"
run_logged dmg.log hdiutil create -volname "$DISPLAY_NAME" -srcfolder "$BUILD/dmg-stage" -format UDZO "$DMG_PATH"
run_logged notarize.log xcrun notarytool submit "$DMG_PATH" --keychain-profile "${NOTARY_PROFILE:-DiskVerdict}" --wait --output-format json
python3 "$METADATA" notary "$BUILD/notarize.log"
run_logged staple.log xcrun stapler staple "$DMG_PATH"
run_logged staple-validate.log xcrun stapler validate "$DMG_PATH"
run_logged sparkle-sign.log "$SPARKLE_BIN/sign_update" "$DMG_PATH"
python3 "$METADATA" signature "$BUILD/sparkle-sign.log" "$DMG_PATH"
SIGNATURE=$(cat "$BUILD/sparkle-sign.log")
cat > "$BUILD/appcast-item.xml" <<APPCAST
<item>
    <title>Version $VERSION</title>
    <pubDate>$(date -R)</pubDate>
    <sparkle:version>$BUILD_NUMBER</sparkle:version>
    <sparkle:shortVersionString>$VERSION</sparkle:shortVersionString>
    <sparkle:minimumSystemVersion>15.0</sparkle:minimumSystemVersion>
    <enclosure url="https://github.com/Xpycode/ScreenshotFromVideos/releases/download/v$VERSION/$DMG_NAME"
        $SIGNATURE type="application/octet-stream" />
</item>
APPCAST
mkdir -p "$RELEASES_DIR"
python3 "$METADATA" promote "$DMG_PATH" "$RELEASES_DIR/$DMG_NAME"
echo "Prepared: $RELEASES_DIR/$DMG_NAME"
echo "Draft only: $BUILD/appcast-item.xml"
echo "Upload the exact DMG, verify its public download, then publish the feed. See $PROJECT_ROOT/docs/RELEASE.md."
