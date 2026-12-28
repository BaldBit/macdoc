#!/bin/zsh
# Builds "build/MacDoc.app" for Apple silicon and Intel Macs (macOS 15 or later).
#   ./build.sh            build only
#   ./build.sh --install  build, then install in ~/Applications and open it
# VERSION=1.2.0 ./build.sh sets the version shown in Finder.
set -euo pipefail
cd "$(dirname "$0")"

VERSION="${VERSION:-1.0.2}"
APP="build/MacDoc.app"
rm -rf build
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" build/obj

for arch in arm64 x86_64; do
  swiftc -O -swift-version 5 -parse-as-library -target "$arch-apple-macos15.0" *.swift -o "build/obj/MacDoc-$arch"
done
lipo -create build/obj/MacDoc-* -output "$APP/Contents/MacOS/MacDoc"
rm -rf build/obj
cp icon/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>MacDoc</string>
  <key>CFBundleDisplayName</key><string>MacDoc</string>
  <key>CFBundleIdentifier</key><string>local.diskhelper</string>
  <key>CFBundleExecutable</key><string>MacDoc</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$VERSION</string>
  <key>LSMinimumSystemVersion</key><string>15.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.utilities</string>
  <key>LSUIElement</key><true/>
  <key>NSBluetoothAlwaysUsageDescription</key><string>MacDoc reads the battery level of your connected mouse, keyboard and headphones. Nothing else.</string>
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
  # The certificate is self-made (not trusted by Apple), so name it by its fingerprint
  # and put its keychain in the search list while signing.
  SHA1=$(security find-certificate -a -Z -c "Disk Helper Signing" "$KC" | awk '/SHA-1/ { print $NF; exit }')
  OLD_LIST=("${(@f)$(security list-keychains -d user | sed 's/^ *"//; s/"$//')}")
  security list-keychains -d user -s "$KC" "${OLD_LIST[@]}"
  codesign --force --keychain "$KC" --sign "$SHA1" "$APP" || SIGN_FAILED=1
  security list-keychains -d user -s "${OLD_LIST[@]}"
  security delete-keychain "$KC"
  [[ -n "${SIGN_FAILED:-}" ]] && exit 1
  [[ "$P12" == build/* ]] && rm -f "$P12"
else
  codesign --force --sign - "$APP"
fi
codesign -dr - "$APP" 2>&1 | tail -1
echo "Built $APP ($VERSION)"

if [[ "${1:-}" == "--install" ]]; then
  pkill -x MacDoc 2>/dev/null || true
  # The app used to be called Disk Helper; remove that copy so only one runs.
  pkill -x DiskHelper 2>/dev/null || true
  rm -rf ~/Applications/"Disk Helper.app"
  mkdir -p ~/Applications
  rm -rf ~/Applications/"MacDoc.app"
  cp -R "$APP" ~/Applications/
  open ~/Applications/"MacDoc.app"
  echo "Installed ~/Applications/MacDoc.app"
fi
