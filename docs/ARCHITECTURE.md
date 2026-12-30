# Architecture

What the parts are, what may depend on what, and the rules that keep files safe. The reasons behind features are in [the specs](superpowers/specs).

## Targets

```text
Plainview (main.swift)
└─ PlainviewApp        documents, windows, menus, settings
   ├─ PlainviewEditor  text views, collapsing, the record list (AppKit, no documents)
   ├─ JSONBundle  YAMLBundle  CSVBundle   one file type each (no AppKit)
   └─ PlainviewKit     bundle interface, lines of large files, edits, search (no AppKit)
```

Dependencies only go down. The editor doesn't know any bundle, and the bundles don't know each other or the editor. A new file type is a target that implements `LanguageBundle`, listed in `BuiltInBundles.swift`.

## Three ways to show a file

`DocumentWindowController` picks one and swaps it when the type or the file changes. Each is a `TextSurface`.

| Surface | For | Text is held in |
|---|---|---|
| `EditorView` | files up to 5 MB | the text view (TextKit 2) |
| `RecordListView` | larger JSONL, CSV and TSV | the mapped file (`LineList`) and its changes (`LineEdits`) |
| `LargeTextView` | other larger files | the text view (TextKit 1) |

In **line mode**, a file is never held as text. `LineList` knows where each row starts, `LineEdits` holds only what changed, `LineDocument` reads one through the other, and `LineFileWriter` copies unchanged bytes. In **row mode**, a `RowScanner` finds rows that may span several file lines, as in CSV.

## Where things are

| Type | Files |
|---|---|
| `Document` | reading, saving, changes on disk. `SeparatorSettings.swift`: how a CSV file is read, and when that is written to it |
| `DocumentWindowController` | surfaces and types. `+Commands`: menus and when they are on. `+Checking`: problems. `+Closing`: closing the only document. `+Renaming`: naming a draft. `+LineChanges`, `+LineWork`, `+Records`, `+Separator`: the record list's undo steps |
| `RecordListView` | rows, scanning, selection. `+Find`, `+Sideways`, `+Copying`, `+Records` (expanded records). `RecordTable`, `RecordRow`, `RowTextView`: its views |
| `RecordEditor` | expanded records in the editor; `ExpandedRecordView` is the list's |

## Rules

- **Edits are counted by the document**, not by AppKit's undo manager, so no edit is mistaken for saved.
- **A save writes a snapshot** taken on the main thread. What changed while it wrote is worked out afterwards and saved again.
- **Changes are relative to one mapped file.** Lists scanned in two ways never mix; undo that crosses a save keeps absolute text.
- **The file never holds one text with another text's separator** (`FileSeparatorSettings`).
- **Parsing, checking, searching and formatting run off the main thread**, and a result for text that has changed is dropped.
- **Nothing measures or decodes every line of a large file** to show it.

## Tests

Each target has a test target. Run them with `scripts/test.sh`, not `swift test`: a test process that ends early with status 0 counts as passed there. Two things to know when adding tests:

- Sending a scroll event to AppKit stops the main run loop, which ends the test process.
- Use `TestDefaults` for settings. A defaults suite leaves a file in `~/Library/Preferences`.
