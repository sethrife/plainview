#!/bin/bash
# Builds build/Plainview.app, signed ad hoc for use on this Mac.
set -euo pipefail
cd "$(dirname "$0")/.."

swift build -c release --product Plainview "$@"
binary="$(swift build -c release --show-bin-path "$@")/Plainview"
app="build/Plainview.app"

rm -rf "$app"
mkdir -p "$app/Contents/MacOS"
cp "$binary" "$app/Contents/MacOS/Plainview"
cp scripts/Info.plist "$app/Contents/Info.plist"
codesign --force --sign - "$app"
codesign --verify --strict "$app"
echo "Built $app"
