# Plainview: v1 design

Date: 2026-12-19
Status: awaiting review

## Purpose

Plainview is a native macOS text editor. It opens any text file as plain text. Language bundles add highlighting, collapsing, formatting, validation and commands for specific file types. Work is always saved automatically.

## Decisions

| Topic | Decision |
|---|---|
| Platform | Native macOS, Swift, AppKit with SwiftUI where it fits |
| Text view | `NSTextView` on TextKit 2; TextKit 1 for files over 5 MB |
| Parsing | Tree-sitter, for highlighting and collapsing |
| Bundles | Compiled in, behind an interface that could support external bundles later |
| Windows | Standard macOS windows with tabs |
| Saving | Always automatic, including files with invalid syntax |
| Distribution | Downloadable builds on GitHub Releases |

### Assumptions to confirm

- Minimum version is macOS 26.
- The app is not sandboxed and not prepared for the App Store.

## Architecture

Three layers, each made of separate Swift modules:

| Module | Responsibility | May import |
|---|---|---|
| `PlainviewApp` | Windows, tabs, menus, settings, text view, drafts, autosave | Kit and bundles |
| `PlainviewKit` | Bundle interface, registry, shared types | Tree-sitter wrapper only |
| `JSONBundle`, `YAMLBundle` | File-type behaviour | Kit, plus their own parsing libraries |

### Bundle interface

```swift
protocol LanguageBundle: Sendable {
    var info: BundleInfo { get }            // id, name, file extensions
    var grammar: Grammar? { get }           // parser + highlight and fold queries
    var formatter: (any Formatter)? { get }
    var validator: (any Validator)? { get }
    var commands: [BundleCommand] { get }   // may be empty
}
```

Type names are illustrative; the plan may rename them to avoid clashes with Foundation.

- Every capability is optional. Menu items for missing capabilities are dimmed.
- Bundles receive text and return results. They never access the text view, files or windows.
- A formatter takes the full text and options (such as tab width) and returns new text or throws an error with a location.
- A validator returns diagnostics: range, severity (error or warning) and message.
- A command declares whether it acts on the document or the selection. It returns replacement text or the content and file type of a new draft, with an optional notice to show the user.
- The app does all parsing, coloring, collapsing, error display and edit application.

### Choosing a bundle

The app matches the file extension, ignoring case, and falls back to plain text. The user can override the type from the status bar, including for drafts. An override lasts while the document is open; a draft's override is stored with the draft. Files belonging to a disabled bundle open as plain text.

## Saving

### Files on disk

- Changes save about one second after typing stops, and on app switch, tab close and quit. There is no save prompt.
- Opening a file never writes to it. Only user edits cause a save.
- Encoding, byte order mark and line endings are preserved.
- Undo works as usual. Older states are available through the system's Revert To > Browse All Versions.
- If another program changes the file and there are no pending edits, Plainview reloads it. If both sides changed, it asks which version to keep.
- If a save fails, a warning stays in the window until a save succeeds. The text stays in memory.

Invalid JSON or YAML is saved like any other text. A program watching the file may briefly read a broken version. This is accepted.

### Drafts

- A new document is a draft, autosaved in `~/Library/Application Support/Plainview/Drafts/`.
- Its displayed name comes from its first non-empty line, or "Untitled".
- Closing a draft's tab keeps the draft and asks nothing. Empty drafts are discarded on close.
- When a draft with text is all that is open, its tab has an X too, and closing it (the X or Cmd-W) opens a new draft in its place. Deleting the only draft open does the same. The red button closes the window.
- At launch, every draft opens as a tab, including drafts whose tabs were closed earlier. With no drafts, one empty tab opens. If the app is launched by opening a file, that file is the selected tab.
- File > Drafts lists all drafts and reopens closed ones.
- Delete Draft is in the File menu. It moves the draft to the Trash. File > Restore Deleted Draft brings back the last one, so it does not mix with text undo in other tabs.
- Cmd-S on a draft asks for a location. The file is written there first, then the draft is removed. The tab continues with the new file.
- Cmd-S on an existing file saves immediately.

Saved files do not reopen at launch. They are available in File > Open Recent.

## Interface

- **Icon:** a yellow sun rising over two lines of text, on green. `Icon/AppIcon.icon` is an Icon Composer file, and the build compiles it.
- **Window:** tabs on top, line numbers and collapse controls on the left, status bar at the bottom.
- **Status bar:** validity, cursor position, file type and encoding.
- **Errors:** underlined in the text, with a marker beside the line number. Clicking the validity status jumps to the first error.
- **Commands:** a menu named after the current file type, and a command palette on Shift-Cmd-P.
- **Title bar buttons:** Format, Collapse All and Expand All. They are dimmed when the file type does not support them.
- **Format:** runs only on request, from its button, a menu item and Shift-Cmd-F.
- **Settings:** font, tab width, line wrapping, appearance (light, dark, system), bundles on or off.

