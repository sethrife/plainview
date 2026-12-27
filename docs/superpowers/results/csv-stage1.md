# CSV and TSV, stage 1 (small files): results

Branch `csv-small`, from `4a97a8d` (the design and plan) to `e44c3ea`. Design: `docs/superpowers/specs/2026-12-26-csv-tsv-design.md`. Plan: `docs/superpowers/plans/2026-12-26-csv-tsv-stage1.md`.

## What was built

- A new `CSVBundle` module: a parser (quotes, doubled quotes, line breaks inside quoted fields, limits for quotes that are never closed), CSV and TSV file types (`.csv`; `.tsv`, `.tab`), error checking per row, Format with minimal quoting, Convert Separator, colors from a tokenizer, and guessing semicolon and pipe separators.
- Expanded rows in the editor: `label: value` per field, values lined up, continuation lines indented; editing values, refusing changed labels, keeping unchanged fields' original text (quotes and line endings), edits at a row's edges and indented lines typed after the last value joining the row.
- Rows that span lines: ▸ only on a row's first line, line numbers matching the file, problems naming the file's lines.
- App: the separator menu in the status bar, View > Separator, First Row Is Header and Convert Separator To…, settings kept per file in the `app.plainview.csv` extended attribute, undo for every settings change, Convert and type change (rows and settings move together).
- Also fixed along the way, affecting released behavior:
  - JSONL: deleting a selection across an expanded record's edge and then undoing could merge two lines on save (since 0.2.0).
  - Small JSONL and CSV files: expanding a record no longer leaves "Edited" in the title bar.

## Reviews

Every task had a check against the plan and a code review; there were nine rounds of fixes, two re-reviews per round where needed, and a final review of the whole branch. The final review ran over 1,100 random editing sessions in the app (typing, edits at row edges, undo and redo, Format, Convert, separator, header and type changes, autosave, Save As, revert, reload after an outside change), checking after each step that the file on disk is valid, nothing typed is lost and unchanged rows keep their exact text: no failures.

Speed on a 4.9 MB CSV (release build): a keystroke about 3 ms with or without expanded rows, Format 0.3 s, Convert 0.3 s, checking 0.1 s.

## Tests

`swift test`: 972 tests, all pass (17 + 226 + 270 + 345 + 39 + 75).

## Checks by hand

With a comma CSV (quoted comma, a value on two lines, a row with too few fields, a blank row) and a semicolon CSV, in dark mode:

| Check | Result |
|---|---|
| Colors: purple column names, dimmed separators and quotes, blue numbers | Pass |
| Problems in the status bar name the right lines (row with 3 fields on line 5, blank row on line 6) | Pass |
| ▸ only on rows' first lines; the two-line row expands with `NY` indented; line numbers after it skip one | Pass |
| Editing a value in an expanded row: only that change saved, the two-line field keeps its quotes | Pass |
| Format collapses rows and removes the blank row; one Undo brings everything back, including the expanded row | Pass |
| Semicolon file shows "Semicolon"; choosing Comma, then Undo | Pass |
| First Row Is Header off labels fields 1, 2, 3…; kept after closing and reopening; Undo removes the setting | Pass |
| Convert Separator to Comma quotes only `"12,50"` and `"7,00"`; Undo restores the file byte for byte and removes the setting | Pass |
| "Edited" after only expanding a row or changing the header setting | Failed at first; fixed in `e44c3ea` and checked again: pass |
| Light mode | Not checked by hand (would mean changing the Mac's appearance); colors covered by tests |
| The status bar type and separator pop-ups | Not checked by hand (they can't be opened while the app is in the background); the same commands in the View menu were checked |

## Known limitations

- While an expanded row is invalid, autosave writes it joined on one line until it's fixed, as for JSONL.
- A line typed first and indented afterwards stays its own row; indent it while typing to add it to the last value.
- One rare redo case: after pasting an indented line after the last value and deleting back past the indent, redo leaves the spaces as their own row.
- Redo after undo has put back the type an expanded row was made with doesn't switch the type forward again.
- Turning off CSV, TSV or JSONL in Settings clears undo in open windows.
- In JSONL, about 2 in 100 random sessions don't give back exactly the same text when everything is redone, when a record is left invalid while expanded; the released version behaves the same.

## Left for stage 2

CSV and TSV files over 5 MB still open in the simplified view. Stage 2 is the record list for large CSV and TSV: a quote-aware scan, one row per line with ↵ for line breaks inside fields, and expanding, editing, deleting and adding rows.
