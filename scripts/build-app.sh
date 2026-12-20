#!/bin/bash
# Builds Plainview.app into build/, signed ad hoc for use on this Mac. Extra arguments go to `swift build`.
# release.sh also sets OUTPUT (folder), VERSION and SIGN_IDENTITY.
set -euo pipefail
cd "$(dirname "$0")/.."

swift build -c release --product Plainview "$@"
binary="$(swift build -c release --show-bin-path "$@")/Plainview"
app="${OUTPUT:-build}/Plainview.app"
identity="${SIGN_IDENTITY:--}"

rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$binary" "$app/Contents/MacOS/Plainview"
# Debugging symbols name folders on this Mac.
strip -S -x "$app/Contents/MacOS/Plainview"
cp scripts/Info.plist "$app/Contents/Info.plist"
if [ -n "${VERSION:-}" ]; then
    plutil -replace CFBundleShortVersionString -string "$VERSION" "$app/Contents/Info.plist"
    plutil -replace CFBundleVersion -string "$VERSION" "$app/Contents/Info.plist"
fi
# Compiles the Icon Composer file. actool needs the full path, because its background service has its own folder.
# It can succeed without writing anything, so cp checks for its files.
icon="$(mktemp -d)"
trap 'rm -rf "$icon"' EXIT
xcrun actool "$PWD/Icon/AppIcon.icon" --compile "$icon" --platform macosx --minimum-deployment-target 26.0 --app-icon AppIcon \
    --output-partial-info-plist "$icon/partial.plist" --output-format human-readable-text --errors --warnings > "$icon/log" 2>&1 \
    || { cat "$icon/log" >&2; exit 1; }
cp "$icon/Assets.car" "$icon/AppIcon.icns" "$app/Contents/Resources/"
# The About window shows Credits.html.
scripts/licenses.sh > "$app/Contents/Resources/Credits.html"

options=()
[ "$identity" = "-" ] || options=(--options runtime --timestamp)
codesign --force ${options[@]+"${options[@]}"} --sign "$identity" "$app"
codesign --verify --strict "$app"
echo "Built $app"
