# JSONL support: results

- **Date:** 2026-12-24
- **Branch:** `jsonl`, up to `2a92ae3`
- **Tests:** 223 passing (`swift test`); 227 after the fixes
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

All three were fixed on 2026-12-24, each with a test that failed first.

1. **Expanding marked the document as edited.** The title bar showed "Edited" after only expanding a record, though the file text was unchanged.
   - **Fix:** the document remembers the text on disk. After expanding, collapsing, undo or redo, it clears "Edited" and cancels the save when the text to save matches it again.
   - Typing is never compared, so it costs nothing per key.
   - "Keep my version" and "Convert to UTF-8" forget the disk text, so they still save.
   - Side effect: undoing back to the saved text also clears "Edited" in JSON, YAML and plain text files.
2. **A refused collapse hid the other problems.** After Collapse Record refused an invalid record, only that record's error showed until the next edit.
   - **Fix:** the record's problem is added to the problems already shown instead of replacing them.
3. **Pressing the gutter through accessibility opened the ruler-marker sheet.**
   - **Fix:** each visible ▸ ▾ − + control is now its own VoiceOver button, such as "Expand record on line 2" or "Collapse block on line 3". Pressing it toggles the record or block.
   - The gutter itself no longer answers a press.
   - Checked in the app: the buttons appear in the right places, and pressing "Expand record on line 2" expanded it.

## Not tested

- Dragging selected text while a record is expanded (check 8).
- Clicking ▸ / ▾ with a real mouse. The same toggle was tested through the menu and in unit tests.

## Decision

Waiting on the user: test check 8 and the real ▸ click by hand, confirm "Edited" no longer appears after expanding, and decide whether to merge `jsonl` into `main`.
