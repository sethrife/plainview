# Collapsing Prototype Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Prove that `NSTextView` on TextKit 2 can collapse text reliably, and leave behind tested modules the real editor can use.

**Architecture:** `PlainviewKit` holds pure logic: line lookup, fold ranges and collapse state. `PlainviewEditor` connects that state to a TextKit 2 text view and draws the gutter. `FoldingPrototype` is a small app for trying it by hand, taking a picture and measuring speed.

**Tech Stack:** Swift 6.4, Swift Package Manager, AppKit, TextKit 2, Swift Testing, macOS 26 or later. No third-party packages.

**Spec:** `docs/superpowers/specs/2026-12-19-plainview-design.md`

---

## Scope

This is plan 1 of 5, one per milestone in the spec's build order. The spec makes this prototype a go/no-go gate, so the later plans are written after it passes. "Later plans" at the end records what each covers and what this one taught us.

The prototype opens files read-only: it never writes to disk. Autosave, tabs, Tree-sitter and settings are not part of it.

## How collapsing works

TextKit 2 asks its content storage delegate whether to show each paragraph. Answering "no" hides it without touching the text. The header line is drawn by a custom layout fragment that adds ` … },` after it. That stand-in is drawn only, so it can never be copied or saved.

Never read `textView.layoutManager`. Doing so silently switches the view to TextKit 1 and breaks collapsing.

## Files

| File | Responsibility |
|---|---|
| `Package.swift` | Targets; grows as tasks add them |
| `Sources/PlainviewKit/LineIndex.swift` | Offset to line lookup |
| `Sources/PlainviewKit/Fold.swift` | Parser ranges to whole-line folds |
| `Sources/PlainviewKit/FoldState.swift` | What is collapsed, and how edits affect it |
| `Sources/PlainviewEditor/BracketScanner.swift` | Temporary bracket matcher, until Tree-sitter |
| `Sources/PlainviewEditor/FoldingController.swift` | Connects the text view to `FoldState` |
| `Sources/PlainviewEditor/CollapsedLineFragment.swift` | Draws ` … },` |
| `Sources/PlainviewEditor/GutterView.swift` | Line numbers, − and + |
| `Sources/PlainviewEditor/EditorView.swift` | Assembles the pieces |
| `Sources/FoldingPrototype/main.swift` | Window, `--snapshot`, `--measure` |

All offsets are UTF-16, matching `NSString` and `NSTextView`. Line numbers are zero-based in code and one-based on screen.

---

### Task 1: Package and line lookup

**Files:**
- Create: `Package.swift`, `Sources/PlainviewKit/LineIndex.swift`
- Test: `Tests/PlainviewKitTests/LineIndexTests.swift`

- [ ] **Step 1: Create a branch**

```bash
cd /Users/srife/Projects/Plainview
git switch -c folding-prototype
```

- [ ] **Step 2: Create the package**

`Package.swift`:

```swift
// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Plainview",
    platforms: [.macOS(.v26)],
    targets: [
        .target(name: "PlainviewKit"),
        .testTarget(name: "PlainviewKitTests", dependencies: ["PlainviewKit"]),
    ]
)
```

- [ ] **Step 3: Write the failing tests**

`Tests/PlainviewKitTests/LineIndexTests.swift`:

```swift
import Foundation
import Testing
import PlainviewKit

@Test func lineIndexHandlesEveryLineEnding() {
    #expect(LineIndex("").starts == [0])
    #expect(LineIndex("a\nb").starts == [0, 2])
    #expect(LineIndex("a\r\nb").starts == [0, 3])
    #expect(LineIndex("a\rb\n").starts == [0, 2, 4])
}

@Test func lineIndexFindsLinesAndRanges() {
    let index = LineIndex("ab\ncd\n")
    #expect(index.line(at: 0) == 0)
    #expect(index.line(at: 2) == 0)
    #expect(index.line(at: 3) == 1)
    #expect(index.line(at: 6) == 2)
    #expect(index.range(ofLine: 1) == NSRange(location: 3, length: 3))
    #expect(index.range(ofLine: 2) == NSRange(location: 6, length: 0))
}

@Test func lineIndexCountsUTF16() {
    #expect(LineIndex("😀\nx").starts == [0, 3])
}
```

- [ ] **Step 4: Run the tests and see them fail**

Run: `swift test`
Expected: an error, because `PlainviewKit` has no source files yet.

- [ ] **Step 5: Implement**

`Sources/PlainviewKit/LineIndex.swift`:

```swift
import Foundation

/// Maps UTF-16 offsets to zero-based line numbers. Line ranges include the line ending.
public struct LineIndex: Sendable, Equatable {
    public let starts: [Int]
    public let length: Int

    public init(_ text: String) {
        var starts = [0]
        var offset = 0
        var previousWasCR = false
        for unit in text.utf16 {
            offset += 1
            if unit == 0x0A {
                if previousWasCR { starts[starts.count - 1] = offset } else { starts.append(offset) }
            } else if unit == 0x0D || unit == 0x2028 || unit == 0x2029 || unit == 0x85 {
                starts.append(offset)
            }
            previousWasCR = unit == 0x0D
        }
        self.starts = starts
        self.length = offset
    }

    public var count: Int { starts.count }

    public func line(at offset: Int) -> Int {
        var low = 0
        var high = starts.count
        while high - low > 1 {
            let middle = (low + high) / 2
            if starts[middle] <= offset { low = middle } else { high = middle }
        }
        return low
    }

    public func range(ofLine line: Int) -> NSRange {
        let end = line + 1 < starts.count ? starts[line + 1] : length
        return NSRange(location: starts[line], length: end - starts[line])
    }
}
```

- [ ] **Step 6: Run the tests and see them pass**

Run: `swift test`
Expected: 3 tests pass.

- [ ] **Step 7: Commit**

```bash
git add Package.swift Sources Tests
git commit -m "feat: add package and line index"
```

### Task 2: Resolve folds to whole lines

**Files:**
- Create: `Sources/PlainviewKit/Fold.swift`
- Test: `Tests/PlainviewKitTests/FoldTests.swift`

