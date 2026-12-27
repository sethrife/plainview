# Plainview: CSV and TSV design

Date: 2026-12-26.

CSV and TSV files work the way JSONL does. Files up to 5 MB open in the text editor, larger ones in the record list, and in both a row expands in place into one line per field, each value next to its header:

```
id:    42
name:  Ada Lovelace
city:  London, UK
email: ada@example.com
```

Collapsing turns the row back into one CSV line, quoting only what needs it. Undo, saving only changed rows, Find, Go to Line, deleting and adding rows all work as they do for JSONL. The separator can be chosen, and Plainview guesses it for files that use semicolons or pipes.

## 1. File types and separators

- **Files:** `.csv` opens as CSV; `.tsv` and `.tab` open as TSV. Both can be chosen in the status bar's type menu.
- **Default separator:** comma for CSV, tab for TSV.
- **Guessing:** for a CSV file, Plainview reads the first row outside quotes. If it holds semicolons or pipes and no commas, the most common of the two becomes the separator. TSV files are not guessed.
- **Choosing:** the status bar shows the separator next to the type, such as "CSV · Semicolon". Clicking it opens a menu with Comma, Semicolon, Tab, Pipe and Other…, where Other takes any single character except a quote or a line break. The same choices are under View > Separator.
- **Choosing a separator only changes how Plainview reads the file.** The file is not changed. "Convert Separator To…" (section 3) rewrites the file with another separator.
- **Remembered per file:** the separator and the "First Row Is Header" setting (section 2) are kept in an extended attribute on the file (`app.plainview.csv`), so they follow the file when it is moved or renamed and its text is never touched. A file without the attribute uses the default or the guess. Settings for an unsaved draft are kept with the draft. If the attribute can't be written, such as on some network disks, the settings last until the window closes.
- **Colors:**
  - header names in the purple used for JSON keys (`TokenKind.key`);
  - separators dimmed (`TokenKind.comment`);
  - numbers in blue (`TokenKind.number`);
  - quoted fields in the normal text color, their quotes dimmed.
  The header row is colored only while "First Row Is Header" is on.
- **Not included:** a grid or spreadsheet view, sorting or filtering by a column, and comment lines starting with `#`.

## 2. The header row and expanded rows

- **Header row:** the first row gives the labels. View > "First Row Is Header" turns that off for a file; fields are then labeled `1`, `2`, `3`… The header row itself expands with the labels `1`, `2`, `3`…, so it can be edited in large files.
- **Layout:**
  - one line per field, `label: value`;
  - values start in one column, after the longest label plus the colon and one space;
  - labels longer than 24 characters don't move that column: their value starts after their own colon and one space;
  - labels are colored as keys, values as in section 1.
- **Rows that don't match the header:** extra fields are labeled by their number (`5:`, `6:`). Missing fields are not shown. Both give a warning (section 3).
- **Duplicate or empty header names:** shown as written. An empty name shows its number instead (`3:`).
- **Editing values:** a value is everything after its label, colon and the spaces up to the value column. Deleting all of it leaves the field empty.
- **Labels are fixed in an expanded row.** Each field's line must start with its label and colon, in order. If one doesn't, the row is invalid and stays expanded with an error such as `This line should start with "city:"`. Fields can't be added or removed in an expanded row; the header row is where labels change.
- **Line breaks in a value:** a value with a line break continues on the next lines, indented to the value column. Typing Return in a value and indenting the next line to that column adds a line break. A line indented less than the value column that doesn't start with the next label is an error.
- **Spaces at the edges:** a value that starts or ends with a space or a tab, or starts with a quote, is shown in quotes, with any quote inside doubled: `"  like this "`. Typing a value in this form gives the same result. This is the only time quotes show in an expanded row.
- **Collapsing:**
  - an unchanged row gets its original text back exactly;
  - a changed row is rebuilt with the file's separator. Fields you didn't change keep their original text, quotes included. Changed fields are quoted only when they contain the separator, a quote, a line break, or start or end with a space or a tab. A quote inside is doubled;
  - an invalid row stays expanded with its error, as for JSONL.
- **As for JSONL:** at most 10 rows expanded at once, with the same message; undo for expanding and collapsing; ▸ and ▾ buttons with VoiceOver names; the keyboard (→, Return, ←, Escape, Tab); "Edited" only when the text really changed; a row typed back to its original text keeps its original text.
- **TSV:** works as CSV with tabs. Quotes are honored when a file uses them, and fields are quoted by the same rules.

## 3. Error checking, Format and commands

- **Error checking,** per row, as you type in small files and in the background in large ones:
  - **Error:** a quote that's never closed. The mark sits on the opening quote: `This quote is never closed.` The field then ends at the end of that line, so the rows after it read normally. The same applies to a quoted field past the limit in section 4.
  - **Warning:** a row with a different number of fields from the header: `Row has 5 fields; the header has 4.` Only while "First Row Is Header" is on.
  - **Warning:** a quote inside an unquoted field (`ab"c`), or text after a closing quote (`"ab"c`). The quote is kept as part of the value, as most programs do.
  - **Warning:** a blank row between rows. A line break at the end of the file is fine.
  - The status bar, the dots and the limit of 1,000 errors and 1,000 warnings work as for JSONL.
