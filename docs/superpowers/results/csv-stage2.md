# CSV and TSV, stage 2 (large files): results

Branch `csv-large`, from `da0af0d` (the plan) to the commit that adds this file. Design: `docs/superpowers/specs/2026-12-26-csv-tsv-design.md`, section 4. Plan: `docs/superpowers/plans/2026-12-27-csv-tsv-stage2.md`.

## What was built

- **Rows that hold line breaks in the record list.** A file type can give a row scanner (`RowScanner`) that finds where rows end in the file's bytes. CSV's (`CSVRowScanner`) follows quotes by the same rules as the small-file parser, including the limits for quotes that are never closed. `LineList` keeps a compact list of the rows that span more than one file line (8 bytes each), so line numbers, Go to Line and problems name the file's lines.
- **Line numbers through changes.** `FileLineIndex` maps rows to file lines for the document as it would be saved, built once per version and shared by the gutter, Go to Line, problems and rechecks.
- **Saving and transforms in row mode.** Saving copies unchanged bytes and writes changed rows; each row keeps its own line ending, new rows and changed values use the file's. When a row's end depends on what follows it (an unclosed quote) or a written row doesn't read as one row, the saved file is scanned again on the save's thread. When that scan finds rows joined or split (a quote typed in one row closes or opens rows around it), rows, expanded records and changes made during the save are lined up by byte (`RowRegroup`), so nothing moves to another row.
- **Checking.** Each row is checked against the header's field count, problems name the file line they are on, and one-row rechecks use the same code as the whole check.
- **The list.** Colors from the CSV tokenizer (the header row as keys), ↵ for line breaks inside fields (VoiceOver reads a space), file line numbers in the gutter and VoiceOver labels, expanded rows labeled by the header with the file's line break for changed values.
- **The app.** Large `.csv`, `.tsv` and `.tab` files in UTF-8 open as the list. The separator is guessed from the file's first 64 KB. Changing the separator, the file type or First Row Is Header in the list saves first, reads the rows again and is one undo step. Format, Convert Separator To… and Add Record Below (a field for every column) work as for small files, in the background for Format and Convert, each one undo step. Convert's separator is written to the file's settings with the save of the converted text.

## Reviews

Every task had a review, and every round of fixes was reviewed again; a final review covered the whole branch. The worst findings, all fixed with tests:

- **Two ways to lose a row:** undo after a save whose rows regrouped, and undo after choosing TSV for a CSV file (or the other way), could write over the next row.
- **Undoing Convert after a type change** read the old file with the wrong separator and cleared undo and redo.
- **Convert Separator** merged an empty row into the row before it after a lone CR.
- **A file with an unclosed quote** could show different rows from what reopening it shows.
- **Problems** kept stale line numbers after edits that changed how many lines a row spans, and checking was quadratic after pasting many rows with problems (87 s for 20,000 rows in a debug build).

The last re-review ran 14 long random sequences in the app (edits, quotes opened and closed, delete and add, typing left in expanded rows, saves held in progress with edits during them, undo and redo, separator and type changes, Format, Convert, header toggle), checking after each step that the file and the list agree and nothing typed is lost: no failures.

## Tests

`swift test`: 1,134 tests, all pass (17 + 271 + 296 + 396 + 39 + 115). On `main` before this branch: 972.

## Speed

Release builds, generated files:

| | |
|---|---|
| CSV row scan, 500 MB, 6.6M rows | 0.96 s (0.40 s warm); about 1 s per GB |
| Expand / collapse a multi-line row | 14 µs / 25 µs |
| Save one changed row, 500 MB | 0.22 s |
| Full check with the header, 500 MB | 10.5 s, in the background |
| Format, 500 MB | 24 s (about 5 s per 100 MB) |
| Convert, 500 MB | 19 s |
| Large JSONL (133 MB): scan, check, save, Format | the same as `main` within 2–4% |

## Checks by hand

With a 20 MB comma CSV (quoted commas, every 50th row with a line break in a quoted field, a blank row and a short row near the end) and a 10 MB semicolon CSV with CRLF endings, in dark mode:

| Check | Result |
|---|---|
| Opens as the list, CSV · Comma, colors, 2 problems | Pass |
| ↵ in multi-line rows; line numbers skip after them (51 → 53) | Pass |
| Go to Line 52 selects the row starting on line 51 | Pass |
| Clicking the problem goes to line 358972, the file's blank line | Pass |
| Find "line one": 7,038 lines, matching `grep -c` | Pass |
| Expanded row: header labels, the city's second line indented | Pass |
| Editing a value saves only that row; its quoted line break kept | Pass |
| Six rows deleted, six undos: all back, expanded row reopened, file byte-identical to the original | Pass |
| Add Record Below: every label with empty values, saved as `,,,,`; undo removes it | Pass |
| Format removes only the blank row; one undo brings it back exactly | Pass |
| First Row Is Header off: labels 1–5, no field-count warnings; on again: 2 problems | Pass |
| Semicolon file: guessed Semicolon, CRLF, valid | Pass |
| Convert to Comma: quotes only `12,50`-style values, every CRLF kept, separator `,` saved with the file; undo: byte-identical, setting removed | Pass |
| Separator Comma then Undo: rows and Semicolon back, no Edited mark | Pass |
| A line break typed into a value in the CRLF file is saved as CRLF, the value quoted, other fields unchanged | Pass |
| Quitting with an edit in an expanded row saves it | Pass |

Not checked by hand: light mode (tests cover the colors), the status bar's type and separator pop-ups (they can't be opened while Plainview is in the background; the View menu commands that do the same passed), VoiceOver by ear.

Noticed while checking, left as is:

- Right after Add Record Below, the new row's editor has the focus and keeps its own undo history, so Edit > Undo is disabled until you press Escape (which collapses the row) or click the list. This is how expanded records already work in large JSONL files.

## Known limitations

- U+2028, U+2029 and U+0085 aren't line breaks in the list, so its line numbers differ from the small-file editor's for those characters.
- Undo is cleared, with a notice, after a save whose rows regroup, and when rows are found again for another file extension.
- Changing the separator or a type that finds rows differently saves first; if typing continues through 3 saves, it gives up with a notice.
- A save of a file with any unclosed quote scans the written file again, on the save's thread: about 1 s per 500 MB.
- Typing or expanding a record while a large file is saving makes the window wait for the save to finish. This is also in released versions for large JSONL files; a fix is proposed separately.
- Restoring a deleted row uses the current header, not the one it had.
- Rows ending in a bare CR are fragile in row mode; CSV output never produces them.
- Editing the header row starts a full recheck in the background (about 10 s per 500 MB).
- The large-file type menu offers CSV and TSV for any large file, including JSONL and plain text.
- Undo steps for Convert and separator changes don't count toward the limit of 3 large undo steps.
