#!/bin/bash
# The app bundle: a real .app, double-clickable, with its own Info.plist.
#
# `swift run Cha7App` starts the same binary, but a plain executable is not an
# app: no Dock icon, no menu bar, no window that comes forward. The bundle is
# what makes it one.
#
# Run: ./make-app.sh      (from macos/)
# Then: open build/cha7.app

set -euo pipefail
cd "$(dirname "$0")"

echo "building the release…"
swift build -c release

APP="build/cha7.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$(swift build -c release --show-bin-path)/Cha7App" "$APP/Contents/MacOS/cha7"
cp Resources/Info.plist "$APP/Contents/Info.plist"

# The icon: the web client's SVG is the app's icon too. macOS wants an .icns
# for the Dock; the conversion needs `iconutil` and a set of PNGs, which is a
# later stage — until then the app has the system's default icon.
if [ -f Resources/cha7.icns ]; then
  cp Resources/cha7.icns "$APP/Contents/Resources/cha7.icns"
fi

echo "built $APP"
echo "open it with: open $APP"
