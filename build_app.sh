#!/usr/bin/env bash
set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "$0")" && pwd)"
APP_NAME="BatteryTray"
APP_BUNDLE="$PROJECT_DIR/$APP_NAME.app"
CONTENTS_DIR="$APP_BUNDLE/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RESOURCES_DIR="$CONTENTS_DIR/Resources"

echo "Building $APP_NAME (release)..."
cd "$PROJECT_DIR"
rm -rf "$APP_BUNDLE"
mkdir -p "$MACOS_DIR" "$RESOURCES_DIR"

swiftc -O -swift-version 6 \
    -target arm64-apple-macosx13.0 \
    -framework AppKit \
    -framework SwiftUI \
    -framework IOKit \
    -framework CoreBluetooth \
    "$PROJECT_DIR/Sources/BatteryTray/Models.swift" \
    "$PROJECT_DIR/Sources/BatteryTray/BatteryMonitor.swift" \
    "$PROJECT_DIR/Sources/BatteryTray/BluetoothBatteryReader.swift" \
    "$PROJECT_DIR/Sources/BatteryTray/StatusBarRenderer.swift" \
    "$PROJECT_DIR/Sources/BatteryTray/PopoverView.swift" \
    "$PROJECT_DIR/Sources/BatteryTray/AppDelegate.swift" \
    "$PROJECT_DIR/Sources/BatteryTray/main.swift" \
    -o "$MACOS_DIR/$APP_NAME"

chmod +x "$MACOS_DIR/$APP_NAME"

cat > "$CONTENTS_DIR/Info.plist" << 'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>ru</string>
    <key>CFBundleExecutable</key>
    <string>BatteryTray</string>
    <key>CFBundleIdentifier</key>
    <string>local.pavel.BatteryTray</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>BatteryTray</string>
    <key>CFBundleDisplayName</key>
    <string>BatteryTray</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>1.0.0</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSMinimumSystemVersion</key>
    <string>13.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSBluetoothAlwaysUsageDescription</key>
    <string>BatteryTray считывает уровень заряда подключённых Bluetooth-устройств.</string>
    <key>NSBluetoothPeripheralUsageDescription</key>
    <string>BatteryTray считывает уровень заряда подключённых Bluetooth-устройств.</string>
</dict>
</plist>
EOF

codesign --force --deep --sign - "$APP_BUNDLE" >/dev/null 2>&1 || true

echo "Done: $APP_BUNDLE"