Two rules matter here. Each line gets one control, so the longest range starting on a line wins. A closing line that opens another fold, such as `}, {`, stays visible, or the second fold would lose its header.

- [ ] **Step 1: Write the failing tests**

`Tests/PlainviewKitTests/FoldTests.swift`:

```swift
import Foundation
import Testing
import PlainviewKit

private func resolve(_ text: String, _ ranges: [FoldRange]) -> [Fold] {
    Fold.resolve(ranges, in: text, lines: LineIndex(text))
}

@Test func foldHidesLinesAfterTheHeader() {
    let text = "{\n  a\n},\nz"
    let folds = resolve(text, [FoldRange(start: 0, end: 7)])
    #expect(folds.count == 1)
    #expect(folds[0].headerLine == 0)
    #expect((text as NSString).substring(with: folds[0].hiddenRange) == "  a\n},\n")
    #expect(folds[0].suffix == " … },")
}

@Test func singleLineRangesDoNotFold() {
    #expect(resolve("{ a }\n", [FoldRange(start: 0, end: 5)]).isEmpty)
}

@Test func longestRangeWinsOnASharedHeaderLine() {
    let text = "[{\n a\n}\n]"
    let folds = resolve(text, [FoldRange(start: 1, end: 7), FoldRange(start: 0, end: 9)])
    #expect(folds.map(\.id) == [0])
}

@Test func closingLineThatOpensAnotherFoldStaysVisible() {
    let text = "{\n a\n}, {\n b\n}"
    let folds = resolve(text, [FoldRange(start: 0, end: 6), FoldRange(start: 8, end: 14)])
    #expect(folds.count == 2)
    #expect((text as NSString).substring(with: folds[0].hiddenRange) == " a\n")
    #expect(folds[0].suffix == " …")
}

@Test func blocksWithoutAClosingBracketShowOnlyTheEllipsis() {
    let text = "key:\n  a: 1\n  b: 2\n"
    let folds = resolve(text, [FoldRange(start: 0, end: 18)])
    #expect(folds[0].suffix == " …")
}
```

- [ ] **Step 2: Run the tests and see them fail**

Run: `swift test`
Expected: the build fails with `cannot find type 'Fold' in scope`.

- [ ] **Step 3: Implement**

`Sources/PlainviewKit/Fold.swift`:

