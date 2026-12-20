# Release results

Date: 2026-12-19. Branch: `releases`.

## Automated checks

- `scripts/test-release.sh`: all 23 checks pass, with stand-ins for GitHub, Apple and the test run.
- `scripts/release.sh 0.1.0`: all 124 tests pass, and it made `build/release/0.1.0/Plainview-0.1.0.dmg` (1.8 MB, signed ad hoc).
- The app inside the image has a valid signature and the right version, contains no path of the home folder, and runs on Apple silicon and, through Rosetta, as the Intel version.

Not tested: signing with a real Developer ID, real notarization, publishing to the real GitHub, and opening a downloaded copy that macOS blocks.

## Decision

Go: the user asked to merge. They did not report on the checks by hand separately. Nothing was published.
