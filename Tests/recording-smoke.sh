#!/bin/zsh
set -eu
cd "$(dirname "$0")/.."
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
swiftc -swift-version 5 -target "$(uname -m)-apple-macos15.0" -D CHECKS Sources/*.swift Tests/RecordingSmoke.swift -o "$work/PointoRecordingCheck"
"$work/PointoRecordingCheck"
