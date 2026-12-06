#!/bin/sh
# Builds a release binary and wraps it in build/Conga.app.
set -eu

cd "$(dirname "$0")/.."

swift build -c release
app=build/Conga.app
rm -rf "$app"
mkdir -p "$app/Contents/MacOS"
cp "$(swift build -c release --show-bin-path)/Conga" "$app/Contents/MacOS/Conga"
cp Resources/Info.plist "$app/Contents/Info.plist"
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
