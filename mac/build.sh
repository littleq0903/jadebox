#!/usr/bin/env bash
# Build JadeBar.app and install it into ~/Applications. Re-run after pulling changes.
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
ROOT=$(cd "$HERE/.." && pwd)
DEST=${DEST:-$HOME/Applications}

cd "$HERE/JadeBar"
swift build -c release
BIN=$(swift build -c release --show-bin-path)/JadeBar

APP="$DEST/JadeBar.app"
pkill -x JadeBar 2>/dev/null || true
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cp "$BIN" "$APP/Contents/MacOS/JadeBar"
mkdir -p "$APP/Contents/Resources"
cp "$ROOT/design/brand/instabox-logo.png" "$APP/Contents/Resources/instabox.png"
cat >"$APP/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>JadeBar</string>
  <key>CFBundleIdentifier</key><string>local.instabox-llm.JadeBar</string>
  <key>CFBundleExecutable</key><string>JadeBar</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.1</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
  <key>NSAppleEventsUsageDescription</key><string>Opens SSH and logs in Terminal.</string>
  <key>JadeboxPath</key><string>$ROOT/bin/jadebox</string>
</dict>
</plist>
EOF
codesign --force --sign - "$APP" >/dev/null
echo "installed $APP"
[ "${NO_OPEN:-0}" = 1 ] || open "$APP"
