#!/bin/bash
# Runs every test, and fails unless every test target says how it ended: scripts/test.sh
# `swift test` runs each target in a process of its own, and takes one that ends early with status 0 as passed, such as
# when AppKit stops the main run loop, though none of its later tests ran. Extra arguments go to `swift test`.
set -euo pipefail
cd "$(dirname "$0")/.."
log="$(mktemp)"
trap 'rm -f "$log"' EXIT
swift test "$@" 2>&1 | tee "$log"
wanted="$(find Tests -mindepth 1 -maxdepth 1 -type d | wc -l | tr -d ' ')"
passed="$(grep -acE 'Test run with [0-9]+ tests? .*passed' "$log" || true)"
if [ "$passed" != "$wanted" ]; then
    echo "test: only $passed of $wanted test targets ran to the end" >&2
    exit 1
fi
echo "All $wanted test targets ran to the end."
