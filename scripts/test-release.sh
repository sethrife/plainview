#!/bin/bash
# Tests release.sh and publish.sh in a temporary copy, with stand-ins for GitHub, Apple and the test run.
# Publishes nothing.
set -euo pipefail
cd "$(dirname "$0")/.."
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
real_swift="$(command -v swift)"
export CALLS="$work/calls" REAL_SWIFT="$real_swift"
export GIT_AUTHOR_NAME=Test GIT_AUTHOR_EMAIL=test@example.com GIT_COMMITTER_NAME=Test GIT_COMMITTER_EMAIL=test@example.com

mkdir "$work/bin"
stub() { printf '#!/bin/bash\n%s\n' "$2" > "$work/bin/$1"; chmod +x "$work/bin/$1"; }
stub gh 'echo "gh $*" >> "$CALLS"'
# With TESTS_VANISH, one test target ends early and says nothing, as `swift test` lets it.
stub swift 'if [ "$1" = test ]; then echo "swift test" >> "$CALLS"; for t in Tests/*/; do [ "$t" = "${TESTS_VANISH:-}" ] || echo "✔ Test run with 1 test in 1 suite passed after 0.1 seconds."; done; exit "${TESTS_FAIL:-0}"; fi; exec "$REAL_SWIFT" "$@"'
stub xcrun 'case "$1" in notarytool) echo "notarize $(basename "$3")" >> "$CALLS"; echo "  status: ${NOTARY_STATUS:-Accepted}";; stapler) echo "staple $(basename "$3")" >> "$CALLS";; *) exec /usr/bin/xcrun "$@";; esac'
# Signs ad hoc whatever the identity, and records how it was asked to sign.
stub codesign 'echo "codesign $*" >> "$CALLS"; args=(); while [ $# -gt 0 ]; do case "$1" in --timestamp) ;; --sign) args+=(--sign -); shift;; *) args+=("$1");; esac; shift; done; exec /usr/bin/codesign "${args[@]}"'
export PATH="$work/bin:$PATH"

git clone -q --no-tags . "$work/repo" # Tags of real releases would look like ones made here.
cp -R scripts docs Icon LICENSE "$work/repo/" # Includes changes that are not committed yet.
cd "$work/repo"
git remote remove origin
echo "Test notes" > docs/releases/9.9.9.md
git add -A
git commit -qm test
git branch -M main

count=0
refuses() { # message, command...
    local message="$1" output; shift
    if output="$("$@" 2>&1 < "${INPUT:-/dev/null}")"; then echo "FAIL: should refuse: $message"; exit 1; fi
    grep -qF -- "$message" <<< "$output" || { echo "FAIL: expected \"$message\" but got:"; tail -5 <<< "$output"; exit 1; }
    count=$((count + 1)); echo "ok: refuses, $message"
}
check() { if eval "$2"; then count=$((count + 1)); echo "ok: $1"; else echo "FAIL: $1"; cat "$CALLS"; exit 1; fi; }
: > "$CALLS"
id="Developer ID Application: Test (ABCDE12345)"
image=build/release/9.9.9/Plainview-9.9.9.dmg

refuses "give a version" scripts/release.sh
refuses "give a version" scripts/release.sh 1.0
refuses "write docs/releases/9.9.8.md" scripts/release.sh 9.9.8
refuses "must be a Developer ID" env SIGN_IDENTITY="Apple Development: a@example.com" NOTARY_PROFILE=p scripts/release.sh 9.9.9
refuses "set NOTARY_PROFILE" env SIGN_IDENTITY="$id" scripts/release.sh 9.9.9
refuses "run scripts/release.sh" scripts/publish.sh 9.9.9
touch stray; refuses "commit or remove" scripts/release.sh 9.9.9; rm stray
git tag v9.9.9; refuses "already tagged" scripts/release.sh 9.9.9; git tag -d v9.9.9 > /dev/null
check "stops when tests fail" '! TESTS_FAIL=1 scripts/release.sh 9.9.9 > /dev/null 2>&1 && [ ! -e $image ]'
check "stops when a test target ends early" '! TESTS_VANISH=Tests/PlainviewKitTests/ scripts/release.sh 9.9.9 > /dev/null 2>&1 && [ ! -e $image ]'

: > "$CALLS"
scripts/release.sh 9.9.9 > "$work/log" 2>&1 || { tail -20 "$work/log"; exit 1; }
check "makes an image signed ad hoc" '[ -s $image ] && grep -q "signed ad hoc" "$work/log"'
check "runs the tests, contacts nobody" 'grep -q "swift test" "$CALLS" && ! grep -qE "notarize|gh " "$CALLS"'

refuses "no GitHub repository" scripts/publish.sh 9.9.9
git init -q --bare "$work/remote.git"
git remote add origin "$work/remote.git"
refuses "push main" scripts/publish.sh 9.9.9
git push -q origin main
refuses "nothing was published" scripts/publish.sh 9.9.9
check "no tag without confirmation" '[ -z "$(git ls-remote --tags origin)$(git tag)" ] && ! grep -q "gh release" "$CALLS"'
echo 9.9.9 | scripts/publish.sh 9.9.9 > /dev/null
check "pushes the tag" 'git ls-remote --tags origin | grep -q "$(git rev-parse HEAD).*refs/tags/v9.9.9"'
check "creates the release" 'grep -q "gh release create v9.9.9 $image $image.sha256 --verify-tag" "$CALLS"'
git tag -d v9.9.9 > /dev/null

: > "$CALLS"
refuses "Apple did not accept" env SIGN_IDENTITY="$id" NOTARY_PROFILE=p NOTARY_STATUS=Invalid scripts/release.sh 9.9.9
check "no image when Apple refuses the app" '[ ! -e $image ]'
: > "$CALLS"
SIGN_IDENTITY="$id" NOTARY_PROFILE=p scripts/release.sh 9.9.9 > "$work/log" 2>&1 || { tail -20 "$work/log"; exit 1; }
check "signs for distribution" 'grep -qF -- "--options runtime --timestamp --sign $id" "$CALLS"'
check "notarizes and staples the app, then the image" '[ "$(grep -E "^(notarize|staple)" "$CALLS" | tr "\n" ",")" = "notarize Plainview.zip,staple Plainview.app,notarize Plainview-9.9.9.dmg,staple Plainview-9.9.9.dmg," ]'
git commit -q --allow-empty -m later
refuses "made from another commit" scripts/publish.sh 9.9.9
echo x >> "$image"
refuses "changed since it was made" scripts/publish.sh 9.9.9
echo "All $count checks passed."
