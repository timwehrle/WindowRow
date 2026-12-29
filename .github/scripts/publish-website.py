"""Forced SSH command installed on the VPS, independent of the uploaded site."""

import io
import os
from pathlib import Path
import shutil
import sys
import tempfile
from zipfile import ZipFile

ROOT = Path("/var/www/windowrow.com")
LIMIT = 64 * 1024 * 1024


def publish():
    if os.environ.get("SSH_ORIGINAL_COMMAND") != "publish":
        raise SystemExit("Only website publishing is allowed")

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
