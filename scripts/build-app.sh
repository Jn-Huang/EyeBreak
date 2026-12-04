#!/bin/bash
# Builds build/EyeBreak.app (release, ad-hoc signed). Usage: scripts/build-app.sh [--install]
# --install copies it to ~/Applications/EyeBreak.app.
set -euo pipefail
cd "$(dirname "$0")/.."

swift build -c release --product EyeBreak
BIN="$(swift build -c release --show-bin-path)/EyeBreak"

APP=build/EyeBreak.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/EyeBreak"
cp Resources/Info.plist "$APP/Contents/Info.plist"
codesign --force --sign - --timestamp=none "$APP"
echo "Built $APP"

if [[ "${1:-}" == "--install" ]]; then
    DEST="$HOME/Applications/EyeBreak.app"
    pkill -x EyeBreak 2>/dev/null || true
    rm -rf "$DEST"
    cp -R "$APP" "$DEST"
    echo "Installed $DEST"
fi
