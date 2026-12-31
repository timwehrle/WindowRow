"""Reject malformed versions and stale releases before using signing credentials."""

import json
import re
import sys


def parse(version):
    number = r"(?:0|[1-9][0-9]*)"
    if not re.fullmatch(rf"{number}\.{number}\.{number}(-beta\.[1-9][0-9]*)?", version):
        raise ValueError(f"Expected X.Y.Z or X.Y.Z-beta.N, got {version!r}")
    return tuple(map(int, version.split("-")[0].split(".")))


def validate(version, releases):
    target = parse(version)
    for release in releases:
        tag = release["tagName"]
        if tag == f"v{version}":
            raise ValueError(f"{tag} already exists")
        if release["isLatest"] and target <= parse(tag.removeprefix("v")):
            raise ValueError(f"{version} must be newer than {tag}")


if __name__ == "__main__":
    validate(sys.argv[1], json.load(sys.stdin))
