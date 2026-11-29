# dmgbuild settings for Parra's installer window. package-dmg.sh passes the app path as -D app=…
# dmgbuild writes the window layout itself, so packaging needs no Finder scripting.
import os

app = defines["app"]  # noqa: F821 (provided by dmgbuild)

format = "UDZO"
files = [app]

# DMGBackground@2x.png next to it is picked up for Retina screens.
background = "Resources/DMGBackground.png"
# Only Parra is in the window: opening it from here installs it (see SelfInstall.swift).
# The window size includes Finder's 28 pt title bar; the content matches the 440 × 300 background.
window_rect = ((200, 140), (440, 328))
default_view = "icon-view"
icon_size = 112
text_size = 13
icon_locations = {os.path.basename(app): (220, 170)}

show_status_bar = False
show_tab_view = False
show_toolbar = False
show_pathbar = False
show_sidebar = False
show_icon_preview = False
