"""Writes the DMG window's layout (.DS_Store) on a mounted volume named "MOSS Mail":

    python3 -m venv build/dmg-tools/venv && build/dmg-tools/venv/bin/pip install ds_store==1.3.1 mac_alias==2.2.2
    build/dmg-tools/venv/bin/python scripts/dmg/layout.py "/Volumes/MOSS Mail"

Finder would write the same by hand. The result is kept in the repo (scripts/dmg/DS_Store), so a release needs neither
these packages nor Finder: run this again only to change the window.
"""
import sys
from ds_store import DSStore
from mac_alias import Alias, Bookmark

volume = sys.argv[1]
picture = volume + "/.background/background.tiff"
with DSStore.open(volume + "/.DS_Store", "w+") as d:
    d["."]["vSrn"] = ("long", 1)
    d["."]["bwsp"] = {
        "ShowStatusBar": False, "ShowToolbar": False, "ShowTabView": False, "ShowPathbar": False, "ShowSidebar": False,
        "ContainerShowSidebar": False, "PreviewPaneVisibility": False, "SidebarWidth": 0,
        # 28 is the title bar.
        "WindowBounds": "{{360, 240}, {640, 428}}",
    }
    d["."]["icvl"] = ("type", b"icnv")
    d["."]["icvp"] = {
        "viewOptionsVersion": 1, "backgroundType": 2, "backgroundImageAlias": Alias.for_file(picture).to_bytes(),
        "backgroundColorRed": 1.0, "backgroundColorGreen": 1.0, "backgroundColorBlue": 1.0,
        "gridOffsetX": 0.0, "gridOffsetY": 0.0, "gridSpacing": 100.0, "arrangeBy": "none", "showIconPreview": True,
        "showItemInfo": False, "labelOnBottom": True, "textSize": 13.0, "iconSize": 112.0, "scrollPositionX": 0.0, "scrollPositionY": 0.0,
    }
    d["MOSS Mail.app"]["Iloc"] = (180, 200)
    d["Applications"]["Iloc"] = (460, 200)
