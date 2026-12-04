#!/bin/bash
# Builds the phone app and the native Mac app, and installs Tandem.app to ~/Applications.
#   ./build.sh            build + install + (re)launch
#   ./build.sh --no-apk   skip the Android build (reuse the last APK)
set -euo pipefail
cd "$(dirname "$0")"

apk=android/build/outputs/apk/release/android-release.apk
if [ "${1:-}" != "--no-apk" ]; then
  echo "==> Android app"
  ./gradlew -q :android:assembleRelease
fi

echo "==> Hotspot helper"
hotspot/build.sh >/dev/null

echo "==> Mac app"
(cd mac-app && swift build -c release)

echo "==> Bundling Tandem.app"
app=mac-app/build/Tandem.app
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp mac-app/.build/release/Tandem "$app/Contents/MacOS/Tandem"
cp mac-app/Info.plist "$app/Contents/Info.plist"
cp "$apk" "$app/Contents/Resources/tandem.apk"
cp "$(brew --prefix scrcpy)/share/scrcpy/scrcpy-server" "$app/Contents/Resources/scrcpy-server"
cp shared/res/font/google_sans_flex.ttf "$app/Contents/Resources/"
cp hotspot/build/tandem-hotspot.jar "$app/Contents/Resources/"
if [ ! -f mac-app/Tandem.icns ]; then
  tmp="$(mktemp -d)/Tandem.iconset"
  swift tools/make-icon.swift "$tmp"
  iconutil -c icns "$tmp" -o mac-app/Tandem.icns
fi
cp mac-app/Tandem.icns "$app/Contents/Resources/Tandem.icns"
# A stable local identity keeps macOS permissions (Accessibility, Local Network…) across
# rebuilds; ad-hoc signatures change every build and macOS forgets the grants.
if security find-certificate -c "Tandem Local Signing" >/dev/null 2>&1; then
  codesign --force --sign "Tandem Local Signing" "$app" >/dev/null 2>&1 || codesign --force --sign - "$app" >/dev/null
else
  codesign --force --sign - "$app" >/dev/null
fi

echo "==> Installing to ~/Applications"
pkill -x Tandem 2>/dev/null || true
mkdir -p ~/Applications
rm -rf ~/Applications/Tandem.app
cp -R "$app" ~/Applications/
open ~/Applications/Tandem.app
echo "Installed: ~/Applications/Tandem.app (opens at login)"