```swift
import Foundation

/// A collapsible region as a parser reports it, in UTF-16 offsets.
public struct FoldRange: Hashable, Sendable {
    /// Offset of the first character, such as `{`.
    public let start: Int
    /// Offset just past the last character, such as `}`.
    public let end: Int

    public init(start: Int, end: Int) {
        self.start = start
        self.end = end
    }
}

/// A collapsible region resolved to whole lines.
public struct Fold: Hashable, Sendable {
    /// Offset of the opening character. Identifies the fold.
    public let id: Int
    public let headerLine: Int
    /// The whole lines to hide when collapsed.
    public let hiddenRange: NSRange
    /// Text drawn after the header line when collapsed, such as ` … },`.
    public let suffix: String

    /// Resolves parser ranges to folds, sorted by line, with at most one per header line.
    public static func resolve(_ ranges: [FoldRange], in text: String, lines: LineIndex) -> [Fold] {
        var longest: [Int: FoldRange] = [:]
        for range in ranges {
            let header = lines.line(at: range.start)
            guard lines.line(at: max(range.start, range.end - 1)) > header else { continue }
            if let known = longest[header], known.end >= range.end { continue }
            longest[header] = range
        }

        let string = text as NSString
        return longest.compactMap { header, range in
            let last = lines.line(at: range.end - 1)
            // A closing line that opens another fold, such as `}, {`, must stay visible.
            let keepsLastLine = longest[last] != nil
            let lastHidden = keepsLastLine ? last - 1 : last
            guard lastHidden > header else { return nil }

            let start = lines.range(ofLine: header + 1).location
            let hidden = NSRange(location: start, length: NSMaxRange(lines.range(ofLine: lastHidden)) - start)
            var suffix = " …"
            if !keepsLastLine {
                let closing = string.substring(with: lines.range(ofLine: last))
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if let first = closing.first, "}])".contains(first) { suffix += " " + closing }
            }
            return Fold(id: range.start, headerLine: header, hiddenRange: hidden, suffix: suffix)
        }
        .sorted { $0.headerLine < $1.headerLine }
    }
}
```

- [ ] **Step 4: Run the tests and see them pass**

Run: `swift test`
Expected: 8 tests pass.

- [ ] **Step 5: Commit**

```bash
git add Sources Tests
git commit -m "feat: resolve parser ranges to folds"
```

### Task 3: Collapse state

**Files:**
- Create: `Sources/PlainviewKit/FoldState.swift`
- Test: `Tests/PlainviewKitTests/FoldStateTests.swift`

A fold is identified by the offset of its opening character. After an edit, `applyEdit` moves those offsets and `setFolds` then drops any that no longer match a real fold.

- [ ] **Step 1: Write the failing tests**

`Tests/PlainviewKitTests/FoldStateTests.swift`:

```swift
import Foundation
import Testing
import PlainviewKit

private let text = "{\n  a: {\n   b\n  }\n}"

private func makeState(_ text: String = text) -> FoldState {
    var state = FoldState()
    let string = text as NSString
    let outer = string.range(of: "{").location
    let inner = string.range(of: "a: {").location + 3
    let innerEnd = string.range(of: "  }").location + 3
    state.setFolds(Fold.resolve(
        [FoldRange(start: inner, end: innerEnd), FoldRange(start: outer, end: string.length)],
        in: text, lines: LineIndex(text)))
    return state
}

@Test func toggleCollapsesAndExpands() throws {
    var state = makeState()
    let inner = try #require(state.fold(atLine: 1))
    state.toggle(inner)
    #expect(state.isCollapsed(inner))
    #expect(state.hiddenRanges == [inner.hiddenRange])
    state.toggle(inner)
    #expect(state.hiddenRanges.isEmpty)
}

@Test func nestedCollapsesMergeAndInnerSurvivesOuter() throws {
    var state = makeState()
    let outer = try #require(state.fold(atLine: 0))
    let inner = try #require(state.fold(atLine: 1))
    state.toggle(inner)
    state.toggle(outer)
    #expect(state.hiddenRanges == [outer.hiddenRange])
    state.toggle(outer)
    #expect(state.hiddenRanges == [inner.hiddenRange])
}

@Test func hiddenRangeLookupUsesHalfOpenBounds() throws {
    var state = makeState()
    let inner = try #require(state.fold(atLine: 1))
    state.toggle(inner)
    #expect(state.hiddenRange(containing: inner.hiddenRange.location - 1) == nil)
    #expect(state.hiddenRange(containing: inner.hiddenRange.location) == inner.hiddenRange)
    #expect(state.hiddenRange(containing: NSMaxRange(inner.hiddenRange)) == nil)
}

@Test func revealExpandsEveryEnclosingFold() throws {
    var state = makeState()
    state.toggle(try #require(state.fold(atLine: 0)))
    state.toggle(try #require(state.fold(atLine: 1)))
    let hit = (text as NSString).range(of: "b")
    #expect(state.reveal(hit) == true)
    #expect(state.hiddenRanges.isEmpty)
    #expect(state.reveal(hit) == false)
}

@Test func editBeforeACollapsedFoldMovesIt() throws {
    var state = makeState()
    state.toggle(try #require(state.fold(atLine: 1)))
    let edited = "{\nxx  a: {\n   b\n  }\n}"
    state.applyEdit(editedRange: NSRange(location: 2, length: 2), delta: 2)
    state.setFolds(makeState(edited).folds)
    let inner = try #require(state.fold(atLine: 1))
    #expect(state.isCollapsed(inner))
}

@Test func editInsideHiddenTextExpandsTheFold() throws {
    var state = makeState()
    state.toggle(try #require(state.fold(atLine: 1)))
    let location = (text as NSString).range(of: "b").location
    let edited = "{\n  a: {\n   xb\n  }\n}"
    state.applyEdit(editedRange: NSRange(location: location, length: 1), delta: 1)
    state.setFolds(makeState(edited).folds)
    #expect(state.hiddenRanges.isEmpty)
}
```

- [ ] **Step 2: Run the tests and see them fail**

Run: `swift test`
Expected: the build fails with `cannot find type 'FoldState' in scope`.

- [ ] **Step 3: Implement**

`Sources/PlainviewKit/FoldState.swift`:

```swift
import Foundation

/// Tracks which folds are collapsed. Never changes the text.
public struct FoldState: Sendable {
    public private(set) var folds: [Fold] = []
    private var collapsed: Set<Int> = []
    /// Hidden ranges, sorted and merged.
    public private(set) var hiddenRanges: [NSRange] = []

    public init() {}

    public func fold(atLine line: Int) -> Fold? {
        var low = 0
        var high = folds.count
        while low < high {
            let middle = (low + high) / 2
            if folds[middle].headerLine < line { low = middle + 1 } else { high = middle }
        }
        return low < folds.count && folds[low].headerLine == line ? folds[low] : nil
    }

    public func isCollapsed(_ fold: Fold) -> Bool { collapsed.contains(fold.id) }

    public mutating func toggle(_ fold: Fold) {
        if collapsed.remove(fold.id) == nil { collapsed.insert(fold.id) }
        rebuild()
    }

    /// Replaces the folds, dropping collapsed entries that no longer exist.
    public mutating func setFolds(_ newFolds: [Fold]) {
        folds = newFolds
        collapsed.formIntersection(newFolds.map(\.id))
        rebuild()
    }

    /// Moves collapsed folds to follow an edit. Folds whose hidden text was edited expand.
    /// `editedRange` is in the new text; `delta` is the change in length.
    /// Call `setFolds` with freshly parsed folds straight afterwards.
    public mutating func applyEdit(editedRange: NSRange, delta: Int) {
        let oldEnd = editedRange.location + editedRange.length - delta
        var moved: Set<Int> = []
        for fold in folds where collapsed.contains(fold.id) {
            let hidden = fold.hiddenRange
            let touchesHidden = editedRange.location < NSMaxRange(hidden) && oldEnd > hidden.location
                || editedRange.location >= hidden.location && editedRange.location < NSMaxRange(hidden)
            if touchesHidden { continue }
            moved.insert(oldEnd <= fold.id ? fold.id + delta : fold.id)
        }
        collapsed = moved
    }

    /// Expands every fold hiding any part of `range`. Returns whether anything changed.
    public mutating func reveal(_ range: NSRange) -> Bool {
        let before = collapsed.count
        for fold in folds where collapsed.contains(fold.id) {
            let hidden = fold.hiddenRange
            if range.location < NSMaxRange(hidden) && max(NSMaxRange(range), range.location + 1) > hidden.location {
                collapsed.remove(fold.id)
            }
        }
        guard collapsed.count != before else { return false }
        rebuild()
        return true
    }

    /// The hidden range containing `offset`, if any.
    public func hiddenRange(containing offset: Int) -> NSRange? {
        var low = 0
        var high = hiddenRanges.count
        while low < high {
            let middle = (low + high) / 2
            if NSMaxRange(hiddenRanges[middle]) <= offset { low = middle + 1 } else { high = middle }
        }
        guard low < hiddenRanges.count, hiddenRanges[low].location <= offset else { return nil }
        return hiddenRanges[low]
    }

    private mutating func rebuild() {
        var merged: [NSRange] = []
        for fold in folds where collapsed.contains(fold.id) {
            if let last = merged.last, fold.hiddenRange.location <= NSMaxRange(last) {
                merged[merged.count - 1] = NSUnionRange(last, fold.hiddenRange)
            } else {
                merged.append(fold.hiddenRange)
            }
        }
        hiddenRanges = merged
    }
}
```

- [ ] **Step 4: Run the tests and see them pass**

Run: `swift test`
Expected: 14 tests pass.

- [ ] **Step 5: Commit**

```bash
git add Sources Tests
git commit -m "feat: track collapsed folds across edits"
```

### Task 4: Temporary bracket scanner

**Files:**
- Modify: `Package.swift`
- Create: `Sources/PlainviewEditor/BracketScanner.swift`
- Test: `Tests/PlainviewEditorTests/BracketScannerTests.swift`

- [ ] **Step 1: Add the editor targets**

`Package.swift`:

```swift
// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Plainview",
    platforms: [.macOS(.v26)],
    targets: [
        .target(name: "PlainviewKit"),
        .target(name: "PlainviewEditor", dependencies: ["PlainviewKit"]),
        .testTarget(name: "PlainviewKitTests", dependencies: ["PlainviewKit"]),
        .testTarget(name: "PlainviewEditorTests", dependencies: ["PlainviewEditor", "PlainviewKit"]),
    ]
)
```

- [ ] **Step 2: Write the failing tests**

`Tests/PlainviewEditorTests/BracketScannerTests.swift`:

```swift
import Testing
import PlainviewKit
import PlainviewEditor

@Test func findsNestedBrackets() {
    #expect(Set(BracketScanner.ranges(in: "{[1]}")) == [FoldRange(start: 1, end: 4), FoldRange(start: 0, end: 5)])
}

@Test func ignoresBracketsInStrings() {
    #expect(BracketScanner.ranges(in: #"{"a": "}\"{"}"#) == [FoldRange(start: 0, end: 13)])
}

@Test func ignoresUnmatchedBrackets() {
    #expect(BracketScanner.ranges(in: "{[}").isEmpty)
}
```

- [ ] **Step 3: Run the tests and see them fail**

Run: `swift test`
Expected: an error, because `PlainviewEditor` has no source files yet.

- [ ] **Step 4: Implement**

`Sources/PlainviewEditor/BracketScanner.swift`:

```swift
import PlainviewKit

/// Finds matching brackets outside double-quoted strings.
/// Prototype only: Tree-sitter replaces this in the JSON bundle milestone.
public enum BracketScanner {
    public static func ranges(in text: String) -> [FoldRange] {
        var result: [FoldRange] = []
        var open: [(unit: UInt16, offset: Int)] = []
        var inString = false
        var escaped = false
        var offset = 0
        for unit in text.utf16 {
            defer { offset += 1 }
            if inString {
                if escaped { escaped = false }
                else if unit == 0x5C { escaped = true }
                else if unit == 0x22 || unit == 0x0A { inString = false }
                continue
            }
            switch unit {
            case 0x22: inString = true
            case 0x7B, 0x5B: open.append((unit, offset))
            case 0x7D, 0x5D:
                // `{` and `}`, and `[` and `]`, are two apart.
                if let last = open.last, last.unit + 2 == unit {
                    open.removeLast()
                    result.append(FoldRange(start: last.offset, end: offset + 1))
                }
            default: break
            }
        }
        return result
    }
}
```

- [ ] **Step 5: Run the tests and see them pass**

Run: `swift test`
Expected: 17 tests pass: 14 in one target and 3 in the other.

- [ ] **Step 6: Commit**

```bash
git add Package.swift Sources Tests
git commit -m "feat: add temporary bracket scanner"
```

### Task 5: Collapsing text view

**Files:**
- Create: `Sources/PlainviewEditor/CollapsedLineFragment.swift`, `Sources/PlainviewEditor/FoldingController.swift`, `Sources/PlainviewEditor/GutterView.swift`, `Sources/PlainviewEditor/EditorView.swift`
- Test: `Tests/PlainviewEditorTests/FoldingControllerTests.swift`

These four files depend on each other, so they arrive together. The tests use a real text view in a window that is never shown.

- [ ] **Step 1: Write the failing tests**

`Tests/PlainviewEditorTests/FoldingControllerTests.swift`:

```swift
import AppKit
import Testing
import PlainviewKit
@testable import PlainviewEditor

private let sample = """
{
  "name": "plainview",
  "window": {
    "width": 900,
    "height": 600
  },
  "tabSize": 2
}
"""

@MainActor
private final class Fixture {
    let editor: EditorView
    let window: NSWindow
    var textView: NSTextView { editor.textView }

    init(_ text: String = sample) {
        editor = EditorView(text: text, parse: BracketScanner.ranges)
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: 500),
                          styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = editor.scrollView
        window.makeFirstResponder(editor.textView)
        window.layoutIfNeeded()
    }

    /// One-based line numbers currently shown in the gutter.
    var shownLines: [Int] { editor.gutter.visibleLines().map { $0.line + 1 } }

    func offset(of string: String) -> Int { (textView.string as NSString).range(of: string).location }

    /// Waits until work already queued on the main queue, such as the deferred refresh, has run.
    func settle() async {
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
    }
}

@MainActor @Suite(.serialized) struct FoldingControllerTests {
    @Test func staysOnTextKit2() {
        let fixture = Fixture()
        fixture.editor.controller.toggle(line: 2)
        _ = fixture.shownLines
        #expect(fixture.textView.textLayoutManager != nil)
    }

    @Test func collapsingHidesLinesAndExpandingRestoresThem() {
        let fixture = Fixture()
        #expect(fixture.shownLines == [1, 2, 3, 4, 5, 6, 7, 8])
        fixture.editor.controller.toggle(line: 2)
        #expect(fixture.shownLines == [1, 2, 3, 7, 8])
        fixture.editor.controller.toggle(line: 2)
        #expect(fixture.shownLines == [1, 2, 3, 4, 5, 6, 7, 8])
    }

    @Test func followingLineMovesUpWhenCollapsed() throws {
        let fixture = Fixture()
        let before = try #require(fixture.editor.gutter.visibleLines().first { $0.line == 3 })
        fixture.editor.controller.toggle(line: 2)
        let after = try #require(fixture.editor.gutter.visibleLines().first { $0.line == 6 })
        #expect(abs(before.y - after.y) < 0.5)
    }

    @Test func collapsingNeverChangesText() {
        let fixture = Fixture()
        fixture.editor.controller.toggle(line: 2)
        #expect(fixture.textView.string == sample)
        #expect(fixture.textView.undoManager?.canUndo != true)
    }

    @Test(arguments: [false, true])
    func copyingCopiesEverything(collapsed: Bool) {
        let fixture = Fixture()
        if collapsed { fixture.editor.controller.toggle(line: 2) }
        fixture.textView.selectAll(nil)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let types = fixture.textView.writablePasteboardTypes
        board.declareTypes(types, owner: nil)
        #expect(fixture.textView.writeSelection(to: board, types: types))
        #expect(board.string(forType: .string) == sample)
    }

    @Test func selectingHiddenTextExpandsIt() {
        let fixture = Fixture()
        fixture.editor.controller.toggle(line: 2)
        fixture.textView.setSelectedRange((sample as NSString).range(of: "height"))
        #expect(fixture.shownLines == [1, 2, 3, 4, 5, 6, 7, 8])
        #expect(fixture.textView.selectedRange() == (sample as NSString).range(of: "height"))
    }

    @Test func arrowKeysStepOverCollapsedText() {
        let fixture = Fixture()
        fixture.editor.controller.toggle(line: 2)
        let headerEnd = fixture.offset(of: "\"window\": {") + 11
        let nextLine = fixture.offset(of: "  \"tabSize\"")
        fixture.textView.setSelectedRange(NSRange(location: headerEnd, length: 0))
        fixture.textView.moveRight(nil)
        #expect(fixture.textView.selectedRange().location == nextLine)
        fixture.textView.moveLeft(nil)
        #expect(fixture.textView.selectedRange().location == headerEnd)
        fixture.textView.moveDown(nil)
        #expect(fixture.editor.controller.lines.line(at: fixture.textView.selectedRange().location) == 6)
    }

    @Test func collapsingMovesTheCaretOutOfHiddenText() {
        let fixture = Fixture()
        fixture.textView.setSelectedRange(NSRange(location: fixture.offset(of: "900"), length: 0))
        fixture.editor.controller.toggle(line: 2)
        #expect(fixture.textView.selectedRange().location == fixture.offset(of: "\"window\": {") + 11)
    }

    @Test func typingAboveKeepsTheRangeCollapsed() async {
        let fixture = Fixture()
        fixture.editor.controller.toggle(line: 2)
        fixture.textView.insertText("\n", replacementRange: NSRange(location: 1, length: 0))
        await fixture.settle()
        #expect(fixture.shownLines == [1, 2, 3, 4, 8, 9])
    }

    @Test func undoingAHiddenEditExpandsIt() async {
        let fixture = Fixture()
        fixture.textView.insertText("1", replacementRange: NSRange(location: fixture.offset(of: "900"), length: 0))
        fixture.editor.controller.toggle(line: 2)
        fixture.textView.undoManager?.undo()
        await fixture.settle()
        #expect(fixture.textView.string == sample)
        #expect(fixture.shownLines == [1, 2, 3, 4, 5, 6, 7, 8])
    }
}
```

- [ ] **Step 2: Run the tests and see them fail**

Run: `swift test`
Expected: the build fails with `cannot find type 'EditorView' in scope`.

- [ ] **Step 3: Draw the stand-in for collapsed text**

`Sources/PlainviewEditor/CollapsedLineFragment.swift`:

```swift
import AppKit

/// Draws a header line followed by a stand-in for the collapsed text, such as ` … },`.
/// The stand-in is drawn only. It is never part of the document.
final class CollapsedLineFragment: NSTextLayoutFragment {
    var suffix = NSAttributedString()

    private var suffixOrigin: CGPoint {
        guard let line = textLineFragments.last else { return .zero }
        // The line includes its newline, which has no width.
        return CGPoint(x: line.typographicBounds.maxX, y: line.typographicBounds.minY)
    }

    override var renderingSurfaceBounds: CGRect {
        super.renderingSurfaceBounds.union(CGRect(origin: suffixOrigin, size: suffix.size()))
    }

    override func draw(at point: CGPoint, in context: CGContext) {
        super.draw(at: point, in: context)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
        suffix.draw(at: CGPoint(x: point.x + suffixOrigin.x, y: point.y + suffixOrigin.y))
        NSGraphicsContext.restoreGraphicsState()
    }
}
```

