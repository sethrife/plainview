#!/bin/bash
# Makes a disk image for a release, without publishing anything: scripts/release.sh 0.1.0
#
# Signs ad hoc unless both of these are set:
#   SIGN_IDENTITY   such as "Developer ID Application: Name (TEAMID)"
#   NOTARY_PROFILE  a profile saved with `xcrun notarytool store-credentials`
set -euo pipefail
cd "$(dirname "$0")/.."
fail() { echo "release: $*" >&2; exit 1; }

version="${1:-}"
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || fail "give a version such as 0.1.0"
[ -s "docs/releases/$version.md" ] || fail "write docs/releases/$version.md first"
[ -z "$(git status --porcelain)" ] || fail "commit or remove your changes first"
! git rev-parse -q --verify "refs/tags/v$version" > /dev/null || fail "v$version is already tagged"
identity="${SIGN_IDENTITY:--}"
profile="${NOTARY_PROFILE:-}"
if [ "$identity" != "-" ] || [ -n "$profile" ]; then
    # Other certificates do not work on other Macs, and show an email address.
    [[ "$identity" == "Developer ID Application: "* ]] || fail "SIGN_IDENTITY must be a Developer ID Application certificate"
    [ -n "$profile" ] || fail "set NOTARY_PROFILE too"
fi

notarize() {
    # Checks the text, because notarytool can succeed for a rejected upload.
    local log; log="$(xcrun notarytool submit "$1" --keychain-profile "$profile" --wait | tee /dev/stderr)"
    grep -q "status: Accepted" <<< "$log" || fail "Apple did not accept $1"
}

folder="build/release/$version"
image="$folder/Plainview-$version.dmg"
work="$(mktemp -d)"
mounted=""
trap '[ -z "$mounted" ] || hdiutil detach -quiet "$mounted" || true; rm -rf "$work"' EXIT
rm -rf "$folder"
mkdir -p "$folder"

scripts/test.sh
OUTPUT="$work/image" VERSION="$version" SIGN_IDENTITY="$identity" scripts/build-app.sh --arch arm64 --arch x86_64
app="$work/image/Plainview.app"
if [ -n "$profile" ]; then
    ditto -c -k --keepParent "$app" "$work/Plainview.zip"
    notarize "$work/Plainview.zip"
    xcrun stapler staple "$app"
fi

ln -s /Applications "$work/image/Applications"
hdiutil create -quiet -volname "Plainview $version" -srcfolder "$work/image" -fs HFS+ -format UDZO "$image"
if [ -n "$profile" ]; then
    codesign --force --timestamp --sign "$identity" "$image"
    notarize "$image"
    xcrun stapler staple "$image"
fi

# Check what people will download, not what went into it.
mkdir "$work/mount"
hdiutil attach -quiet -readonly -nobrowse -mountpoint "$work/mount" "$image"
mounted="$work/mount"
app="$mounted/Plainview.app"
codesign --verify --strict --deep "$app"
[ "$(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")" = "$version" ] || fail "wrong version in the app"
[ -s "$app/Contents/Resources/Assets.car" ] || fail "no icon in the app"
[ -L "$mounted/Applications" ] || fail "no Applications link"
! grep -aqF "$HOME" "$app/Contents/MacOS/Plainview" || fail "the app contains the path of your home folder"
echo '{"a": 1}' > "$work/sample.json"
for arch in arm64 x86_64; do
    lipo "$app/Contents/MacOS/Plainview" -verify_arch "$arch" || fail "no $arch version"
    if arch "-$arch" /usr/bin/true 2> /dev/null; then
        arch "-$arch" "$app/Contents/MacOS/Plainview" --snapshot "$work/sample.json" "$work/$arch.png"
        [ -s "$work/$arch.png" ] || fail "the $arch version does not run"
    else
        echo "Not run here: $arch"
    fi
done

(cd "$folder" && shasum -a 256 "Plainview-$version.dmg" > "Plainview-$version.dmg.sha256")
git rev-parse HEAD > "$folder/commit"
echo "Made $image ($([ -n "$profile" ] && echo notarized || echo "signed ad hoc")). Nothing was published."
