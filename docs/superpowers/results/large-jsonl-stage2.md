# Large JSONL, stage 2: results

Date: 2026-12-25. Branch: `large-jsonl-edit`. Plan: `docs/superpowers/plans/2026-12-24-large-jsonl-stage2.md`.

## What was built

- JSONL files over 5 MB are mapped, not decoded: the document keeps a private APFS clone of the file mapped, plus
  the changed lines (`LineEdits`). Nothing holds the whole file as text. Stage 1's hidden copy of the text is gone.
- Records expand in place in the list (▸, Return or →), up to 10 at a time, as an editor laid over filler rows.
  They collapse with ▾, ← or Escape; an invalid record stays expanded and shows its problem.
- Saving writes a new file in the background: unchanged bytes are copied from the mapped file and only changed lines
  are written, each with its own line ending. The new file is mapped with the line starts the writer found, so it
  isn't scanned again.
- Undo for expanding and collapsing keeps each line's own text, so it stays right across saves.

## Tests

`swift test`: 569 tests, all passing (389 at the start of the stage).

Measured by tests (debug builds unless noted):

| What | Time |
|---|---|
| Save one changed line of a 162 MB file | 0.19 s |
| Save one changed line of a 1.46 GB file (release) | 0.22 s |
| Save a change to every 10th line of 1.46 GB, 1.8M changes (release) | 0.72 s |
| Expand a record near the end of a 1M-line list | well under 2 s (the test's bound) |
| A keystroke in a 150 KB expanded record | 2.5 ms (a plain editor: 2.4 ms) |
| A live-resize step with a 150 KB record expanded | about 2 ms |

Every task had a review against the plan and a code review, and the branch had a final review. Reviewers wrote
probe tests and fuzzers (60,000 random files and edits against a reference writer; 400,000 random files against
`TextFile.decode`), which found and led to fixes for, among others: an edit lost when undone during a save, a crash
when undoing a collapse of a line ending in a carriage return, an undo that couldn't reopen its record changing the
line anyway, a large draft being deleted on close, and a large file opened through a symbolic link not becoming a list.

## Checks by hand

Not done. The request for access to Plainview timed out twice before anyone answered, so nothing was checked on
screen. These remain for a person to try with a large JSONL file (for example `build/jsonl/large.jsonl` four times
over, about 19 MB):

1. ▸ on a line expands it as indented JSON over a few rows; the next line follows after them; line numbers stay right.
2. Typing in the record; ⌘Z undoes only the typing while the record has focus.
3. Escape collapses it to compact JSON; ⌘Z in the list brings the expanded record back.
4. A second after an edit, only that line differs in the file (`cmp -l before.jsonl big.jsonl`).
5. An invalid edit stays expanded with its error; the file saves it joined on one line; the row's dot is red.
6. Ten records expanded; the 11th shows the notice.
7. Find matches text inside an expanded record and selects it there.
8. The title bar shows Edited after a change, and not after only expanding and collapsing.
9. Choosing Plain Text with a record changed saves it, then shows the simplified view with the change.
10. Scrolling over a short expanded record scrolls the list; resizing the window keeps records lined up.
11. VoiceOver reads ▸ as "Expand record on line N". Light and dark mode.

## Decisions and known limits

- **Undo while typing:** typing in an expanded record has its own undo while that record has focus. Expanding,
  collapsing and the line changes they make are undo steps for the whole file. The design said one undo list; this
  keeps the file's undo free of steps that point at text views collapsing removes.
- **Undoing Expand Record** on a record you typed in collapses it, which keeps the typing as a changed line.
- **Line endings:** files with mixed LF and CRLF endings now open as the list (stage 1 refused them). Unchanged lines
  are copied byte for byte and changed lines keep their own ending.
- **Blank lines** are lines of spaces, tabs and carriage returns only, in the list and the checker alike.
- **Lines with invalid UTF-8** are written back byte for byte unless changed; a changed or undone line is written from
  its decoded text, with U+FFFD for the invalid bytes.
- **An empty last line without a final line break** can't be saved (it would remove the row); deleting rows is stage 3.
- **Every save rewrites the whole file** in the background, as the design says: about 1 GB of writes per pause in
  typing for a 1 GB file.
- **Problem totals** can be slightly off past the 1,000 errors or 1,000 warnings cap after a line is checked again.
- **Duplicate** of a large JSONL file opens an untitled copy as plain text.
- **Not in this stage:** deleting and adding rows, Format and Sort Keys for large files (stage 3).