- [ ] **Step 4: Connect the text view to the collapse state**

`Sources/PlainviewEditor/FoldingController.swift`:

```swift
import AppKit
import PlainviewKit

/// Connects a TextKit 2 text view to a `FoldState`.
@MainActor
public final class FoldingController: NSObject {
    public let textView: NSTextView
    public private(set) var state = FoldState()
    public private(set) var lines = LineIndex("")
    public var onChange: (() -> Void)?

    private let parse: (String) -> [FoldRange]
    private let layoutManager: NSTextLayoutManager
    private let contentStorage: NSTextContentStorage

    public init(textView: NSTextView, parse: @escaping (String) -> [FoldRange]) {
        guard let layoutManager = textView.textLayoutManager,
              let contentStorage = textView.textContentStorage else {
            preconditionFailure("FoldingController needs a TextKit 2 text view")
        }
        self.textView = textView
        self.parse = parse
        self.layoutManager = layoutManager
        self.contentStorage = contentStorage
        super.init()
        contentStorage.delegate = self
        layoutManager.delegate = self
        textView.delegate = self
        textView.textStorage?.delegate = self
        reparse()
    }

    public func toggle(line: Int) {
        guard let fold = state.fold(atLine: line) else { return }
        state.toggle(fold)
        relayout(from: lines.range(ofLine: line).location, to: NSMaxRange(fold.hiddenRange))
        if state.isCollapsed(fold) { moveSelectionOut(of: fold) }
        onChange?()
    }

    public func reveal(_ range: NSRange) {
        guard let first = state.hiddenRange(containing: range.location)
            ?? state.hiddenRanges.first(where: { NSIntersectionRange($0, range).length > 0 }) else { return }
        guard state.reveal(range) else { return }
        relayout(from: max(0, first.location - 1), to: max(NSMaxRange(first), NSMaxRange(range)))
        onChange?()
    }

    private func reparse() {
        let text = textView.string
        lines = LineIndex(text)
        state.setFolds(Fold.resolve(parse(text), in: text, lines: lines))
    }

    private func moveSelectionOut(of fold: Fold) {
        let selection = textView.selectedRange()
        let hidden = fold.hiddenRange
        let caretInside = selection.location >= hidden.location && selection.location < NSMaxRange(hidden)
        guard caretInside || NSIntersectionRange(selection, hidden).length > 0 else { return }
        textView.setSelectedRange(NSRange(location: endOfHeader(before: hidden), length: 0))
    }

    /// The caret position at the end of the visible line before a hidden range.
    private func endOfHeader(before hidden: NSRange) -> Int {
        let string = textView.string as NSString
        var contentsEnd = 0
        string.getLineStart(nil, end: nil, contentsEnd: &contentsEnd,
                            for: NSRange(location: hidden.location - 1, length: 0))
        return contentsEnd
    }

    /// Marks paragraphs as changed so TextKit asks again which ones to show.
    private func relayout(from start: Int, to end: Int) {
        guard let storage = textView.textStorage else { return }
        let range = (storage.string as NSString).lineRange(
            for: NSRange(location: start, length: min(end, storage.length) - start))
        contentStorage.performEditingTransaction {
            storage.edited(.editedAttributes, range: range, changeInLength: 0)
        }
        textView.needsDisplay = true
    }

    private func offset(of location: any NSTextLocation) -> Int {
        contentStorage.offset(from: contentStorage.documentRange.location, to: location)
    }
}

extension FoldingController: @MainActor NSTextContentStorageDelegate {
    public func textContentManager(
        _ textContentManager: NSTextContentManager,
        shouldEnumerate textElement: NSTextElement,
        options: NSTextContentManager.EnumerationOptions
    ) -> Bool {
        guard !state.hiddenRanges.isEmpty, let range = textElement.elementRange else { return true }
        return state.hiddenRange(containing: offset(of: range.location)) == nil
    }
}

extension FoldingController: @MainActor NSTextLayoutManagerDelegate {
    public func textLayoutManager(
        _ textLayoutManager: NSTextLayoutManager,
        textLayoutFragmentFor location: any NSTextLocation,
        in textElement: NSTextElement
    ) -> NSTextLayoutFragment {
        if let range = textElement.elementRange,
           let fold = state.fold(atLine: lines.line(at: offset(of: range.location))),
           state.isCollapsed(fold) {
            let fragment = CollapsedLineFragment(textElement: textElement, range: range)
            fragment.suffix = NSAttributedString(string: fold.suffix, attributes: [
                .font: textView.font ?? .monospacedSystemFont(ofSize: 13, weight: .regular),
                .foregroundColor: NSColor.secondaryLabelColor,
            ])
            return fragment
        }
        return NSTextLayoutFragment(textElement: textElement, range: textElement.elementRange)
    }
}

extension FoldingController: @MainActor NSTextStorageDelegate {
    public func textStorage(
        _ textStorage: NSTextStorage,
        didProcessEditing editedMask: NSTextStorageEditActions,
        range editedRange: NSRange,
        changeInLength delta: Int
    ) {
        guard editedMask.contains(.editedCharacters) else { return }
        let hadHidden = !state.hiddenRanges.isEmpty
        state.applyEdit(editedRange: editedRange, delta: delta)
        reparse()
        if hadHidden {
            // Editing can expand or move folds; refresh once this edit has finished.
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.relayout(from: 0, to: self.textView.textStorage?.length ?? 0)
                self.onChange?()
            }
        }
        onChange?()
    }
}

extension FoldingController: NSTextViewDelegate {
    public func textView(
        _ textView: NSTextView,
        willChangeSelectionFromCharacterRanges oldRanges: [NSValue],
        toCharacterRanges newRanges: [NSValue]
    ) -> [NSValue] {
        guard newRanges.count == 1, let new = newRanges.first?.rangeValue,
              let hidden = state.hiddenRange(containing: new.location) else { return newRanges }
        if new.length > 0 {
            // Find selects its match: show it.
            if NSMaxRange(new) <= NSMaxRange(hidden) { reveal(new) }
            return newRanges
        }
        // The caret steps over collapsed text.
        let old = oldRanges.first?.rangeValue.location ?? 0
        let header = endOfHeader(before: hidden)
        let target = old <= header && NSMaxRange(hidden) < lines.length ? NSMaxRange(hidden) : header
        return [NSValue(range: NSRange(location: target, length: 0))]
    }
}
```

