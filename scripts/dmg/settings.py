"""Finder layout for dmgbuild. Only the release app and Applications link are visible."""
import os

stage = defines["stage"]
format = "UDZO"
filesystem = "HFS+"
files = [os.path.join(stage, "SafariBridge.app")]
symlinks = {"Applications": "/Applications"}
icon = os.path.join(stage, "Bridge.icns")
background = os.path.join(stage, "install.png")
window_rect = ((160, 160), (600, 350))
icon_locations = {"SafariBridge.app": (151, 191), "Applications": (449, 191)}
icon_size = 106
text_size = 14
