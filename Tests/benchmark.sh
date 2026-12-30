#!/bin/zsh
set -eu
cd "$(dirname "$0")/.."
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
swiftc -Osize -whole-module-optimization -swift-version 5 -target "$(uname -m)-apple-macos15.0" -D CHECKS Sources/*.swift Tests/Benchmark.swift -o "$work/PointoBench"
for mode in "${@:-normal}"; do
  echo "$mode"
  TMPDIR="$work/" "$work/PointoBench" "$mode"
done
