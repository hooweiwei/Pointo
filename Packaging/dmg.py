import os

application = defines["app"]
files = [application, "Packaging/首次打开必读.txt", defines["license"]]
symlinks = {"Applications": "/Applications"}
icon = os.path.join(application, "Contents/Resources/Pointo-Mist-v2.icns")
background = defines["background"]
window_rect = ((230, 165), (800, 620))
icon_locations = {
    "Pointo.app": (120, 130),
    "Applications": (340, 130),
    "首次打开必读.txt": (530, 130),
    "LICENSE.txt": (700, 130),
}
icon_size = 80
text_size = 13
format = "UDZO"