- [ ] **Step 5: Draw the gutter**

`Sources/PlainviewEditor/GutterView.swift`:

```swift
import AppKit
import PlainviewKit

/// Draws line numbers and the − and + collapse controls.
public final class GutterView: NSRulerView {
    private let controller: FoldingController
    private let font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)

    public init(scrollView: NSScrollView, controller: FoldingController) {
        self.controller = controller
        super.init(scrollView: scrollView, orientation: .verticalRuler)
        clientView = controller.textView
        ruleThickness = 56
        clipsToBounds = true
        controller.onChange = { [weak self] in self?.needsDisplay = true }
        scrollView.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(
            self, selector: #selector(scrolled),
            name: NSView.boundsDidChangeNotification, object: scrollView.contentView)
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError("not supported") }

    @objc private func scrolled() { needsDisplay = true }

    /// Visible lines with their vertical position and height in gutter coordinates.
    public func visibleLines() -> [(line: Int, y: CGFloat, height: CGFloat)] {
        let textView = controller.textView
        guard let layout = textView.textLayoutManager, let content = layout.textContentManager else { return [] }
        let visible = textView.visibleRect
        var result: [(line: Int, y: CGFloat, height: CGFloat)] = []
        let first = layout.textLayoutFragment(for: CGPoint(x: 0, y: max(0, visible.minY - textView.textContainerOrigin.y)))
        layout.enumerateTextLayoutFragments(
            from: first?.rangeInElement.location ?? layout.documentRange.location, options: [.ensuresLayout]
        ) { fragment in
            let frame = fragment.layoutFragmentFrame
            let top = frame.minY + textView.textContainerOrigin.y
            if top > visible.maxY { return false }
            let offset = content.offset(from: content.documentRange.location, to: fragment.rangeInElement.location)
            let height = fragment.textLineFragments.first?.typographicBounds.height ?? frame.height
            let y = self.convert(CGPoint(x: 0, y: top), from: textView).y
            result.append((self.controller.lines.line(at: offset), y, height))
            return true
        }
        return result
    }

    public override func draw(_ dirtyRect: NSRect) {
        NSColor.textBackgroundColor.setFill()
        dirtyRect.fill()
        drawHashMarksAndLabels(in: dirtyRect)
    }

    public override func drawHashMarksAndLabels(in rect: NSRect) {
        for (line, y, height) in visibleLines() {
            drawText("\(line + 1)", rightEdge: ruleThickness - 22, y: y, height: height, color: .tertiaryLabelColor)
            if let fold = controller.state.fold(atLine: line) {
                let sign = controller.state.isCollapsed(fold) ? "+" : "−"
                drawText(sign, rightEdge: ruleThickness - 8, y: y, height: height, color: .secondaryLabelColor)
            }
        }
    }

    private func drawText(_ text: String, rightEdge: CGFloat, y: CGFloat, height: CGFloat, color: NSColor) {
        let string = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: color])
        let size = string.size()
        string.draw(at: CGPoint(x: rightEdge - size.width, y: y + (height - size.height) / 2))
    }

    public override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard point.x >= ruleThickness - 22,
              let hit = visibleLines().first(where: { point.y >= $0.y && point.y < $0.y + $0.height }) else { return }
        controller.toggle(line: hit.line)
    }
}
```

