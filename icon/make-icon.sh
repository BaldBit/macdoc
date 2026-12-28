#!/bin/zsh
# Redraws icon/AppIcon.png and icon/AppIcon.icns from MakeIcon.swift.
set -euo pipefail
cd "$(dirname "$0")"
TMP=$(mktemp -d)
swiftc -parse-as-library MakeIcon.swift -o "$TMP/make-icon"
"$TMP/make-icon" AppIcon.png
SET="$TMP/AppIcon.iconset"; mkdir -p "$SET"
for size in 16 32 128 256 512; do
  sips -z $size $size AppIcon.png --out "$SET/icon_${size}x${size}.png" >/dev/null
  sips -z $((size * 2)) $((size * 2)) AppIcon.png --out "$SET/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$SET" -o AppIcon.icns
rm -rf "$TMP"
echo "Wrote icon/AppIcon.icns"
