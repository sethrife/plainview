# YAML bundle results

Date: 2026-12-19. Branch: `yaml-bundle`.

## Automated checks

- 124 tests pass: 23 Kit, 12 JSON, 17 YAML, 31 Editor, 41 App.
- Data safety checks on the real app code pass: type then quit, force quit after autosave, close a tab at once, outside changes and conflict, undo then quit.
- Light and dark pictures show colors, collapse controls, the duplicate key error and the file type menu.
- A sample with comments, lists, an anchor and a merge formats, sorts and converts correctly.

Measured or checked on the trial version of the same code:

- All 244 documents in the official YAML test suite that libyaml accepts were formatted safely, and formatting twice changed nothing more.
- 178 of 180 conversions matched the suite's expected JSON. The other two are libyaml quirks in rare syntax.
- With a 4.9 MB file: typing about 5 ms per letter, colors and collapsing ready after 0.9 s. In the background, validate 0.4 s, Convert to JSON 1 s, format 1.7 s, Sort Keys 3.4 s.

## Checks by hand

The user tried the app with a sample YAML file: "looks good".

## Decision

Go.
