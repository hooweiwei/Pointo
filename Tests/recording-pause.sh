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
if [[ "${1:-}" == --hour ]]; then
  ffmpeg -loglevel error -f lavfi -i "color=c=teal:s=160x90:r=30:d=600" \
    -f lavfi -i "anullsrc=r=48000:cl=stereo" -t 600 -c:v libx264 -preset ultrafast -bf 0 \
    -pix_fmt yuv420p -c:a aac "$work/ten-minutes.mp4"
fi
swiftc -swift-version 5 -target "$(uname -m)-apple-macos15.0" -D CHECKS Sources/*.swift Tests/RecordingPause.swift -o "$work/PointoPause"
"$work/PointoPause" "$work"
