import os

application = defines["app"]
files = [application]
symlinks = {"Applications": "/Applications"}
icon = os.path.join(application, "Contents/Resources/Pointo-Mist-v2.icns")
background = defines["background"]
window_rect = ((230, 165), (560, 320))
icon_locations = {"Pointo.app": (140, 174), "Applications": (420, 174)}
icon_size = 104
text_size = 13
format = "UDZO"
