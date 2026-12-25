# Large JSONL, stage 1: results

Date: 2026-12-24. Branch: `large-jsonl-list`. Plan: `docs/superpowers/plans/2026-12-24-large-jsonl-stage1.md`.

## Tests

`swift test`: 389 tests, all passing, in two full runs in a row.

Speed, measured by tests on generated files (debug builds unless noted):

| What | Time |
|---|---|
| Find line starts in 100 MB | under 0.3 s |
| Check 200,000 JSONL lines (release) | 0.57 s |
| Find, no match, 40 MB | 0.12 s (about 0.2 s/GB in release) |
| Find, a match on every line, 500,000 lines | 0.16 s |
| Find with accented letters, 200,000 lines | 1.5 s |

## Checks by hand

Build: `scripts/build-app.sh` at `26c5759`. File: 19.5 MB, 104,002 lines (`build/jsonl/large.jsonl` four times), ending in a blank line and `{bad}`. Checked through accessibility with Plainview in the background, so the app was never active.

| # | Check | Result |
|---|---|---|
| 1 | Opens as a list: line numbers, JSON colors, JSONL type, no "Large file" note | Pass |
| 2 | Scrolling to the end, the middle and the top | Pass, each immediate |
| 3 | Orange dot on line 104,001 (blank line), red dot on 104,002 (`{bad}`), status "2 problems. Line 104002: Expected a key in double quotes." | Pass |
| 3 | Clicking the status selects line 104,002 and shows it | Pass |
| 4 | Find: "4 lines", the match black on yellow, Return goes to the next match | Pass |
| 4 | Find Next and Find Previous from the menu while the find field has focus | Pass |
| 4 | Done closes the find bar | Pass |
| 5 | Go to Line: "abc" keeps the sheet open, "50,000" selects line 50,000 and the status says "Line 50,000" | Pass |
| 6 | Copying rows | Not checked by hand, to leave the clipboard alone. Covered by tests |
| 7 | Switching type in the status bar | Not checked by hand: its pop-up menu can't be opened in the background. Covered by tests |
| 8 | VoiceOver: each row is one element labelled "Line N: …" | Pass, through the accessibility tree; not listened to |
| 9 | Light and dark mode | Dark checked in the app; light and dark both checked in a test window during the reviews |

Seen but not a problem: the language menu's title fell back to "Plain Text" while the window wasn't main. That's how the menu has always worked; it follows the main window, which this test copy never had.

Left for a person: Find and Go to Line with real key presses in an active window, the type menu, copying, light mode in the app, and listening with VoiceOver.

## Decision

Waiting for the user: merge `large-jsonl-list` into `main`?
