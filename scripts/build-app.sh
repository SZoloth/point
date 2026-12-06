#!/bin/bash
# Builds Point.app (menu bar app + point CLI) into ./dist. Signs with $POINT_SIGN_IDENTITY when set, otherwise with
# this Mac's Developer ID or Apple Development certificate, and ad hoc only when it has neither.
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
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
cp Resources/dial.js "$APP/Contents/Resources/dial.js"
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
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>NSAppleEventsUsageDescription</key><string>Dial changes the CSS of web pages you're building in Chrome while you drag its sliders.</string>
  <key>LSMinimumSystemVersion</key><string>15.0</string>
  <key>LSUIElement</key><true/>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSScreenCaptureUsageDescription</key><string>Point saves a picture of each element you pin, so your agent can see it.</string>
</dict>
</plist>
PLIST
# A certificate keeps the app's signature the same across rebuilds. Ad hoc signatures change with every
# build, and macOS ties Accessibility and Screen Recording grants to the signature, so each rebuild
# would lose them while System Settings still shows Point as allowed.
# Prints the hash of the first valid certificate whose name starts with $1, or nothing.
find_identity() { security find-identity -v -p codesigning 2>/dev/null | awk -v kind="\"$1: " 'index($0, kind) { print $2; exit }' || true; }
IDENTITY="${POINT_SIGN_IDENTITY:-$(find_identity "Developer ID Application")}"
IDENTITY="${IDENTITY:-$(find_identity "Apple Development")}"
IDENTITY="${IDENTITY:--}"
codesign --force --options runtime --sign "$IDENTITY" "$APP/Contents/MacOS/point"
codesign --force --options runtime --entitlements Resources/Point.entitlements --sign "$IDENTITY" "$APP"
codesign --verify --strict "$APP"
if codesign -d -r- "$APP" 2>&1 | grep -q "designated => cdhash"; then
  echo "warning: signed ad hoc, so macOS forgets Point's permissions after every rebuild" >&2
fi
echo "Built $APP ($(du -sh "$APP" | cut -f1))"
