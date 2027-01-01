<img src="docs/images/icon.png" width="96" alt="">

# Plainview

A plain text editor for the Mac that saves as you type.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/window-dark.png">
  <img src="docs/images/window-light.png" width="760" alt="A Plainview window showing a YAML file with colors, line numbers and collapse controls">
</picture>

## Features

- **Never save by hand.** Files save as you type. New documents are kept as drafts until you give them a place, and drafts reopen as tabs the next time you start Plainview. A draft is named after its first line; double-click its tab or title to give it another name.
- **JSON, JSONL and YAML.** Colors, collapsible sections, error checking, formatting and sorting by key. You can also convert between JSON and YAML. In JSONL files, expand up to 10 records at a time to read and edit them as indented JSON; they're saved as one line each.
- **CSV and TSV.** Colors, error checking and Format, which quotes only what needs it. Expand up to 10 rows at a time to read and edit them with each value next to its column's name; they're saved as rows again. Plainview notices semicolon and pipe files, and you can choose any separator in the status bar or under View > Separator, turn off View > First Row Is Header, or rewrite the file with another separator using View > Convert Separator To…. Plainview remembers these settings for each file. CSV and TSV files over 5 MB open as a list with one row per CSV row, like large JSONL files: a line break inside a quoted field shows as ↵, and line numbers match the file.
- **Formatting that keeps your work.** YAML comments stay, JSON numbers keep every digit, and each format is a single undo step.
- **Any text file.** Other files open as plain text. Encoding and line endings stay as they were. Files over 5 MB open in a simplified view that stays fast. JSONL files over 5 MB open as a list with one row per line, with line numbers, colors, error checking, Find and Go to Line (⌘L). Long lines scroll sideways, and Find highlights every match. Match Case and Whole Word are buttons in its find bar; in other files they are in the menu of the find bar's magnifying glass, as Ignore Case and Full Word. Expand up to 10 records at a time to edit them as indented JSON (click ▸, or press Return or →), and collapse them again (click ▾, or press ← or Escape); saving writes only the lines you changed. Delete rows with the Delete key or Edit > Delete, and add a record below the selection with View > Add Record Below (⌘Return). Format and Sort Keys work on the whole file in the background, with progress in the status bar; stop them with the button next to the progress, ⌘. or Escape. Each of these is one undo step. Turn off View > Wrap Lines to scroll expanded records sideways instead of wrapping them. The list needs UTF-8; JSONL files need LF or CRLF line endings.

## Install

Plainview needs macOS 26 or later and a Mac with Apple silicon. For an Intel Mac, use [0.8.5](../../releases/tag/v0.8.5), the last version that supports them.

Download the disk image from [Releases](../../releases), open it, and drag Plainview to Applications.

Plainview is notarized by Apple. The first time you open it, macOS asks whether to open an app downloaded from the internet: click Open.

## Shortcuts

| Action | Keys |
|---|---|
| Command palette | ⇧⌘P |
| Format | ⇧⌘F |
| Collapse all sections | ⌥⇧⌘← |
| Expand all sections | ⌥⇧⌘→ |
| Find | ⌘F |
| Find and replace | ⌥⌘F |
| Go to line | ⌘L |

## Build it yourself

You need Xcode with Swift 6.2 or later. The first build downloads a few open source packages.

```bash
scripts/test.sh        # run the tests
scripts/build-app.sh   # build build/Plainview.app
```

Each file type is a bundle that implements [`LanguageBundle`](Sources/PlainviewKit/LanguageBundle.swift). [`JSONBundle`](Sources/JSONBundle) is a good example to start from. How the app is put together is in [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md).

## License

[MIT](LICENSE). Plainview also includes open source software by others. Its licenses are listed in Plainview > About Plainview.
