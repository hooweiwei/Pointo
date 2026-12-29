#!/bin/zsh
set -eu
cd "$(dirname "$0")/.."
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
swiftc -Osize -whole-module-optimization -swift-version 5 -target "$(uname -m)-apple-macos14.0" -import-objc-header Tests/Isolation.h -D CHECKS Sources/*.swift Tests/Isolation.swift -o "$work/PointoIsolation"
if (( $# == 0 )); then set -- single settingsOnly editorOnly split combined plain remote; fi
for mode in "$@"; do
  TMPDIR="$work/" "$work/PointoIsolation" "$mode"
done
