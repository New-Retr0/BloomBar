"""After ./build-menu-bar.sh --distribution, run dmgbuild -s scripts/dmg-settings.py BloomBar BloomBar.dmg."""
import os

app = os.path.abspath("build/BloomBar for Darkbloom.app")
files = [app]
symlinks = {"Applications": "/Applications"}
icon = os.path.join(app, "Contents/Resources/AppIcon.icns")
background = "builtin-arrow"
window_rect = ((180, 160), (640, 260))
icon_locations = {os.path.basename(app): (150, 115), "Applications": (490, 115)}
icon_size = 100
text_size = 13
format = "UDZO"
filesystem = "HFS+"
