#!/bin/sh
# Builds a release binary and wraps it in build/Conga.app.
set -eu

cd "$(dirname "$0")/.."

swift build -c release
app=build/Conga.app
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$(swift build -c release --show-bin-path)/Conga" "$app/Contents/MacOS/Conga"
# The app draws its own icon; iconutil packs it.
iconset=build/Conga.iconset
rm -rf "$iconset"
"$app/Contents/MacOS/Conga" --write-iconset "$iconset"
iconutil --convert icns --output "$app/Contents/Resources/Conga.icns" "$iconset"
rm -rf "$iconset"
cp Resources/Info.plist "$app/Contents/Info.plist"
# A release build takes its version from the tag (v1.2.3 → 1.2.3).
if [ -n "${CONGA_VERSION:-}" ]; then
    /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $CONGA_VERSION" "$app/Contents/Info.plist"
fi
# A stable identity keeps Accessibility and Screen Recording grants across builds;
# ad-hoc signing makes every build a new app to the permission system.
identity="${CONGA_SIGN_IDENTITY:-Conga Development}"
if security find-identity -p codesigning | grep -qF "\"$identity\""; then
    codesign --force --sign "$identity" "$app"
    echo "Built $app, signed with \"$identity\""
else
    codesign --force --sign - "$app"
    echo "Built $app, ad-hoc signed (no \"$identity\" certificate in the keychain)"
fi
