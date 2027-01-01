#!/bin/bash
set -euo pipefail

app=".build/export/Window Row.app"
dmg=".build/dist/WindowRow-$VERSION.dmg"
key="$RUNNER_TEMP/windowrow.p8"
trap 'rm -f "$key"' EXIT
(umask 077; printf '%s' "${APPLE_API_KEY_BASE64:?}" | base64 -D > "$key")
unset APPLE_API_KEY_BASE64

notarize() {
    xcrun notarytool submit "$1" --key "$key" --key-id "${APPLE_API_KEY_ID:?}" \
        --issuer "${APPLE_API_ISSUER_ID:?}" --wait --timeout 20m
    xcrun stapler staple "$2"
    xcrun stapler validate "$2"
}

mkdir -p .build/dist/updates
ditto -c -k --keepParent "$app" .build/WindowRow.zip
notarize .build/WindowRow.zip "$app"
syspolicy_check distribution "$app"
ditto -c -k --keepParent "$app" ".build/dist/updates/WindowRow-$VERSION.zip"

Scripts/release/dmg.sh "$app" "$dmg"
codesign --sign "Developer ID Application: Tim Wehrle (9C2C8XK2UW)" --timestamp "$dmg"
notarize "$dmg" "$dmg"
codesign --verify --strict "$dmg"
(cd .build/dist && shasum -a 256 "WindowRow-$VERSION.dmg" "updates/WindowRow-$VERSION.zip" | sed 's|  updates/|  |' > SHA256SUMS)
