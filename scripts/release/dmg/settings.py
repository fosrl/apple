# dmgbuild settings for the Pangolin installer DMG, used by CI
# (scripts/release/build-mac.sh with DMG_TOOL=dmgbuild).
#
# The Finder layout that ships is not the one written from these settings:
# build-mac.sh replaces the image's .DS_Store with scripts/release/dmg/DS_Store,
# the layout file of the DMG Canvas-built 0.16.0 installer, because dmgbuild
# stores the window frame from the bottom of the screen and DMG Canvas stores
# the content area from the top. The values below match it as closely as
# dmgbuild can (600x360 at 200,120, no background image, 150px icons, 12pt
# labels below, Pangolin on the left, Applications on the right). If you
# change the layout in DMG Canvas, replace DS_Store with the .DS_Store of a
# DMG built from the new template.
#
# Defines (dmgbuild -D): app = path to Pangolin.app, volume_icon = .icns path,
# format = disk image format (default ULFO; build-mac.sh builds UDRW, swaps
# the .DS_Store, then converts to ULFO).

import os.path

app = defines["app"]  # noqa: F821 (dmgbuild provides defines)

format = defines.get("format", "ULFO")  # noqa: F821 (ULFO: LZFSE, as DMG Canvas makes it)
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
