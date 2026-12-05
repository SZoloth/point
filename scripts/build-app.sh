#!/bin/bash
# Builds Point.app (menu bar app + point CLI) into ./dist. Signs with $POINT_SIGN_IDENTITY when set, ad hoc otherwise.
set -euo pipefail
cd "$(dirname "$0")/.."
VERSION="${POINT_VERSION:-0.1.0}"
swift build -c release --product PointApp
swift build -c release --product point
BIN="$(swift build -c release --show-bin-path)"
APP=dist/Point.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
# The GUI binary keeps its own name: "Point" and the "point" CLI are the same file on a case-insensitive disk.
cp "$BIN/PointApp" "$APP/Contents/MacOS/PointApp"
cp "$BIN/point" "$APP/Contents/MacOS/point"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>Point</string>
  <key>CFBundleDisplayName</key><string>Point</string>
  <key>CFBundleIdentifier</key><string>dev.point.Point</string>
  <key>CFBundleExecutable</key><string>PointApp</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>${VERSION}</string>
  <key>CFBundleVersion</key><string>${VERSION}</string>
  <key>LSMinimumSystemVersion</key><string>15.0</string>
  <key>LSUIElement</key><true/>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSScreenCaptureUsageDescription</key><string>Point saves a picture of each element you pin, so your agent can see it.</string>
</dict>
</plist>
PLIST
IDENTITY="${POINT_SIGN_IDENTITY:--}"
codesign --force --options runtime --sign "$IDENTITY" "$APP/Contents/MacOS/point"
codesign --force --options runtime --sign "$IDENTITY" "$APP"
codesign --verify --strict "$APP"
echo "Built $APP ($(du -sh "$APP" | cut -f1))"
