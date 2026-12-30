#!/bin/zsh
set -eu
cd "$(dirname "$0")"
mkdir -p build
work=$(mktemp -d "$PWD/build/pointo.XXXXXX")
trap 'rm -rf "$work"' EXIT
app="$work/Pointo.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
binary="$app/Contents/MacOS/Pointo"
compile_arch() {
  swiftc -swift-version 5 -target "$1-apple-macos15.0" -Osize -whole-module-optimization Sources/*.swift -o "$2"
}
cp -R Resources/Kubai Resources/Tabler "$app/Contents/Resources/"
glyphs="$app/Contents/Resources/Hugeicons"
cp -R Resources/Hugeicons "$glyphs"
for asset in line shape rectangle arrow-up-right master-arrow-up-right round-rectangle oval zoom-in-area bold alert-circle trash; do
  [[ -s "$glyphs/$asset.svg" ]] || { echo "Missing Hugeicons/$asset.svg" >&2; exit 1; }
done
cp Info.plist "$app/Contents/"
cp LICENSE "$app/Contents/Resources/LICENSE.txt"
for asset in Resources/*.(icns|png|pdf)(N); do cp "$asset" "$app/Contents/Resources/"; done
cp UI/PointoIcons/{Pointo-Mist-v2.icns,PointoV2Template.svg} "$app/Contents/Resources/"
package_app() {
  local target="$1" archive="Pointo-$version-macOS-$1.zip"
  local check="$work/check-$target"
  codesign --force --sign - "$app"
  ditto -c -k --sequesterRsrc --keepParent "$app" "$work/$archive"
  ditto -x -k "$work/$archive" "$check"
  codesign --verify --strict --all-architectures "$check/Pointo.app"
  cmp LICENSE "$check/Pointo.app/Contents/Resources/LICENSE.txt"
  local exe="$check/Pointo.app/Contents/MacOS/Pointo"
  if [[ "$target" == universal ]]; then
    lipo "$exe" -verify_arch arm64 x86_64
  elif [[ "$(lipo -archs "$exe")" != "$target" ]]; then
    echo "Unexpected architecture for $archive" >&2
    exit 1
  fi
  (cd "$work" && shasum -a 256 "$archive" > "$archive.sha256")
  echo "$archive  $(lipo -archs "$exe")"
}

version=$(plutil -extract CFBundleShortVersionString raw Info.plist)
case "${1:-}" in
  --split|--release)
    compile_arch arm64 "$work/arm64"
    compile_arch x86_64 "$work/x86_64"
    for arch in arm64 x86_64; do
      cp "$work/$arch" "$binary"
      package_app "$arch"
    done
    if [[ "$1" == --release ]]; then
      lipo -create "$work/arm64" "$work/x86_64" -output "$binary"
      package_app universal
    fi
    mv "$work"/*.zip "$work"/*.zip.sha256 build/
    if [[ "$1" == --split ]]; then exit 0; fi
    ;;
  "")
    compile_arch "$(uname -m)" "$binary"
    codesign --force --sign - "$app"
    codesign --verify --strict "$app"
    ;;
  *) echo "Usage: ./build.sh [--split|--release]" >&2; exit 2 ;;
esac
if [[ -d Pointo.app ]]; then mv Pointo.app "$work/previous.app"; fi
mv "$app" Pointo.app
du -sh Pointo.app
