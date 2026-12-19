# Plain text editor: results

Date: 2026-12-19
Decision: **Go.** After trying the fixed app, the user reported that it looks good.

## Checked by driving the real app code

A temporary driver started the app with its own drafts folder, typed, and then acted at once.

| Check | Result |
|---|---|
| Type in a draft and quit immediately; text is there at the next launch | Pass, after a fix |
| Type, wait for autosave, force quit; text is there at the next launch | Pass |
| Type in a file and close its tab immediately; saved without asking | Pass |
| Undo after a save and quit immediately; the undo is saved | Pass |
| Another program replaces or rewrites an open file; it reloads | Pass |
| Both sides change; banner appears and nothing is overwritten | Pass, after a fix |
| Three drafts open as tabs of one window | Pass |

## Flaws found and fixed

- Text typed just before quitting was lost, and edits after a reload were never saved. AppKit tracks edits through the undo manager, which is late or misses them. `Document` now counts edits itself, from the text storage.
- Updating the document state in the middle of a text edit crashed. Only the count changes during the edit; the interface updates afterwards.

The code in the plan predates these fixes. The repository is the current version.

## Hands-on checks

The user gave an overall go and did not report on each of these separately:

The save panel, Browse All Versions, Finder's Open With, settings, refusing an image, and the feel of a file over 5 MB.
