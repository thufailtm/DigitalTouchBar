#!/bin/bash
# Builds DigitalTouchBar, installs it as ~/Applications/DigitalTouchBar.app and launches it.
set -e
cd "$(dirname "$0")"

swift build -c release
BIN="$(swift build -c release --show-bin-path)/DigitalTouchBar"
APP="$HOME/Applications/DigitalTouchBar.app"

pkill -x DigitalTouchBar 2>/dev/null || true
sleep 0.5

mkdir -p "$APP/Contents/MacOS"
cp "$BIN" "$APP/Contents/MacOS/DigitalTouchBar"

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>DigitalTouchBar</string>
    <key>CFBundleIdentifier</key><string>com.thufail.digitaltouchbar</string>
    <key>CFBundleExecutable</key><string>DigitalTouchBar</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleVersion</key><string>1</string>
    <key>LSMinimumSystemVersion</key><string>13.0</string>
    <key>LSUIElement</key><true/>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSAppleEventsUsageDescription</key>
    <string>Shows what is playing in Spotify, Music and your browser.</string>
</dict>
</plist>
PLIST

codesign --force --sign - "$APP"
open "$APP"

echo ""
echo "Installed: $APP"
echo "Config:    ~/Library/Application Support/DigitalTouchBar/config.json"
echo "Menu bar icon > Edit Config... to change buttons without rebuilding."
