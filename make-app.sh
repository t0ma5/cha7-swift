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

# The resources SwiftPM builds for the app (the web client's own font and its
# licence) travel in a bundle next to the binary: the app looks for it inside
# Contents/Resources, and without it the app cannot start at all.
RES_BUNDLE="$(swift build -c release --show-bin-path)/Cha7Core_Cha7App.bundle"
if [ -d "$RES_BUNDLE" ]; then
  rm -rf "$APP/Contents/Resources/Cha7Core_Cha7App.bundle"
  cp -R "$RES_BUNDLE" "$APP/Contents/Resources/"
else
  echo "warning: no $RES_BUNDLE: the app will not start without it" >&2
  exit 1
fi

# The icon: the web client's icon is the app's icon too (the same file, the
# same picture). macOS wants an .icns for the Dock, and `Resources/cha7.icns`
# is that file — made from the web client's 512px PNG with `sips` and
# `iconutil` (see the script below).
if [ -f Resources/cha7.icns ]; then
  cp Resources/cha7.icns "$APP/Contents/Resources/cha7.icns"
fi

# The app is signed (ad-hoc): the Keychain keeps the seed under this app's
# identity, and an unsigned bundle would ask the user for permission every
# time it is opened.
if command -v codesign >/dev/null 2>&1; then
  codesign --force --sign - --timestamp=none "$APP" >/dev/null 2>&1 \
    && echo "signed (ad-hoc)" \
    || echo "warning: the bundle could not be signed; the Keychain may ask for permission" >&2
fi

echo "built $APP"
echo "open it with: open $APP"

# The icon, if it has to be made again: the web client's 512px PNG is the
# source, and macOS wants a set of sizes in one .icns.
#   ./make-icon.sh
