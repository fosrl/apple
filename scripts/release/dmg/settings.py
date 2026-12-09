# dmgbuild settings for the Pangolin installer DMG, used by CI
# (scripts/release/build-mac.sh with DMG_TOOL=dmgbuild). They reproduce the
# layout of Pangolin_Installer.dmgcanvas, as read from the .DS_Store of the
# DMG Canvas-built 0.16.0 installer: a 600x360 window with no background
# image, 150px icons with 12pt labels below, Pangolin on the left and the
# Applications link on the right. If you change the layout in DMG Canvas,
# change it here too.
#
# Defines (dmgbuild -D): app = path to Pangolin.app, volume_icon = .icns path.

import os.path

app = defines["app"]  # noqa: F821 (dmgbuild provides defines)

format = "ULFO"  # LZFSE-compressed, as DMG Canvas makes it
filesystem = "APFS"

files = [app]
symlinks = {"Applications": "/Applications"}
icon = defines["volume_icon"]  # noqa: F821

window_rect = ((200, 120), (600, 360))
default_view = "icon-view"
show_status_bar = False
show_tab_view = False
show_toolbar = False
show_pathbar = False
show_sidebar = False
show_icon_preview = False

icon_size = 150
text_size = 12
label_pos = "bottom"
icon_locations = {
    os.path.basename(app): (162, 180),
    "Applications": (425, 180),
}
