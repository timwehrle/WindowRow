#!/bin/bash
set -euo pipefail

app="${1:?Expected Window Row.app path}"
output="${2:?Expected DMG path}"
tools=.build/finder
if [[ ! -x "$tools/bin/python" ]]; then
    /usr/bin/python3 -m venv "$tools"
fi
"$tools/bin/python" -m pip install --disable-pip-version-check \
    --only-binary=:all: --require-hashes -r Scripts/release/requirements.txt

work=$(mktemp -d)
volume="$work/Window Row"
cleanup() {
    if [[ -d "$volume" ]]; then diskutil eject "$volume" || return; fi
    rm -f "$work/source.dmg" "$work/installer.dmg"
    rmdir "$work"
}
trap cleanup EXIT

diskutil image create blank --volumeName "Window Row" --size 128M "$work/source.dmg"
diskutil image attach --nobrowse --mountPoint "$volume" "$work/source.dmg"
ditto "$app" "$volume/Window Row.app"
ln -s /Applications "$volume/Applications"
swift Scripts/release/background.swift "$volume/.background.tiff"
"$tools/bin/python" Scripts/release/dmg.py "$volume"
diskutil eject "$volume"

diskutil image create from --format UDZO "$work/source.dmg" "$work/installer.dmg"
diskutil image attach --readOnly --nobrowse --mountPoint "$volume" "$work/installer.dmg"
codesign --verify --deep --strict "$volume/Window Row.app"
test "$(readlink "$volume/Applications")" = /Applications
test -s "$volume/.DS_Store"
test -s "$volume/.background.tiff"
diskutil eject "$volume"
mv "$work/installer.dmg" "$output"
