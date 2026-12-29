#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
APP_NAME="RetroidROMDrop"
DISPLAY_NAME="Retroid ROM Drop"
VERSION="1.0.3"
APP_BUNDLE="$ROOT/build/$APP_NAME.app"
STAGE_DIR="$ROOT/build/dmg_stage"
DMG_PATH="$ROOT/build/${APP_NAME}-${VERSION}-arm64.dmg"

if [ ! -d "$APP_BUNDLE" ]; then
    echo "App bundle not found; running build.sh first..."
    "$ROOT/build.sh"
fi

rm -rf "$STAGE_DIR" "$DMG_PATH"
mkdir -p "$STAGE_DIR"

cp -R "$APP_BUNDLE" "$STAGE_DIR/$DISPLAY_NAME.app"
ln -s /Applications "$STAGE_DIR/Applications"

echo "Creating compressed DMG: $DMG_PATH"
hdiutil create \
    -volname "$DISPLAY_NAME" \
    -srcfolder "$STAGE_DIR" \
    -ov \
    -format UDZO \
    "$DMG_PATH"

rm -rf "$STAGE_DIR"
ls -lh "$DMG_PATH"
echo "DMG ready: $DMG_PATH"
