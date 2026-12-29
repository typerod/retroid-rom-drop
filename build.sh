#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
APP_NAME="RetroidROMDrop"
APP_DIR="$ROOT/build/$APP_NAME.app"
CONTENTS="$APP_DIR/Contents"
MACOS="$CONTENTS/MacOS"
RESOURCES="$CONTENTS/Resources"

rm -rf "$APP_DIR"
mkdir -p "$MACOS" "$RESOURCES"

cat > "$CONTENTS/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleExecutable</key>
    <string>$APP_NAME</string>
    <key>CFBundleIdentifier</key>
    <string>local.rodney.retroidromdrop</string>
    <key>CFBundleName</key>
    <string>Retroid ROM Drop</string>
    <key>CFBundleDisplayName</key>
    <string>Retroid ROM Drop</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleShortVersionString</key>
    <string>1.1.5</string>
    <key>CFBundleVersion</key>
    <string>16</string>
    <key>LSMinimumSystemVersion</key>
    <string>13.0</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>LSApplicationCategoryType</key>
    <string>public.app-category.utilities</string>
</dict>
</plist>
EOF

if [ -f "$ROOT/Resources/AppIcon.icns" ]; then
    cp "$ROOT/Resources/AppIcon.icns" "$RESOURCES/AppIcon.icns"
fi

echo "Compiling ${APP_NAME}..."
swiftc \
    -O \
    -target arm64-apple-macosx13.0 \
    -parse-as-library \
    -framework SwiftUI \
    -framework AppKit \
    -framework UniformTypeIdentifiers \
    "$ROOT/Sources/Models.swift" \
    "$ROOT/Sources/ADBService.swift" \
    "$ROOT/Sources/AppState.swift" \
    "$ROOT/Sources/ContentView.swift" \
    "$ROOT/Sources/RetroidROMDropApp.swift" \
    -o "$MACOS/$APP_NAME"

echo "Ad-hoc signing…"
codesign --force --deep --sign - "$APP_DIR"

echo "Built successfully: $APP_DIR"
