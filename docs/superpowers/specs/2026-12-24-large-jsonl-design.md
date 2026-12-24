# Plainview: large JSONL files design

Date: 2026-12-24.

JSONL files over 5 MB open as a list of records instead of the simplified text view: one row per line, with line numbers, colors and error marks, and up to 10 records expanded in place for editing. The file is mapped into memory rather than read into one string, so the same design works for 20 MB and for several gigabytes.

## 1. The record list

- **When:** JSONL files over 5 MB, chosen by extension (`.jsonl`, `.ndjson`) or by choosing JSONL in the type menu, and encoded as UTF-8 or ASCII (section 2). Files up to 5 MB keep the current editor. Large plain text and large single-JSON files keep the simplified view.
- **Rows:** one row per file line, in one scrolling list. Each row shows:
  - the file line number;
  - a red or orange dot for an error or a warning on that line;
  - ▸ for a line that can expand;
  - the record on one line, colored as JSON. A long record is cut off at the window's edge with "…".
- **Blank lines** are empty rows with a warning dot, as in the editor.
- **Status bar:** "Line N" for the selected row, the problem count with the first problem ("Line 4: …"), and the type menu, which works for large files. Choosing a type other than JSONL switches to the simplified view; choosing JSONL again switches back to the list.
- **Look:** the editor's font, size, colors and dark mode.
- **Not included:** large JSON or plain text files, wrapping long rows, typing in a row without expanding it, and Replace.

## 2. Opening and memory

- **Mapping:** the file is mapped into memory (`Data(contentsOf:options: .alwaysMapped)`), not read into a `String`. macOS pages in only what is read.
- **Line index:** one background scan finds every line break and keeps each line's start offset, 4 bytes a line while the file is under 4 GB and 8 bytes above. The scan runs in chunks: the first rows show at once, and the row count and scroll bar grow as it goes. A 20 MB file scans in a few hundredths of a second, about a second per gigabyte.
- **Reading rows:** a row's bytes are decoded when it scrolls into view. Colored rows are cached (the last few thousand), so scrolling back is instant.
- **Error checking:** runs in the background over every line after the scan, using the bundle's `RecordExpander.validate`. Problems appear as they are found. At most 1,000 errors and 1,000 warnings are kept, as in the editor, and the status bar shows the full count.
- **Encodings:** UTF-8, with or without a byte order mark, and ASCII use the list. Other encodings, such as UTF-16, use the simplified view. LF and CRLF line endings both work and are kept. A missing final newline is kept.
- **Changes by other apps:** handled as now. When the file changes on disk, Plainview reloads it, maps it again and rescans, or asks when there are unsaved changes. Plainview's own saves write a new file and swap it in, so the mapped file is never cut short underneath it. If another app shortens the file in place, reading past its new end could crash Plainview, so it reloads as soon as macOS reports the change.

## 3. Expanding, editing and finding

- **Expanding in place:** clicking ▸, or pressing → or Return on a selected row, turns the row into the record as indented JSON in a small editor. The editor has what an expanded record has now: colors, collapsing, error checking and undo. The row grows to fit the record, up to about two-thirds of the window. A longer record scrolls inside the row.
- **Limit:** at most 10 rows are expanded at a time, with the notice "You can expand up to 10 records at a time. Collapse one first."
- **Collapsing:** clicking ▾, or pressing ← or Escape in the record. An unchanged record returns to its original line exactly. A changed, valid record becomes compact JSON. An invalid record stays expanded and shows its error.
- **Invalid lines:** expanding a line that is not valid JSON shows its error, and the row stays as it is.
- **Keyboard:** ↑ and ↓ move between rows. Return or → expands the selected row. Tab moves into an expanded record and Escape moves back to the list. ⌘L goes to a line by number.
- **Rows as a whole:** ⌘C copies the selected rows as lines. Delete removes the selected rows. Add Record Below (⌘Return) inserts an empty row after the selection and expands it. Each is one undo step.
- **Undo:** typing in an expanded record undoes as usual. Expanding, collapsing, deleting and adding rows are separate steps in the same undo list.
- **Find (⌘F):** a find bar that looks like the standard one. The search runs over the whole file in the background, shows how many lines match, and Next and Previous jump to the matching row and highlight the match. In an expanded record, Find also searches the record's text.
- **Format and Sort Keys:** work on the whole file in the background, with progress for files that take more than a moment, as one undo step. They collapse expanded records first and change nothing while one is invalid.
- **VoiceOver:** each row reads as its line number and text, with its problem if any. ▸ and ▾ are buttons named as in the editor ("Expand record on line 2").