### Collapsing

- Bundles supply fold queries. The app computes the ranges and draws the controls.
- The control beside a range's first line is a minus sign when expanded and a plus sign when collapsed. Clicking it toggles the range.
- Only ranges spanning more than one line can collapse.
- A collapsed range shows its first line followed by an ellipsis. The goal is to show the closing delimiter on the same line, as in `{ … }`. If the prototype shows this is impractical in TextKit 2, the closing line may stay visible on its own row.
- Collapse All and Expand All are also in the View menu (Option-Shift-Cmd-Left and Right). Collapse All leaves a range that encloses all the others as it is, because collapsing it would leave a single line.
- Collapsing is visual only. Saving, copying and Find use the full text. Find expands a collapsed match.
- Collapse state is not remembered after a document closes.

## Bundles

### JSON (`.json`)

- **Highlight:** keys, strings, numbers, literals.
- **Collapse:** objects and arrays.
- **Format:** re-indents, keeping key order and exact number text. Duplicate keys are kept.
- **Validate:** syntax errors; warnings for duplicate keys. Comments are syntax errors.
- **Commands:** Minify, Sort Keys, Convert to YAML. Sort Keys also formats the document. Convert to YAML refuses duplicate keys.
- Nesting deeper than 500 levels is reported as an error.

### YAML (`.yaml`, `.yml`)

- **Highlight:** as JSON, plus comments, anchors and tags.
- **Collapse:** nested blocks, lists, multi-line strings.
- **Format:** makes small edits to indentation and spacing instead of regenerating the file, so comments survive. It compares the parsed data and the comments before and after, and cancels if anything differs. Nested blocks, including lists under a key, are indented by two spaces, whatever the tab width setting.
- **Validate:** syntax errors, duplicate keys, tab indentation. All are errors, because YAML does not allow duplicate keys.
- **Tab key:** inserts spaces up to the next multiple of two, because YAML does not allow tabs for indentation.
- **Commands:** Sort Keys, Convert to JSON. Sort Keys also formats the document. It moves comments with their entries and cancels if it cannot do so safely, for example when an alias would come before its anchor. Convert to JSON follows aliases and `<<` merges, and reads values by YAML 1.2, so `yes` and `no` are text.
- Nesting deeper than 500 levels is reported as an error.

### Shared rules

- Formatting and commands never change an invalid document. They jump to the error instead.
- Each format or command is one undo step.
- Convert opens a new draft and leaves the original alone. Converting YAML to JSON tells the user that comments are lost. It refuses, with an explanation, input that JSON cannot represent, such as multiple documents, custom tags or `.inf`.

## Reliability

- Parsing, validation, formatting and commands run off the main thread. Results for outdated text are discarded.
- Files over 5 MB open as plain text with a notice, without highlighting, collapsing, formatting, validation or commands. They also have no line numbers or cursor position. They use a text view on TextKit 1, because typing in TextKit 2 became very slow somewhere between 6 and 8 MB in early measurements. The limit may be adjusted after more measurement.
- Files that cannot be decoded as text are refused, so autosave cannot damage them.

## Releases

- A release script, run locally, takes a version number, runs the tests, builds a universal app (Apple silicon and Intel), signs it, and packages it as a DMG. It then opens the DMG and checks the app inside, including that both versions run where the Mac allows it.
- Signing has two modes. Without a Developer ID certificate, the script signs ad hoc, and the release notes explain how to allow the app in System Settings > Privacy & Security. With a certificate configured, it signs with Developer ID and notarizes the app and DMG.
- There is no Apple Developer account yet. Early releases use ad hoc signing. Getting an account is recommended before sharing Plainview widely, and needs no code changes.
- A separate publish step tags the version and uploads the DMG to GitHub Releases with release notes. It runs only when the user asks, and publishes only after the version is typed to confirm.
- Each release includes the license notices of the Tree-sitter packages, Yams and libyaml. They appear in the About window, after the license of Plainview itself, which is MIT.
- Versions follow semantic versioning, starting at 0.1.0.
- The project stays in local git until the user decides to create the GitHub repository. Publishing depends on that; building the DMG does not.
- Anyone can download releases only if the repository is public.

## Testing

- **Bundles:** sample files with expected results, including broken input. Checks that formatting never changes data and that formatting twice gives the same result as once.
- **App:** autosave, draft recovery after a forced quit, moving a draft to a file, external changes, save failures, encodings and line endings.
- **Collapsing:** Find, copy, save, undo and selection across collapsed ranges.

## Build order

1. Collapsing prototype on `NSTextView` and TextKit 2. If it fails, revisit the text view choice before continuing.
2. Plain text editor with autosave, drafts and tabs.
3. Bundle interface and JSON bundle.
4. YAML bundle.
5. Release script and first GitHub release.

## Not in v1

External plugins, folder sidebar, structure outline, alternate views such as Markdown preview, autocomplete, format on save, iCloud sync, automatic updates.
