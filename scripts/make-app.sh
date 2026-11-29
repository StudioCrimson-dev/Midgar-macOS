#!/usr/bin/env bash
# Build Midgar.app (universal: Apple Silicon + Intel), then a .dmg and a .zip, into dist/.
# Usage: scripts/make-app.sh [version] [build-number]     (macOS only)
set -euo pipefail
cd "$(dirname "$0")/.."
VERSION="${1:-2.0.0}"
BUILD="${2:-1}"

swift build -c release --arch arm64 --arch x86_64
BIN="$(swift build -c release --arch arm64 --arch x86_64 --show-bin-path)/Midgar"

rm -rf dist && mkdir -p dist
APP="dist/Midgar.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Midgar"
sed -e "s/__VERSION__/$VERSION/" -e "s/__BUILD__/$BUILD/" packaging/Info.plist > "$APP/Contents/Info.plist"
iconutil -c icns packaging/Midgar.iconset -o "$APP/Contents/Resources/Midgar.icns"
printf 'APPL????' > "$APP/Contents/PkgInfo"
cp LICENSE "$APP/Contents/Resources/LICENSE.txt"

# Ad-hoc signature: required for Apple Silicon. Not a Developer ID — see README for opening it.
codesign --force --deep --sign - "$APP"
codesign --verify --verbose "$APP"
lipo -info "$APP/Contents/MacOS/Midgar"

# Disk image with the usual drag-to-Applications layout.
STAGE="dist/dmg"
mkdir -p "$STAGE"
cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Applications"
cp LICENSE "$STAGE/LICENSE.txt"
hdiutil create -volname "Midgar" -srcfolder "$STAGE" -ov -format UDZO "dist/Midgar-$VERSION.dmg"
rm -rf "$STAGE"

ditto -c -k --keepParent "$APP" "dist/Midgar-$VERSION-macOS.zip"
ls -la dist
