#!/bin/bash
set -euo pipefail

# Use the Sparkle tools from the same pinned package that shipped in the app.
sparkle=DerivedData/SourcePackages/artifacts/sparkle/Sparkle/bin
prefix="https://github.com/timwehrle/WindowRow/releases/download/v$VERSION/"
cp "Website/src/releases/$VERSION.md" ".build/dist/updates/WindowRow-$VERSION.md"
printf '%s' "${SPARKLE_PRIVATE_KEY:?}" | "$sparkle/generate_appcast" \
    --ed-key-file - --maximum-deltas 0 --embed-release-notes \
    --full-release-notes-url https://windowrow.com/changelog/ \
    --download-url-prefix "$prefix" .build/dist/updates

python3 - "$prefix" "$VERSION" "$GITHUB_RUN_NUMBER" <<'PY'
from pathlib import Path
import sys
import xml.etree.ElementTree as ET

prefix, version, build = sys.argv[1:]
dist = Path(".build/dist/updates")
archive = dist / f"WindowRow-{version}.zip"
item, = ET.parse(dist / "appcast.xml").findall("channel/item")
enclosure = item.find("enclosure")
namespace = "{http://www.andymatuschak.org/xml-namespaces/sparkle}"
if (item.findtext(namespace + "version") != build
        or item.findtext("description", "").strip() != archive.with_suffix(".md").read_text().strip()
        or not enclosure.get(namespace + "edSignature")
        or enclosure.get("url") != prefix + archive.name or int(enclosure.get("length")) != archive.stat().st_size):
    raise SystemExit("Sparkle feed does not match the signed release")
PY
