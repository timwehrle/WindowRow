"""Write Finder's icon view on the mounted volume so its background alias is portable."""

from pathlib import Path
import sys

from ds_store import DSStore
from mac_alias import Alias, Bookmark
from mac_alias.bookmark import kBookmarkPath

# macOS reports /private/var as the mount path even when mktemp uses /var.
# Resolve that symlink before calculating the volume-relative background path.
volume = Path(sys.argv[1]).resolve()
background = str(volume / ".background.tiff")
with DSStore.open(str(volume / ".DS_Store"), "w+") as store:
    root = store["."]
    root["vSrn"] = ("long", 1)
    root["icvl"] = ("type", b"icnv")
    root["bwsp"] = {
        "WindowBounds": "{{160, 160}, {640, 444}}",
        "ShowToolbar": False,
        "ShowSidebar": False,
        "ShowStatusBar": False,
        "ShowPathbar": False,
        "ShowTabView": False,
        "SidebarWidth": 180,
        "PreviewPaneVisibility": False,
        "ContainerShowSidebar": False,
    }
    root["icvp"] = {
        "gridOffsetX": 0.0,
        "gridOffsetY": 0.0,
        "gridSpacing": 100.0,
        "scrollPositionX": 0.0,
        "scrollPositionY": 0.0,
        "showIconPreview": False,
        "showItemInfo": False,
        "viewOptionsVersion": 1,
        "backgroundType": 2,
        "backgroundColorRed": 1.0,
        "backgroundColorGreen": 1.0,
        "backgroundColorBlue": 1.0,
        "backgroundImageAlias": Alias.for_file(background).to_bytes(),
        "arrangeBy": "none",
        "labelOnBottom": True,
        "iconSize": 108.0,
        "textSize": 13.0,
    }
    root["pBBk"] = Bookmark.for_file(background)
    store["Window Row.app"]["Iloc"] = (198, 222)
    store["Applications"]["Iloc"] = (442, 222)


with DSStore.open(str(volume / ".DS_Store"), "r") as store:
    if store["."]["pBBk"][kBookmarkPath] != [".background.tiff"]:
        raise SystemExit("Finder background points outside the installer volume")
