#!/bin/bash
# Exercise the real Sparkle generator with a disposable signing key and app copy.
set -euo pipefail

root=$PWD
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cd "$work"
ln -s "$root/DerivedData" DerivedData
ln -s "$root/Scripts" Scripts
mkdir -p .build/dist/updates Website/src/releases
app="Window Row.app"
# CI builds unsigned frameworks. Use a minimal test bundle so a stale nested
# framework signature cannot invalidate the disposable app's ad hoc signature.
source_app="${1:?Expected absolute path to a built app}"
mkdir -p "$app/Contents/MacOS"
plist="$app/Contents/Info.plist"
cp "$source_app/Contents/Info.plist" "$plist"
cp "$source_app/Contents/MacOS/Window Row" "$app/Contents/MacOS/"
export VERSION=1.2.3 GITHUB_RUN_NUMBER=42
printf '### Fixed\n\n- Scrolling & **focus** in two windows.\n' > Website/src/releases/1.2.3.md
swift - > test-public <<'SWIFT'
import CryptoKit
import Foundation

let key = Curve25519.Signing.PrivateKey()
try key.rawRepresentation.base64EncodedData().write(to: URL(fileURLWithPath: "test-key"))
print(key.publicKey.rawRepresentation.base64EncodedString())
SWIFT
plutil -replace SUPublicEDKey -string "$(cat test-public)" "$plist"
plutil -replace CFBundleShortVersionString -string "$VERSION" "$plist"
plutil -replace CFBundleVersion -string "$GITHUB_RUN_NUMBER" "$plist"
codesign --force --sign - "$app"
ditto -c -k --keepParent "$app" ".build/dist/updates/WindowRow-$VERSION.zip"
SPARKLE_PRIVATE_KEY=$(cat test-key) Scripts/release/appcast.sh
grep -Fq 'https://windowrow.com/changelog/' .build/dist/updates/appcast.xml

releases='[{"tagName":"v1.0.0","isLatest":true}]'
python3 Scripts/release/version.py 1.1.0-beta.1 <<< "$releases"
for invalid in 0.9.9 1.0.0 1.0.0-beta.1 01.2.3 ../123 v1.2.3; do
    if python3 Scripts/release/version.py "$invalid" <<< "$releases" 2>/dev/null; then
        echo "Unexpectedly accepted version $invalid" >&2
        exit 1
    fi
done

# Run the VPS handler against the actual feed, with no network or production paths.
python3 - "$root/.github/scripts/publish-website.py" <<'PY'
from pathlib import Path
import runpy
import sys

publish = runpy.run_path(sys.argv[1])["publish_appcast"]
target = Path("published.xml")
publish.__globals__["APPCAST"] = target
feed = Path(".build/dist/updates/appcast.xml").read_bytes()
publish(feed)
publish(feed)
for invalid in (feed.replace(b">42<", b">41<"), feed.replace(b"github.com", b"example.org")):
    try:
        publish(invalid)
    except SystemExit:
        continue
    raise AssertionError("Invalid appcast was accepted")
assert target.read_bytes() == feed
PY
