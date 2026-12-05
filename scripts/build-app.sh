#!/bin/bash
# Builds Tack.app (menu bar app + tack CLI) into ./dist. Signs with $TACK_SIGN_IDENTITY when set, ad hoc otherwise.
set -euo pipefail
cd "$(dirname "$0")/.."
VERSION="${TACK_VERSION:-0.1.0}"
swift build -c release --product TackApp
swift build -c release --product tack
BIN="$(swift build -c release --show-bin-path)"
APP=dist/Tack.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN/TackApp" "$APP/Contents/MacOS/Tack"
cp "$BIN/tack" "$APP/Contents/MacOS/tack"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>Tack</string>
  <key>CFBundleDisplayName</key><string>Tack</string>
  <key>CFBundleIdentifier</key><string>dev.tack.Tack</string>
  <key>CFBundleExecutable</key><string>Tack</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>${VERSION}</string>
  <key>CFBundleVersion</key><string>${VERSION}</string>
  <key>LSMinimumSystemVersion</key><string>15.0</string>
  <key>LSUIElement</key><true/>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSScreenCaptureUsageDescription</key><string>Tack saves a picture of each element you pin, so your agent can see it.</string>
</dict>
</plist>
PLIST
IDENTITY="${TACK_SIGN_IDENTITY:--}"
codesign --force --options runtime --sign "$IDENTITY" "$APP/Contents/MacOS/tack"
codesign --force --options runtime --sign "$IDENTITY" "$APP"
codesign --verify --strict "$APP"
echo "Built $APP ($(du -sh "$APP" | cut -f1))"
