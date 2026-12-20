# JSON bundle results

Date: 2026-12-19. Branch: `json-bundle`.

## Automated checks

- 100 tests pass: 21 Kit, 12 JSON, 29 Editor, 38 App.
- Data safety checks on the real app code pass: type then quit, force quit after autosave, close a tab at once, outside changes and conflict, undo then quit.
- Light and dark pictures show colors, collapse controls, the duplicate key warning and the file type menu.
- The app contains everything it needs. It does not read files from the build folder.

Measured on the trial version of the same editor code, with a 4.9 MB JSON file: typing about 5 ms per letter, first keystroke 19 ms, colors and collapsing ready after 0.55 s, validate and format about 0.2 s each in the background.

## Found while checking

The light picture lacked the file type menu. The picture tool changed the appearance and drew before the menu had redrawn. The app itself was not affected. The tool now sets the appearance first.

## Checks by hand

The user tried the app with a sample JSON file: "Everything looks good."

## Decision

Go. The user also asked for quick access buttons for Format, Collapse All and Expand All.
