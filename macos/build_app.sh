#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP_NAME="QuotaPulse"
BUILD_DIR="$ROOT_DIR/build"
APP_BUNDLE="$BUILD_DIR/$APP_NAME.app"
CONTENTS="$APP_BUNDLE/Contents"
MACOS_DIR="$CONTENTS/MacOS"
RES_DIR="$CONTENTS/Resources"

echo "[QuotaPulse 3.2] Building pure native SwiftUI + AppKit AI Command Center..."
rm -rf "$APP_BUNDLE"
mkdir -p "$MACOS_DIR" "$RES_DIR/collector"

cp "$ROOT_DIR/collector/quota_collector.py" "$RES_DIR/collector/quota_collector.py"
cp "$ROOT_DIR/collector/agent_hub.py" "$RES_DIR/collector/agent_hub.py"
chmod +x "$RES_DIR/collector/quota_collector.py" "$RES_DIR/collector/agent_hub.py"

if [[ -f "$ROOT_DIR/macos/AppIcon.icns" ]]; then
  cp "$ROOT_DIR/macos/AppIcon.icns" "$RES_DIR/AppIcon.icns"
fi

cat > "$CONTENTS/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>zh_CN</string>
    <key>CFBundleExecutable</key>
    <string>QuotaPulse</string>
    <key>CFBundleIdentifier</key>
    <string>local.t3.quotapulse</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>QuotaPulse</string>
    <key>CFBundleDisplayName</key>
    <string>QuotaPulse</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>3.2.0</string>
    <key>CFBundleVersion</key>
    <string>6</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSUserNotificationAlertStyle</key>
    <string>alert</string>
</dict>
</plist>
PLIST

swiftc \
  -O \
  -target arm64-apple-macos14.0 \
  -framework Cocoa \
  -framework SwiftUI \
  -framework UserNotifications \
  "$ROOT_DIR/macos/Models.swift" \
  "$ROOT_DIR/macos/HeatmapView.swift" \
  "$ROOT_DIR/macos/AnalyticsView.swift" \
  "$ROOT_DIR/macos/AgentHubView.swift" \
  "$ROOT_DIR/macos/PopoverView.swift" \
  "$ROOT_DIR/macos/DesktopWidgetView.swift" \
  "$ROOT_DIR/macos/CommandCenterView.swift" \
  "$ROOT_DIR/macos/AppDelegate.swift" \
  -o "$MACOS_DIR/$APP_NAME"

codesign --force --deep --sign - --identifier local.t3.quotapulse "$APP_BUNDLE" >/dev/null 2>&1 || true

echo "[QuotaPulse 3.2] Built successfully: $APP_BUNDLE"
ls -lh "$MACOS_DIR/$APP_NAME"
