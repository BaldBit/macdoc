#!/bin/zsh
# Builds "build/MacDoc.app" for Apple silicon and Intel Macs (macOS 15 or later).
#   ./build.sh            build only
#   ./build.sh --install  build, then install in ~/Applications and open it
# VERSION=1.2.0 ./build.sh sets the version shown in Finder.
# FEED_URL=http://127.0.0.1:8777/appcast.xml ./build.sh makes a copy that looks for
# updates there instead of on GitHub, for trying an update before releasing it.
set -euo pipefail
cd "$(dirname "$0")"

VERSION="${VERSION:-1.0.2}"
APP="build/MacDoc.app"

# Sparkle installs updates. One pinned release is fetched from its official GitHub page
# and checked against this fingerprint, so every build uses exactly the same file.
SPARKLE_VERSION=2.11.1
SPARKLE_SHA256=d1ab0b72bb04127d1bc3c530a65521a69399149c772d18937e4b5a18a73ade98
SPARKLE="vendor/Sparkle-$SPARKLE_VERSION"
if [[ ! -d "$SPARKLE/Sparkle.framework" ]]; then
  mkdir -p "$SPARKLE"
  curl -sSL -o "$SPARKLE.tar.xz" "https://github.com/sparkle-project/Sparkle/releases/download/$SPARKLE_VERSION/Sparkle-$SPARKLE_VERSION.tar.xz"
  echo "$SPARKLE_SHA256  $SPARKLE.tar.xz" | shasum -a 256 -c - >/dev/null || { echo "Sparkle download doesn't match its fingerprint"; rm -rf "$SPARKLE" "$SPARKLE.tar.xz"; exit 1; }
  tar -xJf "$SPARKLE.tar.xz" -C "$SPARKLE"
fi
[[ "${1:-}" == "--fetch-only" ]] && exit 0

rm -rf build
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APP/Contents/Frameworks" build/obj

for arch in arm64 x86_64; do
  swiftc -O -j 4 -swift-version 5 -parse-as-library -target "$arch-apple-macos15.0" \
    -F "$SPARKLE" -framework Sparkle -Xlinker -rpath -Xlinker @executable_path/../Frameworks \
    *.swift -o "build/obj/MacDoc-$arch"
done
lipo -create build/obj/MacDoc-* -output "$APP/Contents/MacOS/MacDoc"
rm -rf build/obj
cp icon/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
cp LICENSE "$APP/Contents/Resources/LICENSE.txt"
cp "$SPARKLE/LICENSE" "$APP/Contents/Resources/Sparkle-LICENSE.txt"
# MacDoc isn't sandboxed, so Sparkle's XPC helpers (only for sandboxed apps) are left out.
ditto "$SPARKLE/Sparkle.framework" "$APP/Contents/Frameworks/Sparkle.framework"
rm -rf "$APP/Contents/Frameworks/Sparkle.framework/Versions/B/XPCServices" "$APP/Contents/Frameworks/Sparkle.framework/XPCServices"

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
  <key>NSHumanReadableCopyright</key><string>© 2026 BaldBit. MIT License.</string>
  <key>LSMinimumSystemVersion</key><string>15.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.utilities</string>
  <key>LSUIElement</key><true/>
  <key>SUFeedURL</key><string>${FEED_URL:-https://github.com/BaldBit/macdoc/releases/latest/download/appcast.xml}</string>
  <key>SUPublicEDKey</key><string>rneA7BHF1rB89Salz7n/4Fyko4jsyyupBw99k++vWz4=</string>
  <key>SUEnableAutomaticChecks</key><true/>
  <key>SURequireSignedFeed</key><true/>
  <key>SUVerifyUpdateBeforeExtraction</key><true/>
  <key>NSBluetoothAlwaysUsageDescription</key><string>MacDoc reads the battery level of your connected mouse, keyboard and headphones. Nothing else.</string>
  <key>NSAudioCaptureUsageDescription</key><string>MacDoc plays an app's sound at the volume and on the speaker you choose. The sound is never saved or sent.</string>
  <key>NSAppleEventsUsageDescription</key><string>MacDoc asks Finder to move an app to the Trash when macOS wants an administrator for it.</string>
</dict>
</plist>
PLIST

# The hardened runtime keeps other software from loading its code into MacDoc and using its
# Full Disk Access. Two exceptions: Sparkle has no Apple team to match (the certificate is
# self-made), and MacDoc asks Finder to trash apps that need an administrator.
ENTITLEMENTS="build/entitlements.plist"
cat > "$ENTITLEMENTS" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>com.apple.security.cs.disable-library-validation</key><true/>
  <key>com.apple.security.automation.apple-events</key><true/>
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
# Sparkle's helpers are signed first, then the framework, then the app around them.
sign_all() {
  local F="$APP/Contents/Frameworks/Sparkle.framework"
  codesign --force "$@" -o runtime "$F/Versions/B/Autoupdate"
  codesign --force "$@" -o runtime "$F/Versions/B/Updater.app"
  codesign --force "$@" "$F"
  codesign --force "$@" -o runtime --entitlements "$ENTITLEMENTS" "$APP"
}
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
  sign_all --keychain "$KC" --sign "$SHA1" || SIGN_FAILED=1
  security list-keychains -d user -s "${OLD_LIST[@]}"
  security delete-keychain "$KC"
  [[ -n "${SIGN_FAILED:-}" ]] && exit 1
  [[ "$P12" == build/* ]] && rm -f "$P12"
else
  sign_all --sign -
fi
codesign --verify --deep --strict "$APP"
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