## 4. Edits and saving

- **Edits:** the original file stays mapped. Changes are a list by line: lines replaced, deleted and inserted (`LineEdits`). Rows read through it, so changed rows show their new text. The list stays small because edits are made by hand.
- **Saving:** a second after a change, as now. Plainview writes a new file in the background, copying unchanged byte ranges from the original and writing changed lines between them, then swaps it in, maps it and clears the list. A 20 MB file saves in a fraction of a second, a 1 GB file in a few seconds. Quitting waits for the save, as now.
- **What is saved:** an expanded record is saved as one line, by the editor's rules: its original line if unchanged, compact JSON if changed and valid, its lines joined with single spaces if changed and invalid. New lines use the file's line ending. The encoding and byte order mark are kept.
- **Undo for Format and Sort Keys:** each writes its result to a temporary file, which becomes the document's original. The previous original stays in a temporary folder, so undo switches back without holding either in memory. The temporary files are deleted when the document closes.
- **Edited:** shown while changes are unsaved, and cleared when the list of changes is empty again, such as after undoing every change.
- **Earlier versions:** File > Revert To works as for other files.

## 5. Code and testing

- **`LineFile`** (`PlainviewKit`): the mapped file and its line index, built in the background. Reads line N as text, checks the encoding, and handles CRLF, a byte order mark and a missing final newline.
- **`LineEdits`** (`PlainviewKit`): the list of changes. Maps a row to an original or changed line. A value type, so undo keeps the previous value.
- **`LineFileWriter`** (`PlainviewKit`): writes the original plus the changes to a new file, keeping line endings and encoding.
- **`JSONBundle`:** unchanged. The list uses the bundle's `RecordExpander` and the JSON grammar.
- **`RecordListView`** (`PlainviewEditor`): an `NSTableView` that draws only visible rows: the line number, the problem dot, ▸ and the colored line. An expanded row holds a small `EditorView`. Its own find bar, since `NSTextFinder`'s bar works with text views.
- **`DocumentWindowController`** (`PlainviewApp`): picks the list for JSONL files over 5 MB in UTF-8 or ASCII, as a third kind of surface next to `EditorView` and `LargeTextView`.
- **`Document`** (`PlainviewApp`): in list mode, maps the file instead of decoding it into `text`, and saves with `LineFileWriter`. Everything that asks for the whole text handles list mode, such as draft titles and closing empty drafts.

**Testing:**
- Models: the index for LF, CRLF, a missing final newline, an empty file and lines across scan chunks; edits mapped to rows; written files byte for byte, with CRLF and a byte order mark; undo values.
- App: a generated 20 MB file opens as a list; expanding, editing and saving changes only the edited line; Format and its undo; a change on disk; UTF-16 using the simplified view; copying, deleting and adding rows.
- Speed: scanning a generated 500 MB file, and saving a one-line change to it, each take a few seconds at most.
- By hand: scrolling, expanding, Find, VoiceOver, and light and dark mode with a real large file.

**Stages,** each usable on its own:
1. A read-only list: line numbers, colors, errors, Find and Go to Line.
2. Expanding, editing and saving.
3. Deleting and adding rows, and Format and Sort Keys with undo.
