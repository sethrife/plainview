#!/bin/bash
# Publishes a disk image made by release.sh on GitHub Releases: scripts/publish.sh 0.1.0
# Pushes the tag and uploads the files. Asks first.
set -euo pipefail
cd "$(dirname "$0")/.."
fail() { echo "publish: $*" >&2; exit 1; }

version="${1:-}"
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || fail "give a version such as 0.1.0"
folder="build/release/$version"
image="$folder/Plainview-$version.dmg"
notes="docs/releases/$version.md"
[ -f "$folder/commit" ] || fail "run scripts/release.sh $version first"
(cd "$folder" && shasum -a 256 -c --status "Plainview-$version.dmg.sha256") || fail "the disk image changed since it was made"
commit="$(cat "$folder/commit")"
[ "$commit" = "$(git rev-parse HEAD)" ] || fail "the disk image was made from another commit"
[ -z "$(git status --porcelain)" ] || fail "commit or remove your changes first"
git remote get-url origin > /dev/null 2>&1 || fail "there is no GitHub repository yet"
git fetch -q origin
git merge-base --is-ancestor "$commit" origin/main 2> /dev/null || fail "push main to GitHub first"
gh auth status > /dev/null 2>&1 || fail "sign in with: gh auth login"

echo "This publishes Plainview $version ($commit) at $(git remote get-url origin):"
cat "$notes"
read -r -p "Type $version to publish: " answer || true
[ "$answer" = "$version" ] || fail "nothing was published"
git tag "v$version" "$commit"
git push -q origin "refs/tags/v$version"
gh release create "v$version" "$image" "$image.sha256" --verify-tag --title "Plainview $version" --notes-file "$notes"
