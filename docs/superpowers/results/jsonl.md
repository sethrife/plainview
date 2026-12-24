# JSONL support: results

- **Date:** 2026-12-24
- **Branch:** `jsonl`, up to `2a92ae3`
- **Tests:** 223 passing (`swift test`)
- **Build:** `scripts/build-app.sh` → `build/Plainview.app`

## Checks by hand

Run by Claude with computer use, in background mode. Background clicks reach the app through accessibility instead of a real mouse, so records were expanded and collapsed with View > Expand Record / Collapse Record instead of the ▸ control.

| # | Check | Result |
|---|-------|--------|
| 1 | ▸ on record lines, orange dot on blank line 3, red dot on line 4, "Line 4: …" in the status bar | Pass |
| 2 | Expanding lines 1 and 2: indented JSON, no numbers inside, blank line still 3, big number kept exactly | Pass |
| 3 | Editing "Ada" → "Adele" inside an expanded record: file on disk has one record per line with the edit; the unchanged expanded record keeps its original line | Pass |
| 4 | Invalid expanded record: error points inside it, Collapse Record refuses, file holds the joined line | Pass (see finding 2) |
| 5 | Undo/Redo of collapse; deleting a whole expanded record, then Undo: record comes back tracked and the file has its original line | Pass |
| 6 | 11th expand refused with "You can expand up to 10 records at a time. Collapse one first." Collapse All collapses all 10 | Pass |
| 7 | Format: records collapse, lines compacted, blank line removed; one Undo brings everything back, expanded record included | Pass |
| 8 | Dragging selected text while a record is expanded | **Not tested.** Background drags are too fast to start a text drag, and full-screen screenshots failed |
| 9 | `large.jsonl` (4.9 MB, 26,000 records): jump to end renders at once; expanding record 25,995 took under 0.6 s including the menu round trip | Pass |
| 10 | Dark mode (launched with `-appearance dark`): colors, gutter, dots and status bar readable | Pass |

Also seen:
- Quitting with a record expanded saved the file one record per line.
- Reopening the file showed every record collapsed.

## Findings

1. **Expanding marks the document as edited.** The title bar shows "Edited" after only expanding a record, though the file text is unchanged. Minor.
2. **A refused collapse hides the other problems.** After Collapse Record refuses an invalid record, the status bar and gutter show only that record's error. The blank-line warning and other errors return at the next edit. Minor.
3. **Pressing the gutter through accessibility opens the ruler-marker dialog.** A VoiceOver-style press on the gutter shows AppKit's "Ruler marker type" sheet instead of toggling the record. This probably affects JSON and YAML collapse controls too. Minor, accessibility.

## Not tested

- Dragging selected text while a record is expanded (check 8).
- Clicking ▸ / ▾ with a real mouse. The same toggle was tested through the menu and in unit tests.

## Decision

Waiting on the user: fix findings 1–3 before merging or after, test checks 8 and the real ▸ click by hand, and whether to merge `jsonl` into `main`.