- [ ] **Step 6: Assemble the editor**

`Sources/PlainviewEditor/EditorView.swift`:

```swift
import AppKit
import PlainviewKit

/// A scrolling text view with a gutter and collapsing.
@MainActor
public final class EditorView {
    public let scrollView: NSScrollView
    public let controller: FoldingController
    public let gutter: GutterView
    public var textView: NSTextView { controller.textView }

    public init(text: String, parse: @escaping (String) -> [FoldRange]) {
        let textView = NSTextView(usingTextLayoutManager: true)
        textView.isRichText = false
        textView.allowsUndo = true
        textView.usesFindBar = true
        textView.isIncrementalSearchingEnabled = true
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.font = .monospacedSystemFont(ofSize: 13, weight: .regular)
        textView.textColor = .textColor
        textView.isVerticallyResizable = true
        textView.autoresizingMask = [.width]
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.string = text

        let scrollView = NSScrollView(frame: NSRect(x: 0, y: 0, width: 700, height: 500))
        scrollView.hasVerticalScroller = true
        scrollView.documentView = textView
        textView.frame = NSRect(origin: .zero, size: scrollView.contentSize)

        self.scrollView = scrollView
        controller = FoldingController(textView: textView, parse: parse)
        gutter = GutterView(scrollView: scrollView, controller: controller)
        scrollView.verticalRulerView = gutter
        scrollView.hasVerticalRuler = true
        scrollView.rulersVisible = true
    }
}
```

