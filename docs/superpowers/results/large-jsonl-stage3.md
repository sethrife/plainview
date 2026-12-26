# Large JSONL, stage 3: results

Date: 2026-12-25. Branch: `large-jsonl-rows`. Plan: `docs/superpowers/plans/2026-12-25-large-jsonl-stage3.md`.

## What was built

- **Deleting rows:** the Delete key or Edit > Delete removes the selected rows. Rows below move up, and problems,
  expanded records, the selection and Find matches follow their lines.
- **Adding a record:** View > Add Record Below (⌘Return) inserts an empty record below the selection and opens it
  for typing. A record left empty collapses to a blank line.
- **Format and Sort Keys** work on the whole file. They run in the background with progress in the status bar,
  and the list is read-only meanwhile. The stop button next to the progress, ⌘. (View > Stop) or Escape in the list
  stops them. A line that is invalid or isn't valid UTF-8 stops them with its message, and nothing changes. Their
  result is dropped, with a notice, if the document's text changed while they ran.
- **Undo:** each delete, add, Format or Sort Keys is one undo step, and it still works after a save. Undo puts back
  only the lines the step removed, so edits to other lines made since are kept. Records on deleted lines come back
  expanded, with what was typed in them. Undoing Format shows a notice if it also removed changes made after it.
- **Saving** handles lines deleted or added while a save is running: the document keeps what you have and saves again.

## Tests

`swift test`: 763 tests, all passing (579 at the start of the stage).

Measured (release build, 1M lines, 122 MB of spaced JSON):

| What | Time |
|---|---|
| Format | 9.5 s (nearly all of it JSON parsing; the longest main-thread pause was 8.8 ms) |
| Save after Format | 0.14 s |
| Undo of Format after a save, including its notice check in the background | 0.24 s (3 ms on the main thread) |
| Select All and Delete on 3M rows (debug) | 2.8 ms; undo 0.8 ms, redo 0.3 ms |

## Checks by hand

Built with `scripts/build-app.sh` and run on a generated 22 MB file of 200,002 lines, with a blank line 3 and an
invalid last line. Plainview was driven in the background through its menus and accessibility, and the file on disk
was compared with the original after each save.

| # | Check | Result |
|---|---|---|
| 1 | Select three rows and delete: rows below move up, numbers and problems follow | Pass (rows 5–7; the error moved from line 200,001 to 199,998) |
| 2 | Undo brings them back, selected; redo deletes them again | Pass |
| 3 | The saved file has those lines gone and every other line byte for byte the same | Pass |
| 4 | Undo after that save; the next save gives the original file | Pass (`cmp` identical); redo and undo again after saves also matched |
| 5 | Delete a changed expanded record, save, undo | Pass: it comes back expanded with the change, as designed (the plan said collapsed), and the next save writes it |
| 6 | Add Record Below, type a record, Escape: it collapses into its own line; two undos remove it | Pass |
| 7 | Add Record Below and Escape without typing: a blank line with the warning | Pass; two undos (collapse, add) remove it |
| 8 | Format with an invalid line: the line is selected, its message shown, nothing changes | Pass, with a small issue (below) |
| 9 | Fix it and Format: every line compact, blank lines gone; one undo brings the file back | Pass: 199,999 compact lines on disk; after undo the file matched the pre-Format document exactly. The progress wasn't seen: 22 MB formatted in about a second |
| 10 | Sort Keys from the JSONL menu and from the command palette | Menu: pass (sorted on disk; undo restored the file exactly). Palette: not checked, as it doesn't open while Plainview is in the background; tests cover its commands |
| 11 | Format with a changed expanded record: the change is in the result | Pass |
| 12 | Light and dark mode | Dark: pass. Light: not checked by hand |

Not checked by hand: the stop button and ⌘. during a long Format (Format of the test file finished too quickly), the
undo notice, and VoiceOver. Tests cover each.

### Found during the checks

- After Format refused the invalid last line, the notice bar appeared above the list and pushed the selected line
  just out of view until the list was scrolled. Small; not fixed.
- An expanded record edited and then typed back to its original text collapsed to compact JSON instead of its
  original line. The data is the same. This is stage 2 behaviour, not new here.

## Found and fixed during the stage

Each task had a plan check and a code review, and the whole branch had a final review. The main bugs they found:

- Undo restored a copy of the whole document, which lost typing saved since the step and kept a full copy of the
  file on disk per step. Undo now works by range and keeps small deletes as text.
- An emptied last line without a line break was dropped by the next save, which then broke undo. Such a line is now
  saved as an empty line.
- A finished Format could be dropped without a word, even when nothing had changed. It is now dropped only when the
  document's text changed, and a notice says so.
- Format could not be stopped, and its undo notice kept Format's whole output on disk. It now has a stop button,
  ⌘. and Escape, and the notice keeps only a digest.
- A delete just as a save started could crash, and a move outside the expected path could crash a save's
  completion. Both now save again instead.
- The first delete in a huge file read the whole file to learn its line endings. They are now noted while scanning
  and saving.

## Known limits

- Undo keeps old versions of the file on disk while they're needed: deleting more than 10,000 lines (or 4 MB) and
  undoing after a save keeps the old file mapped, and Format keeps the previous file for its undo. That space is freed
  when the undo steps go or the document closes; there is no cap on undo levels yet.
- Format runs at about 13 MB/s, so a 1 GB file takes over a minute.
- Undoing Format removes typing made after it that isn't its own undo step, such as in a record still open; a notice
  says so and Redo brings it back.
- If Plainview crashes during Format, its partial output stays in the temporary folder until the next launch sweeps it.

## Follow-ups suggested by the final review

- Cap the disk space undo can hold across repeated Format runs.
- Start Format's thread with a large stack instead of a new thread per block.
- Remove `LineEdits` helpers only tests use (`isChanged`, `removeChange`, `line(ofBaseLine:)`).
- Split `DocumentWindowController.swift` (1,600+ lines) into extensions.
