import os

application = defines["app"]
files = [application, "Packaging/打开指南.html", "Packaging/首次打开必读.txt", defines["license"]]
symlinks = {"Applications": "/Applications"}
icon = os.path.join(application, "Contents/Resources/Pointo-Mist-v2.icns")
background = defines["background"]
window_rect = ((230, 165), (800, 620))
icon_locations = {
    "Pointo.app": (90, 130),
    "Applications": (275, 130),
    "打开指南.html": (430, 130),
    "首次打开必读.txt": (585, 130),
    "LICENSE.txt": (725, 130),
    # Finder also lays out these files when Show Hidden Files is enabled.
    ".background.tiff": (700, 266),
    ".VolumeIcon.icns": (700, 406),
}
icon_size = 80
text_size = 13
format = "UDZO"
