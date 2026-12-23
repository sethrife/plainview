# Plainview: JSONL design

Date: 2026-12-22.

JSONL (JSON Lines) support: one JSON value per line, with up to 10 records expanded at a time into indented JSON that can be edited in place. The file on disk always keeps one record per line.

## 1. The JSONL file type

- **Files:** `.jsonl` and `.ndjson` open as JSONL. JSONL can also be chosen in the file type menu in the status bar.
- **Colors:** the same as JSON, from the existing Tree-sitter JSON grammar. Its `document` rule accepts any number of values in a row, so no new grammar is needed.
- **Error checking:** each line is checked on its own, and messages name the file line, such as "Line 12: expected a comma". A blank line in the middle of the file is a warning. A newline at the end of the file is not. An empty or all-whitespace file has no errors.
- **Format (⇧⌘F):** rewrites each record as compact, one-line JSON and removes blank lines. Numbers keep every digit and keys keep their order. It is one undo step.
- **Commands:** Sort Keys (within each record), Expand Record and Collapse Record. The Tab key works as in JSON.
- **Not included:** converting between JSONL and a JSON array, and other formats such as JSON Text Sequences or CSV.

## 2. Expanding and collapsing records

- **Controls:** each record line has a triangle in the gutter. Clicking it expands the record, and clicking it again collapses the record. The command palette has Expand Record and Collapse Record for the record at the caret. Collapse All (⌥⇧⌘←) also collapses every expanded record. Expand All (⌥⇧⌘→) only expands collapsed objects and arrays, and never expands records.
- **Display:** an expanded record is indented JSON, using the indent width from Settings. It is normal text: typing, Find, copy and undo work in it, and its objects and arrays collapse as in JSON.
- **Limit:** at most 10 records are expanded at a time. Trying to expand an 11th shows the notice "You can expand up to 10 records at a time. Collapse one first." Nothing collapses automatically.
- **Collapsing:** a valid record becomes one line. If it was not changed while expanded, its original line comes back exactly, spacing included. Otherwise it becomes compact JSON. An invalid record stays expanded and shows its error.
- **Invalid lines:** expanding a line that is not valid JSON shows its error, and the line stays as it is.
- **Undo:** expanding and collapsing are each one undo step.
- **Not remembered:** when a file is reopened, every record is collapsed.
- **Large files:** the simplified view for files over 5 MB has no expanding, as it has no collapsing.

## 3. Saving: the editor text and the file text

The editor text can contain expanded records, while the file text always has one record per line. `ExpandedRecords` works out the file text from the editor text.

- **File text:** lines outside expanded records are kept exactly. An expanded record becomes:
  - its original line, if it was not changed;
  - compact JSON, if it was changed and is valid;
  - its lines, each trimmed and then joined with single spaces, if it was changed and is invalid. Nothing typed is lost, and error checking shows that line as invalid.
- **Autosave and drafts** write the file text, so quitting or a crash while records are expanded leaves a valid file as long as every expanded record is valid. Encoding and line endings are kept.
- **Whole lines:** an expanded record always covers whole lines. An edit across its edge never pulls in the line break that separates it from the lines around it, and an edit covering the whole record turns it back into plain text as typed. While records are expanded, replacing more than one match at once (Replace All) is refused with a notice to collapse them first.
- **Line numbers** in the gutter are file lines: the first line of an expanded record shows its file line number, and the lines inside it show none. Lines after an expanded record keep their file line numbers.
- **Error positions:** the validator runs on the file text. `ExpandedRecords` moves each error to the editor text. An error in an expanded record comes from checking that record's own text as JSON, so it points into the expanded text.
- **Commands on the whole file** (Format, Sort Keys) collapse every expanded record and run on the file text, as one undo step. If an expanded record is invalid, they show its error and change nothing.
- **Copy** copies the editor text, so a copied expanded record is indented JSON.
- **Changes on disk:** the existing handling applies. A reload shows the new file text with every record collapsed. With unsaved changes, the user chooses between their version and the one on disk, as now.

## 4. Code structure

- **`JSONLLanguage`** (new, `Sources/JSONBundle/JSONLLanguage.swift`): `BundleInfo(id: "jsonl", name: "JSONL", fileExtensions: ["jsonl", "ndjson"])`, the JSON grammar, a validator and formatter per line, Sort Keys, and a record expander. It reuses `JSONReader` and `JSONWriter`.
- **`RecordExpander`** (new protocol in `Sources/PlainviewKit/LanguageBundle.swift`): `LanguageBundle` gets `var recordExpander: (any RecordExpander)? { get }`, `nil` by default through a protocol extension, so JSON and YAML do not change. Both methods throw a `Diagnostic` for invalid text:
  - `func expand(_ line: String, options: FormatOptions) throws -> String` returns indented JSON without a final newline;
  - `func collapse(_ text: String) throws -> String` returns one compact line without a newline.
- **`ExpandedRecords`** (new, `Sources/PlainviewKit/ExpandedRecords.swift`): a value type with no views. It holds the expanded ranges in the editor text, each with its original line and whether it changed. It:
  - moves ranges along with edits; an edit that crosses the edge of an expanded range marks it changed and stretches it to cover the edit;
  - works out the file text;
  - maps editor lines to file lines and back;
  - moves error positions from the file text to the editor text;
  - refuses an 11th expanded range.
- **Editor** (`FoldingController`, `GutterView`): triangles on record lines, no line numbers inside expanded records, and a callback when a triangle is clicked. Collapsing inside a record works as now.
- **App** (`DocumentWindowController`, `MainMenu`, `CommandPalette`, `BuiltInBundles`):
  - `Document.textSource` returns the file text;
  - expanding and collapsing are single undoable edits;
  - Format and bundle commands run on the file text;
  - palette commands for Expand Record and Collapse Record;
  - Collapse All also collapses records;
  - a reload clears `ExpandedRecords`;
  - `JSONLLanguage` is added to `BundleRegistry.builtIn`.

## 5. Testing

- **JSONL bundle** (`Tests/JSONBundleTests`):
  - valid files with big numbers, Unicode and escapes;
  - an invalid line gives the right line number;
  - a blank line in the middle gives a warning; a final newline and an empty file give nothing;
  - Format keeps the data and is idempotent;
  - Sort Keys works within each record;
  - expanding then collapsing keeps the data;
  - an invalid record cannot be expanded or collapsed.
- **`ExpandedRecords`** (`Tests/PlainviewKitTests`):
  - file text after expanding, editing and collapsing;
  - an unchanged record keeps its original line exactly;
  - a changed, invalid record is joined into one line with nothing lost;
  - edits before, inside and after an expanded range, and across its edge;
  - the 11th expand is refused;
  - line and error position mapping.
- **Editor and app** (`PlainviewEditorTests`, `PlainviewAppTests`):
  - expanding with the triangle and the palette, and undoing it;
  - autosave and drafts write one record per line while records are expanded;
  - a reload collapses every record;
  - Find and copy inside an expanded record;
  - Format and Sort Keys collapse first, and do nothing if an expanded record is invalid;
  - gutter line numbers match the file;
  - `.jsonl` and `.ndjson` open as JSONL.
- **By hand:** a light and dark screenshot check with two expanded records, and a real JSONL file of a few MB to make sure expanding feels fast.
