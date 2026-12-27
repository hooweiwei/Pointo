#!/bin/zsh
set -eu
cd "$(dirname "$0")/.."
version=$(plutil -extract CFBundleShortVersionString raw Info.plist)
work=$(mktemp -d "$PWD/build/dmg.XXXXXX")
mounted=""
cleanup() {
  if [[ -n "$mounted" ]]; then hdiutil detach "$mounted" -quiet || return 1; fi
  rm -rf "$work"
}
trap cleanup EXIT
swift Packaging/Background.swift "$work"
for arch in arm64 x86_64; do
  stem="Pointo-$version-macOS-$arch"
  ditto -x -k "build/$stem.zip" "$work/$arch"
  dmgbuild -s Packaging/dmg.py -Dapp="$work/$arch/Pointo.app" -Dbackground="$work/Install.png" "Pointo $version ($arch)" "$work/$stem.dmg"
  hdiutil verify -quiet "$work/$stem.dmg"
  hdiutil attach -quiet -readonly -nobrowse -mountpoint "$work/volume" "$work/$stem.dmg"
  mounted="$work/volume"
  [[ "$(readlink "$mounted/Applications")" == /Applications ]]
  [[ -s "$mounted/.DS_Store" ]]
  [[ "$(lipo -archs "$mounted/Pointo.app/Contents/MacOS/Pointo")" == "$arch" ]]
  cmp Info.plist "$mounted/Pointo.app/Contents/Info.plist"
  codesign --verify --strict "$mounted/Pointo.app"
  hdiutil detach "$mounted" -quiet
  mounted=""
  (cd "$work" && shasum -a 256 "$stem.dmg" > "$stem.dmg.sha256")
done
mv "$work"/*.dmg "$work"/*.dmg.sha256 build/
