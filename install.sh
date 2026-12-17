#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
APP_SRC="$ROOT_DIR/build/QuotaPulse.app"
APP_DST="/Applications/QuotaPulse.app"
PLIST_PATH="$HOME/Library/LaunchAgents/local.t3.quotapulse.plist"

if [[ ! -d "$APP_SRC" ]]; then
  bash "$ROOT_DIR/macos/build_app.sh"
fi

echo "1) Installing QuotaPulse.app -> $APP_DST"
pkill -x QuotaPulse >/dev/null 2>&1 || true
rm -rf "$APP_DST"
cp -R "$APP_SRC" "$APP_DST"
touch "$APP_DST"
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$APP_DST" >/dev/null 2>&1 || true

echo "2) Configuring macOS LaunchAgent for auto-start at login"
mkdir -p "$(dirname "$PLIST_PATH")"
cat > "$PLIST_PATH" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>local.t3.quotapulse</string>
    <key>ProgramArguments</key>
    <array>
        <string>/Applications/QuotaPulse.app/Contents/MacOS/QuotaPulse</string>
    </array>
    <key>RunAtLoad</key>
    <true/>
    <key>KeepAlive</key>
    <false/>
</dict>
</plist>
PLIST

launchctl unload "$PLIST_PATH" >/dev/null 2>&1 || true
launchctl load "$PLIST_PATH" >/dev/null 2>&1 || true

sleep 1
if ! pgrep -x QuotaPulse >/dev/null 2>&1; then
  echo "3) Launching QuotaPulse..."
  open "$APP_DST"
else
  echo "3) QuotaPulse launched via LaunchAgent."
fi
echo "Done! QuotaPulse is now installed in /Applications and set to start on login."