- [ ] **Step 7: Run the tests and see them pass**

Run: `swift test`
Expected: 27 tests pass: 14 in one target and 13 in the other.

- [ ] **Step 8: Commit**

```bash
git add Sources Tests
git commit -m "feat: collapse text in a TextKit 2 text view"
```

### Task 6: Prototype app

**Files:**
- Modify: `Package.swift`
- Create: `Sources/FoldingPrototype/main.swift`

- [ ] **Step 1: Add the app target**

`Package.swift`:

```swift
// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Plainview",
    platforms: [.macOS(.v26)],
    targets: [
        .target(name: "PlainviewKit"),
        .target(name: "PlainviewEditor", dependencies: ["PlainviewKit"]),
        .executableTarget(name: "FoldingPrototype", dependencies: ["PlainviewEditor"]),
        .testTarget(name: "PlainviewKitTests", dependencies: ["PlainviewKit"]),
        .testTarget(name: "PlainviewEditorTests", dependencies: ["PlainviewEditor", "PlainviewKit"]),
    ]
)
```

- [ ] **Step 2: Write the app**

`Sources/FoldingPrototype/main.swift`:

```swift
import AppKit
import PlainviewEditor

let sample = """
{
  "name": "plainview",
  "window": {
    "width": 900,
    "height": 600,
    "tabs": [
      "config.json",
      "deploy.yaml"
    ]
  },
  "tabSize": 2
}
"""

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

func makeMenu() -> NSMenu {
    let main = NSMenu()
    func submenu(_ title: String) -> NSMenu {
        let item = main.addItem(withTitle: title, action: nil, keyEquivalent: "")
        let menu = NSMenu(title: title)
        item.submenu = menu
        return menu
    }
    submenu("App").addItem(withTitle: "Quit", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
    let edit = submenu("Edit")
    edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
    edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
    edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
    edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
    edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
    edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
    let find = edit.addItem(withTitle: "Find", action: #selector(NSTextView.performTextFinderAction(_:)), keyEquivalent: "f")
    find.tag = NSTextFinder.Action.showFindInterface.rawValue
    let next = edit.addItem(withTitle: "Find Next", action: #selector(NSTextView.performTextFinderAction(_:)), keyEquivalent: "g")
    next.tag = NSTextFinder.Action.nextMatch.rawValue
    return main
}

/// Builds a JSON array of small objects of roughly the given size.
func largeSample(megabytes: Int) -> String {
    var text = "[\n"
    var index = 0
    while text.utf8.count < megabytes * 1_000_000 {
        text += "  {\n    \"id\": \(index),\n    \"name\": \"item \(index)\",\n    \"enabled\": true\n  },\n"
        index += 1
    }
    return text + "  {}\n]\n"
}

@MainActor func makeWindow(_ editor: EditorView) -> NSWindow {
    let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 700, height: 500),
        styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
    window.title = "Folding Prototype"
    window.contentView = editor.scrollView
    window.center()
    return window
}

/// Prints how long common actions take, including layout of the visible area.
@MainActor func measure(megabytes: Int) {
    let text = largeSample(megabytes: megabytes)
    let clock = ContinuousClock()
    print("\(megabytes) MB")
    print("  parse brackets:    \(clock.measure { _ = BracketScanner.ranges(in: text) })")
    var editor: EditorView!
    var window: NSWindow!
    func show() {
        window.layoutIfNeeded()
        editor.textView.textLayoutManager?.textViewportLayoutController.layoutViewport()
        _ = editor.gutter.visibleLines()
    }
    print("  open:              \(clock.measure { editor = EditorView(text: text, parse: BracketScanner.ranges); window = makeWindow(editor); show() })")
    print("  collapse one item: \(clock.measure { editor.controller.toggle(line: 1); show() })")
    print("  expand one item:   \(clock.measure { editor.controller.toggle(line: 1); show() })")
    print("  type one letter:   \(clock.measure { editor.textView.insertText(" ", replacementRange: NSRange(location: 1, length: 0)); show() })")
    print("  collapse all:      \(clock.measure { editor.controller.toggle(line: 0); show() })")
    print("  expand all:        \(clock.measure { editor.controller.toggle(line: 0); show() })")
}

/// Writes a picture of the sample with "window" collapsed.
@MainActor func snapshot(to path: String) throws {
    let editor = EditorView(text: sample, parse: BracketScanner.ranges)
    let window = makeWindow(editor)
    window.appearance = NSAppearance(named: .aqua)
    editor.controller.toggle(line: 2)
    window.layoutIfNeeded()
    let view = editor.scrollView
    guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
    view.cacheDisplay(in: view.bounds, to: bitmap)
    try bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
}

let arguments = CommandLine.arguments
if arguments.count == 3, arguments[1] == "--measure", let megabytes = Int(arguments[2]) {
    measure(megabytes: megabytes)
    exit(0)
}
if arguments.count == 3, arguments[1] == "--snapshot" {
    try snapshot(to: arguments[2])
    exit(0)
}

// An optional argument names a file to load. The prototype never writes it back.
let text = arguments.count > 1 ? try String(contentsOfFile: arguments[1], encoding: .utf8) : sample

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.mainMenu = makeMenu()

let editor = EditorView(text: text, parse: BracketScanner.ranges)
let window = makeWindow(editor)
window.makeKeyAndOrderFront(nil)
window.makeFirstResponder(editor.textView)
app.activate()
app.run()
```

