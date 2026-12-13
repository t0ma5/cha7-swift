#!/bin/bash
# The app's icon: the web client's own picture (web/public/icon-512.png).
#
# macOS wants an .icns: the same picture at nine sizes. `sips` makes the
# sizes and `iconutil` packs them.
#
# The web client lives in its own repository: point this script at a
# checkout of it (CHA7_WEB_REPO).
#
# Run: CHA7_WEB_REPO=../cha7 ./make-icon.sh

set -euo pipefail
cd "$(dirname "$0")"
SRC="${CHA7_WEB_REPO:-../cha7}/public/icon-512.png"
OUT="Resources/cha7.iconset"
rm -rf "$OUT"
mkdir -p "$OUT"
for s in 16 32 128 256 512; do
  sips -z $s $s "$SRC" --out "$OUT/icon_${s}x${s}.png" >/dev/null
done
sips -z 32 32 "$SRC" --out "$OUT/icon_16x16@2x.png" >/dev/null
sips -z 64 64 "$SRC" --out "$OUT/icon_32x32@2x.png" >/dev/null
sips -z 256 256 "$SRC" --out "$OUT/icon_128x128@2x.png" >/dev/null
sips -z 512 512 "$SRC" --out "$OUT/icon_256x256@2x.png" >/dev/null
iconutil -c icns "$OUT" -o Resources/cha7.icns
echo "wrote Resources/cha7.icns"
