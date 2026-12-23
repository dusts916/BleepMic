#!/bin/zsh
set -euo pipefail

SCRIPT_DIR="${0:A:h}"
APP_DIR="${APP_DIR:-$HOME/Applications/BleepMic.app}"
SRC="$SCRIPT_DIR/main.swift"
ARCH="$(uname -m)"

rm -rf "$APP_DIR"
mkdir -p "$APP_DIR/Contents/MacOS"
mkdir -p "$APP_DIR/Contents/Resources"

cat > "$APP_DIR/Contents/Info.plist" << 'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleExecutable</key>
    <string>BleepMic</string>
    <key>CFBundleIdentifier</key>
    <string>com.dustlee.BleepMic</string>
    <key>CFBundleName</key>
    <string>BleepMic</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>0.1.0</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSMicrophoneUsageDescription</key>
    <string>BleepMic 需要存取麥克風，才能將你的聲音路由到虛擬音訊裝置並在消音時取代為逼逼聲。</string>
</dict>
</plist>
EOF

swiftc -O -target "${ARCH}-apple-macosx14.0" \
    -framework AppKit \
    -framework AudioToolbox \
    -framework AVFoundation \
    -framework Carbon \
    -framework CoreAudio \
    -framework IOKit \
    -o "$APP_DIR/Contents/MacOS/BleepMic" \
    "$SRC"

codesign --force --deep --sign - "$APP_DIR"

echo "BUILD_OK: $APP_DIR"
