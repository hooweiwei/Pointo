#!/bin/zsh
set -eu
cd "$(dirname "$0")/.."
dir=$(mktemp -d)
trap 'rm -rf "$dir"' EXIT
app="$dir/Pointo.app/Contents"
mkdir -p "$app/MacOS" "$app/Resources"
cp Info.plist "$app/"
plutil -replace CFBundleIdentifier -string "com.weiwei.pointo.test.$(uuidgen)" "$app/Info.plist"
cp -R Resources/{Hugeicons,Tabler,Kubai} UI/PointoIcons/{Pointo-Mist-v2.icns,PointoV2Template.svg} "$app/Resources/"
swiftc -swift-version 5 -target "$(uname -m)-apple-macos14.0" -Osize -whole-module-optimization -D WINDOW_SMOKE Sources/*.swift Tests/WindowSmoke.swift -o "$app/MacOS/Pointo"
codesign -fs - "$dir/Pointo.app"
"$app/MacOS/Pointo" -singleProcess YES
"$app/MacOS/Pointo"
WINDOW_FAIL_START=1 "$app/MacOS/Pointo"
