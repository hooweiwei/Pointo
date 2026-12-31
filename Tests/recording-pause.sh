#!/bin/zsh
set -eu
cd "$(dirname "$0")/.."
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
# ffmpeg is only needed for this offline test, never for the app.
for color in blue green red; do
  ffmpeg -loglevel error -f lavfi -i "color=c=${color}:s=320x180:r=30:d=1" \
    -f lavfi -i "anullsrc=r=48000:cl=stereo" -t 1 -c:v libx264 -pix_fmt yuv420p -c:a aac "$work/$color.mp4"
done
swiftc -swift-version 5 -target "$(uname -m)-apple-macos15.0" -D CHECKS Sources/*.swift Tests/RecordingPause.swift -o "$work/PointoPause"
"$work/PointoPause" "$work"
