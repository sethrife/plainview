# Collapsing prototype: results

Date: 2026-12-19
Decision: **Go.** The user tried the prototype with the small sample and a 5 MB file and reported that everything felt smooth.

## Checklist

| # | Check | Automated | On screen |
|---|---|---|---|
| 1 | − collapses, + expands, no leftover drawing | Toggle and click pass | Passed |
| 2 | Selecting across a collapsed line and copying gives the full text | Copy and selection pass | Passed |
| 3 | Find expands a collapsed match | Passes for selecting a hidden match | Passed |
| 4 | Arrow, Option-arrow and Shift-arrow | Pass | Not needed |
| 5 | Edits beside a collapsed line never lose hidden text; Undo restores | Pass | Not needed |
| 6 | Line numbers stay aligned when lines wrap | Pass | Not needed |
| 7 | Dark mode is readable | Picture checked | Not needed |
| 8 | Scrolling a 5 MB file is smooth | Cannot be automated here | Passed |
| 9 | Input methods and emoji above a collapsed line | Pass, simulated | Not tried |

## Flaws found and fixed

- Deleting the line break at the end of a collapsed header changed the text partly out of sight. The section now expands.
- Shift-Left and Shift-Right moved through hidden text one character at a time. They now cross it in one step.
- AppKit reports whole paragraphs as edited, so `TextEdit.exactRange` finds the real change. Without it, typing on a header line expands the section.

The code in the plan predates these fixes. The repository is the current version.

## Measurements

```
5 MB
  parse brackets:    0.017759917 seconds
  open:              0.33135575 seconds
  collapse one item: 0.002826125 seconds
  expand one item:   0.001245 seconds
  type one letter:   0.143635917 seconds
  collapse all:      2.621358042 seconds
  expand all:        0.038332041 seconds
```

Typing cost comes mostly from reparsing on every keystroke. The JSON milestone moves parsing to the background.