- [ ] **Step 3: Build and take a picture**

```bash
swift build -c release
.build/release/FoldingPrototype --snapshot .build/folding.png
```

Open `.build/folding.png`. Expected: lines 1, 2, 3, 11 and 12. Line 3 reads `"window": { … },` with `+` beside it, and line 1 has `−`.

- [ ] **Step 4: Measure speed**

Run these one at a time with nothing else busy:

```bash
.build/release/FoldingPrototype --measure 1
.build/release/FoldingPrototype --measure 5
```

Expected at 5 MB, roughly: open 0.3 s, collapse one item 3 ms, collapse all 2.7 s. Do not use more than 6 MB; see "What we learned".

- [ ] **Step 5: Commit**

```bash
git add Package.swift Sources
git commit -m "feat: add folding prototype app"
```

### Task 7: Hands-on check and decision

**Files:**
- Create: `docs/superpowers/results/folding-prototype.md`

- [ ] **Step 1: Try it by hand**

Run: `.build/release/FoldingPrototype`

Check each item and note pass or fail:

1. Clicking − collapses and clicking + expands, with no flicker or leftover drawing.
2. Dragging a selection across a collapsed line, copying and pasting elsewhere gives the full text.
3. Cmd-F for `height` while "window" is collapsed expands it and highlights the match.
4. Arrow keys, Option-arrow and Shift-arrow behave sensibly around a collapsed line.
5. Typing at the end of a collapsed header line, and deleting backward from the line after it, never loses hidden text. Undo restores every change.
6. Narrowing the window until lines wrap keeps line numbers aligned.
7. Dark mode is readable.
8. Scrolling a 5 MB file is smooth, with numbers staying beside their lines.
9. An input method (such as Pinyin) and an emoji typed above a collapsed line work.

- [ ] **Step 2: Fix failures test-first**

For each failure, use superpowers:systematic-debugging, add a failing test to `FoldingControllerTests.swift` where the behavior can be tested, fix it, and commit.

- [ ] **Step 3: Record the decision**

Write `docs/superpowers/results/folding-prototype.md` with the checklist results, the measurements from Task 6 and one of these decisions:

- **Go:** every item passes.
- **Go with limits:** only cosmetic failures remain. List them.
- **Stop:** hidden text can be lost, or items 1 to 5 cannot be fixed. Revisit the text view choice in the spec.

- [ ] **Step 4: Commit and show the user**

```bash
git add docs
git commit -m "docs: record folding prototype results"
```

Show the user the results and get their decision before merging `folding-prototype` into `main` locally. Do not push; the project is local only.

---

## What we learned while planning

The code above was built and tested in a scratch folder before this plan was written. Timings are from that machine, with a file of small JSON objects (about 70,000 lines per MB):

| | TextKit 2, no collapsing code | TextKit 2, this code | TextKit 1 |
|---|---|---|---|
| Type one letter, 2 MB | 1 ms | 55 ms | 2 ms |
| Type one letter, 8 MB | 0.7 to 8.5 s | not measured | not measured |
| Type one letter, 10 MB | 2 to 11 s | 2.5 to 12 s | 2 ms |
| Type one letter, 50 MB | not measured | not measured | 2 ms |

- **TextKit 2 has a cliff between 6 and 8 MB** in this sample, with or without our code. The spec now limits bundles to 5 MB and opens larger files as plain text in a TextKit 1 view.
- **Reparsing on every keystroke costs about 50 ms at 2 MB.** That is acceptable in a prototype and not in the app.
- **Collapsing one huge region is slow:** about 0.5 s per MB hidden.

## Later plans

Each is written when the one before it is finished.

2. **Plain text editor:** document windows with tabs, autosave, drafts, encodings, status bar, settings. Includes the TextKit 1 view for files over 5 MB.
3. **Bundle interface and JSON bundle:** Tree-sitter replaces `BracketScanner` and parsing moves to the background. `FoldState` must then shift its folds itself on each edit, because new ones arrive later.
4. **YAML bundle:** including the formatter that keeps comments.
5. **Releases:** release script, DMG and the first GitHub release.