- **Format (⇧⌘F):** rewrites every row with quotes only where needed (the rules in section 2) and removes blank rows. Values never change. An unclosed quote stops it, with the problem selected, as invalid lines stop Format in JSONL. One undo step. In large files it runs in the background with progress and Stop, as JSONL's Format does.
- **Convert Separator To…:** a sheet with Comma, Semicolon, Tab, Pipe and Other. It rewrites every row with the new separator, quoting by the same rules, then reads the file with that separator and saves the choice. It runs like Format: stopped by an unclosed quote, one undo step, in the background for large files. Undo also restores the previous separator.
- **As for JSONL:** Find, Go to Line and Collapse All everywhere; copying rows, deleting rows and Add Record Below (⌘Return) in the large-file list. Add Record Below opens an expanded row with every header label and empty values. Left empty and collapsed, it becomes a row of separators only (`,,,`).
- **Not included:** converting CSV to JSONL or JSON, sorting rows by a column, and adding or removing a column across the file.

## 4. Rows that span lines, and large files

- **Where a row ends:** at a line break (`\n`, `\r\n` or a lone `\r`) outside quotes. A quote opens a quoted field only at the start of a field, so a stray quote inside a field (section 3) doesn't affect where rows end.
- **Limit on a quoted field:** a quoted field that runs past 1,000 line breaks or a million characters is treated as unclosed. Its opening quote is marked as an error, and a new row starts at the first line break after that quote. This keeps a large file with one bad quote usable. Small files use the same rule, so both kinds of file split rows the same way.
- **Small files (the text editor):**
  - a row that spans lines shows as those lines, since they are the text;
  - ▸ sits on the row's first line, and expanding replaces all of the row's lines;
  - the gutter shows the file's line numbers: after a two-line row, the next row's number is two higher. An expanded row shows its first line's number and none inside it, as for JSONL.
- **Large files (the list):**
  - one list row per CSV row, with ↵ drawn, dimmed, where a field has a line break;
  - the number shown is the file line where the row starts, so numbers skip where a row spans lines;
  - Go to Line goes to the row containing that line; problems name the file line where they are;
  - the scan follows quotes as it finds rows. It is a little slower than JSONL's scan, about 2 seconds per gigabyte, and uses the same 4 bytes a row.
- **Line endings:** unchanged fields keep their line breaks exactly, CRLF included. Line breaks in changed fields and in new rows use the file's line ending.
- **The header in large files:** read from the first row when the file opens, and read again after the header row is edited and collapsed.
- **Encodings and limits:** as for JSONL. The list needs UTF-8, with or without a byte order mark; large files in other encodings use the simplified view. Small files can use any encoding Plainview reads. Files over 5 MB use the list, and files of 4 GB or more use the simplified view.

## 5. Code structure

- **`Sources/CSVBundle`** (new module):
  - `CSVParser`: splits text into rows and fields by quotes and a separator; reports problems with ranges; rebuilds a row from fields, quoting only fields that need it and keeping the original text of fields that didn't change.
  - `CSVLanguage`: the CSV and TSV bundles, with error checking, Format, Convert Separator To… and the record expander.
  - `CSVRecordExpander`: the aligned `label: value` layout and back, by the rules in section 2.
  - `CSVTokenizer`: colors. Tree-sitter grammars have a fixed separator, so this is a small hand-written colorer.
- **`PlainviewKit`:**
  - `LanguageBundle` gains two optional members, `nil` by default, so JSON, YAML and JSONL don't change: a tokenizer for bundles without a grammar, and a record finder that says where rows end.
  - `RecordExpander` methods take a `RecordContext` with the labels and the separator. JSONL ignores it.
  - `LineList` keeps row starts from the record finder when there is one, plus a sorted list of rows that span more than one file line and how many. A row's line number, and the row holding a line, are found by searching that list. Rows on one line cost nothing extra.
  - `ExpandedRecords`: a record can cover several lines, and line numbers count all of them.
- **`PlainviewEditor`:** the editor and the list color with the tokenizer when there is no grammar; the list draws ↵.
- **`PlainviewApp`:** the separator menu in the status bar, View > Separator, View > First Row Is Header and Convert Separator To…; reading and writing the extended attribute; `BuiltInBundles` gains CSV and TSV. `scripts/Info.plist` needs no change, as the app already opens any file.

## 6. Testing

- **Parser and expander:** quotes, doubled quotes, line breaks in fields, empty fields, spaces at the edges, CRLF and lone CR, every separator, guessing, expanding then collapsing gives the original text, changed rows quote only what needs it, unchanged fields keep their quotes, edited labels are refused, values with line breaks, the 24-character label rule.
- **Large files:** the quote-aware scan, including rows that cross the scan's chunks; the 1,000-line and million-character limit; line numbers and Go to Line with rows that span lines; scanning a generated 500 MB file in a few seconds.
- **App:** `.csv`, `.tsv` and `.tab` open with the right separator; a semicolon file is guessed; the separator and header settings survive closing and reopening; expanding, editing and saving in small and large files; Format and Convert Separator with undo; Add Record Below.
- **By hand:** colors in light and dark mode, multi-line rows in the editor and the list, and a real exported semicolon CSV.

## 7. Order of work

Two stages, each usable on its own, each with its own plan:

1. **Small files:** the parser, colors, error checking, separator and header settings, expanding and editing in the text editor, Format and Convert Separator.
2. **Large files:** the quote-aware scan, the list with ↵ and line numbers, and expanding, editing, deleting and adding rows in the list.
