#!/bin/bash
# The app bundle: a real .app, double-clickable, with its own Info.plist.
#
# `swift run Cha7App` starts the same binary, but a plain executable is not an
# app: no Dock icon, no menu bar, no window that comes forward. The bundle is
# what makes it one.
#
# Run: ./make-app.sh      (from the repository's root)
# Then: open build/cha7.app

set -euo pipefail
cd "$(dirname "$0")"

echo "building the release…"
swift build -c release

APP="build/cha7.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
BIN="$(swift build -c release --show-bin-path)"
cp "$BIN/Cha7App" "$APP/Contents/MacOS/cha7"
cp Resources/Info.plist "$APP/Contents/Info.plist"

# The calls need WebRTC, and macOS has none of its own: the framework the
# browser's is built from travels inside the app, in Contents/Frameworks,
# and the binary looks for it there.
mkdir -p "$APP/Contents/Frameworks"
if [ -d "$BIN/WebRTC.framework" ]; then
  rm -rf "$APP/Contents/Frameworks/WebRTC.framework"
  cp -R "$BIN/WebRTC.framework" "$APP/Contents/Frameworks/"
else
  echo "warning: no WebRTC.framework in $BIN: the app will not start without it" >&2
  exit 1
fi
# The path the framework is looked for in: Contents/Frameworks is one
# level up from the binary (which is in Contents/MacOS), so the path is
# @executable_path/../Frameworks. With @executable_path/Frameworks the
# binary looks in Contents/MacOS/Frameworks, where the framework is not,
# and the app dies at launch with "Library not loaded".
install_name_tool -add_rpath "@executable_path/../Frameworks" "$APP/Contents/MacOS/cha7" 2>/dev/null || true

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

# The share extension: another app can share a photo (or a file, or a
# text) into cha7. It travels inside the app, in Contents/PlugIns, and the
# system runs it when the share happens.
EXT_BIN="$(swift build -c release --show-bin-path)/Cha7Share"
if [ -x "$EXT_BIN" ]; then
  EXT="$APP/Contents/PlugIns/cha7-share.appex"
  rm -rf "$EXT"
  mkdir -p "$EXT/Contents/MacOS" "$EXT/Contents/Resources"
  cp "$EXT_BIN" "$EXT/Contents/MacOS/cha7-share"
  cp Resources/Share-Info.plist "$EXT/Contents/Info.plist"
else
  echo "warning: no Cha7Share binary: the app will not take shares" >&2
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
# The signature: the app's identity, and the Keychain's memory of it.
#
# The item of the Keychain that holds this device's key belongs to the app
# that made it. With an ad-hoc signature every build is a different app to
# the Keychain, so macOS asks for the password again ("cha7 wants to use
# your confidential information") and the user has to answer it once more
# after every change. So the app is signed with an identity of this Mac when
# there is one (a Developer ID first, then the development ones), and only
# ad-hoc when there is none.
#
# The keychain access group (and the profile that authorises it) are what
# let the seed live in the data protection keychain, where the fingerprint
# opens it. They are only used when the profile is there: an entitlement the
# system does not authorise gets the app killed at launch.
SIGN_IDENTITY="${CHA7_SIGN_IDENTITY:-}"
if [ -z "$SIGN_IDENTITY" ] && command -v security >/dev/null 2>&1; then
  SIGN_IDENTITY="$(security find-identity -v -p codesigning 2>/dev/null \
    | sed -n 's/.*"\(Developer ID Application[^"]*\)".*/\1/p' | head -1)"
  if [ -z "$SIGN_IDENTITY" ]; then
    SIGN_IDENTITY="$(security find-identity -v -p codesigning 2>/dev/null \
      | sed -n 's/.*"\(Apple Development[^"]*\)".*/\1/p' | head -1)"
  fi
fi
# A certificate whose key is not in this Mac's keychain cannot sign: the
# build would fall back to ad-hoc, and the Keychain would ask for the
# password of the Mac after every change. So the identity is checked before
# it is used.
if [ -n "$SIGN_IDENTITY" ]; then
  CAN_SIGN="$(security find-identity -v -p codesigning 2>/dev/null \
    | grep -c -F "$SIGN_IDENTITY")"
  if [ "$CAN_SIGN" = "0" ]; then
    echo "warning: '$SIGN_IDENTITY' cannot sign on this Mac; signing ad-hoc" >&2
    SIGN_IDENTITY=""
  fi
fi

PROFILE="Resources/cha7.provisionprofile"
ENTITLEMENTS="Resources/cha7.entitlements"
USE_GROUP=0
if [ -f "$PROFILE" ] && [ -f "$ENTITLEMENTS" ]; then
  USE_GROUP=1
  # The profile is a file, right where the system looks for it.
  cp "$PROFILE" "$APP/Contents/embedded.provisionprofile"
fi

if command -v codesign >/dev/null 2>&1; then
  # The framework is signed first: the app's signature covers it, and the
  # system refuses a bundle whose framework is not signed.
  if [ -n "$SIGN_IDENTITY" ]; then
    codesign --force --sign "$SIGN_IDENTITY" --timestamp=none \
      "$APP/Contents/Frameworks/WebRTC.framework" >/dev/null 2>&1 \
      || echo "warning: the WebRTC framework could not be signed" >&2
  else
    codesign --force --sign - --timestamp=none \
      "$APP/Contents/Frameworks/WebRTC.framework" >/dev/null 2>&1 \
      || echo "warning: the WebRTC framework could not be signed" >&2
  fi
  # The extension is signed before the app: the app's signature covers
# it, and the system refuses a bundle whose extension is not signed.
if [ -d "$APP/Contents/PlugIns/cha7-share.appex" ]; then
  if [ -n "$SIGN_IDENTITY" ]; then
    codesign --force --sign "$SIGN_IDENTITY" --timestamp=none \
      "$APP/Contents/PlugIns/cha7-share.appex" >/dev/null 2>&1 \
      || echo "warning: the share extension could not be signed" >&2
  else
    codesign --force --sign - --timestamp=none \
      "$APP/Contents/PlugIns/cha7-share.appex" >/dev/null 2>&1 \
      || echo "warning: the share extension could not be signed" >&2
  fi
fi
  if [ -n "$SIGN_IDENTITY" ]; then
    if [ "$USE_GROUP" = "1" ]; then
      codesign --force --sign "$SIGN_IDENTITY" --timestamp=none \
        --entitlements "$ENTITLEMENTS" "$APP" >/dev/null 2>&1 \
        && echo "signed ($SIGN_IDENTITY, with the keychain access group)" \
        || echo "warning: the bundle could not be signed; the Keychain may ask for permission" >&2
    else
      codesign --force --sign "$SIGN_IDENTITY" --timestamp=none "$APP" >/dev/null 2>&1 \
        && echo "signed ($SIGN_IDENTITY)" \
        || echo "warning: the bundle could not be signed; the Keychain may ask for permission" >&2
    fi
  else
    codesign --force --sign - --timestamp=none "$APP" >/dev/null 2>&1 \
      && echo "signed (ad-hoc: no identity of this Mac, so the Keychain may ask for permission)" \
      || echo "warning: the bundle could not be signed; the Keychain may ask for permission" >&2
  fi
fi

echo "built $APP"
echo "open it with: open $APP"

# The icon, if it has to be made again: the web client's 512px PNG is the
# source, and macOS wants a set of sizes in one .icns.
#   ./make-icon.sh
