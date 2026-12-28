#!/bin/zsh
# Builds "build/Disk Helper.app" for Apple silicon and Intel Macs (macOS 15 or later).
#   ./build.sh            build only
#   ./build.sh --install  build, then install in ~/Applications and open it
# VERSION=1.2.0 ./build.sh sets the version shown in Finder.
set -euo pipefail
cd "$(dirname "$0")"

VERSION="${VERSION:-1.0.1}"
APP="build/Disk Helper.app"
rm -rf build
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" build/obj

for arch in arm64 x86_64; do
  swiftc -O -swift-version 5 -parse-as-library -target "$arch-apple-macos15.0" *.swift -o "build/obj/DiskHelper-$arch"
done
lipo -create build/obj/DiskHelper-* -output "$APP/Contents/MacOS/DiskHelper"
rm -rf build/obj
cp icon/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>Disk Helper</string>
  <key>CFBundleDisplayName</key><string>Disk Helper</string>
  <key>CFBundleIdentifier</key><string>local.diskhelper</string>
  <key>CFBundleExecutable</key><string>DiskHelper</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$VERSION</string>
  <key>LSMinimumSystemVersion</key><string>15.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.utilities</string>
  <key>LSUIElement</key><true/>
</dict>
</plist>
PLIST

# Sign with the project's own certificate when it's available, so macOS keeps
# permissions such as Full Disk Access across rebuilds and updates. Without it
# (someone else building from source) the app is signed ad hoc, and macOS sees
# every build as a new app.
#   Local:  ~/.disk-helper-signing/signing.p12 and its password file
#   GitHub: SIGNING_P12 (base64) and SIGNING_PASSWORD secrets
P12=""; PASS=""
if [[ -n "${SIGNING_P12:-}" ]]; then
  P12="build/signing.p12"; echo "$SIGNING_P12" | base64 --decode > "$P12"; PASS="$SIGNING_PASSWORD"
elif [[ -f ~/.disk-helper-signing/signing.p12 ]]; then
  P12=~/.disk-helper-signing/signing.p12; PASS=$(cat ~/.disk-helper-signing/password)
fi
if [[ -n "$P12" ]]; then
  KC="$PWD/build/signing.keychain-db"; KCPASS=$(openssl rand -hex 16)
  security create-keychain -p "$KCPASS" "$KC"
  security set-keychain-settings "$KC"
  security unlock-keychain -p "$KCPASS" "$KC"
  security import "$P12" -k "$KC" -P "$PASS" -T /usr/bin/codesign >/dev/null
  security set-key-partition-list -S apple-tool:,apple: -s -k "$KCPASS" "$KC" >/dev/null
  codesign --force --keychain "$KC" --sign "Disk Helper Signing" "$APP"
  security delete-keychain "$KC"
  [[ "$P12" == build/* ]] && rm -f "$P12"
else
  codesign --force --sign - "$APP"
fi
codesign -dr - "$APP" 2>&1 | tail -1
echo "Built $APP ($VERSION)"

if [[ "${1:-}" == "--install" ]]; then
  pkill -x DiskHelper 2>/dev/null || true
  mkdir -p ~/Applications
  rm -rf ~/Applications/"Disk Helper.app"
  cp -R "$APP" ~/Applications/
  open ~/Applications/"Disk Helper.app"
  echo "Installed ~/Applications/Disk Helper.app"
fi
