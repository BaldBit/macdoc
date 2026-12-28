#!/bin/zsh
# Redraws icon/AppIcon.png and icon/AppIcon.icns from MakeIcon.swift.
set -euo pipefail
cd "$(dirname "$0")"
TMP=$(mktemp -d)
swiftc -parse-as-library MakeIcon.swift -o "$TMP/make-icon"
"$TMP/make-icon" AppIcon.png 1024
SET="$TMP/AppIcon.iconset"; mkdir -p "$SET"
# Each size is drawn directly at that size, so small icons stay sharp.
for size in 16 32 128 256 512; do
  "$TMP/make-icon" "$SET/icon_${size}x${size}.png" $size
  "$TMP/make-icon" "$SET/icon_${size}x${size}@2x.png" $((size * 2))
done
iconutil -c icns "$SET" -o AppIcon.icns
rm -rf "$TMP"
echo "Wrote icon/AppIcon.icns"
