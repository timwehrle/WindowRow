"""Forced SSH command installed on the VPS, independent of the uploaded site."""

import io
import os
from pathlib import Path
import re
import shutil
import sys
import tempfile
import xml.etree.ElementTree as ET
from zipfile import ZipFile

ROOT = Path("/var/www/windowrow.com")
APPCAST = Path("/var/www/windowrow.com-updates/appcast.xml")
LIMIT = 64 * 1024 * 1024


def publish_appcast(data):
    # The forced command never accepts a path or a caller-selected download host.
    namespace = "{http://www.andymatuschak.org/xml-namespaces/sparkle}"
    item, = ET.fromstring(data).findall("channel/item")
    version = item.findtext(namespace + "shortVersionString", "")
    build = int(item.findtext(namespace + "version"))
    enclosure = item.find("enclosure")
    base = "https://github.com/timwehrle/WindowRow/releases/download"
    if (
        not re.fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+", version)
        or enclosure.get("url") != f"{base}/v{version}/WindowRow-{version}.zip"
        or not enclosure.get(namespace + "edSignature")
    ):
        raise SystemExit("Invalid stable update")

    if APPCAST.exists():
        previous = APPCAST.read_bytes()
        if previous == data:
            return
        current = ET.fromstring(previous).findtext("channel/item/" + namespace + "version")
        if build <= int(current):
            raise SystemExit("Refusing to replace a newer or equal build")

    with tempfile.NamedTemporaryFile(dir=APPCAST.parent, delete=False) as output:
        temporary = Path(output.name)
        try:
            output.write(data)
            output.flush()
            temporary.chmod(0o644)
            temporary.replace(APPCAST)
        finally:
            temporary.unlink(missing_ok=True)


def publish():
    command = os.environ.get("SSH_ORIGINAL_COMMAND")
    if command == "publish-appcast":
        data = sys.stdin.buffer.read(1024 * 1024 + 1)
        if len(data) > 1024 * 1024:
            raise SystemExit("Appcast too large")
        return publish_appcast(data)
    if command != "publish":
        raise SystemExit("Unknown publishing command")

    data = sys.stdin.buffer.read(LIMIT + 1)
    if len(data) > LIMIT:
        raise SystemExit("Website archive too large")

    os.umask(0o022)
    with ZipFile(io.BytesIO(data)) as archive:
        if sum(entry.file_size for entry in archive.infolist()) > LIMIT:
            raise SystemExit("Website too large")

        release = Path(tempfile.mkdtemp(prefix="site.", dir=ROOT / "releases"))
        link = ROOT / (release.name + ".next")
        try:
            # ZipFile extracts symlinks as regular files inside the new directory.
            archive.extractall(release)
            for page in ("index.html", "docs/index.html", "changelog/index.html"):
                if not (release / page).is_file():
                    raise SystemExit(f"Missing {page}")
            release.chmod(0o755)
            link.symlink_to(release)
            link.replace(ROOT / "current")
        except BaseException:
            link.unlink(missing_ok=True)
            shutil.rmtree(release)
            raise


if __name__ == "__main__":
    publish()
