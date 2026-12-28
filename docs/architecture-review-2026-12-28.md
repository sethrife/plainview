# Architecture review, 2026-12-28

The design is sound: dependencies go one way, large files have one clear model, and the save and undo rules are written down and tested, including with random sequences. The problems were in file size and in the tests around the app.

## Done

- **A test run could pass with tests missing.** `swift test` accepts a process that ends early with status 0, and `release.sh` relied on it. `scripts/test.sh` checks that every target ended.
- **`test-release.sh` had been failing** since the first real release, on that release's tag.
- **Tests left a preferences file each run.** They now use `TestDefaults`.
- **`Document`** held separator settings behind two locks used from eight places. They are `FileSeparatorSettings` now, with tests of its own.
- **`RecordListView` and `DocumentWindowController`** were split by what they do. Only code moved.
- **Tests added** for the palette, the menus, Settings and the separator sheet.

## Saving in line mode, out of Document  [Worth exploring]

Files: `Document.swift` (1,131 lines), about 350 of them.
Signal: the most changed file but one, and over 1,000 lines.
Problem: what a save leaves to save (`linesSaved`) can only be tested through a real document and AppKit's save.
Proposal: a plain type that takes the snapshot, the writer's output and the changes now, and gives the new lines, the changes left and where rows moved. `Document` keeps the calls to AppKit.
Proof: the randomized save tests in `LargeCSVSequenceTests` and `LargeJSONLTests`.
Risk: this is the code that protects people's files, and it works. Do it before the next change to saving, not on its own.

## Which surface a window shows, as one value  [Worth exploring]

Files: `DocumentWindowController.swift` (843 lines).
Problem: moving between the list and the editor is spread over flags such as `isSavingForList`, `isSavingToLeaveList`, `isSavingToRescan`, `unmappableFile` and `undecodableFile`, whose combinations aren't all possible.
Proposal: one enum of the states, with what each waits for.
When: before another surface or another kind of large file is added.

## Settings given to Document  [Speculative]

`Document` reads `AppSettings.shared` while its window is given settings. There is one settings object in the app, so nothing goes wrong; tests can't turn a type off for one document.

## Considered, not recommended

- **A protocol for the file system**, to fake saves: the tests use real files, which find real problems.
- **Splitting `LineEdits` or `RecordEditor`** (about 600 lines each): each does one job behind a small interface.
- **Tests that start `AppDelegate`**: a launch opens the user's drafts. `release.sh` runs the built app only to draw one window (`--snapshot`), so launching stays untested.
