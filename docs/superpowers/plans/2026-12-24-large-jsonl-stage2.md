# Large JSONL, Stage 2: Expanding, Editing and Saving — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** In the record list for JSONL files over 5 MB, expand up to 10 records in place, edit them, and save by writing only the changed lines, without ever holding the whole file as text.

**Architecture:** The document stops decoding large JSONL files. It maps the file (`LineList`) and keeps changes as `LineEdits`, a value type of replaced lines. Saving snapshots the lines, the edits and the expanded records, writes a new file in the background with `LineFileWriter` (copying unchanged byte ranges), and maps the new file using the line starts the writer returns, so nothing is rescanned. In the list, an expanded record is a small `EditorView` laid over the table across a few filler rows (`ListRows` maps table rows to file lines), so every row keeps one fixed height and the table stays fast with millions of rows.

**Tech Stack:** Swift 6.4, AppKit (`NSTableView`, `NSDocument` asynchronous saving), Swift Testing, SwiftTreeSitter.

**Spec:** `docs/superpowers/specs/2026-12-24-large-jsonl-design.md`, sections 3 and 4, stage 2. Stage 1's plan and results: `docs/superpowers/plans/2026-12-24-large-jsonl-stage1.md`, `docs/superpowers/results/large-jsonl-stage1.md`.

---

## Background

- **Branch:** create it before Task 1 and check the commit email:

```bash
cd /Users/srife/Projects/Plainview
git switch -c large-jsonl-edit
git config user.email   # 8890591+sethrife@users.noreply.github.com
```

- **What exists (stage 1):** `LineFile`/`LineList` (`Sources/PlainviewKit/LineFile.swift`), `LineChecker`, `LineSearch` (byte prefilter, `limit`), `RecordListView` with `RecordTable`, `RecordRow`, `ListFindBar` (`Sources/PlainviewEditor/`), and the window code in `Sources/PlainviewApp/DocumentWindowController.swift` (`surfaceKind`, `canUseList`, `makeSurface`, `replaceSurface`, `stopWork`, `applyType`, `saveForList`, `isWaitingForList`, `unmappableFile`, `checkLines`, `typeBundle`, `go(toLine:)`). Read them before starting a task that touches them.
- **What stage 1 left to remove:** the list keeps the whole text in a hidden text view, and `Document` decodes the whole file into `text`. Task 4 and Task 6 remove both.
- **Rows and lines:** "line" means a file line (0-based in code, shown 1-based). "Row" means a table row. Without expanded records they are the same; an expanded record adds filler rows after its line (Task 7).
- **Edits in this stage are replacements only.** The row count never changes. Deleting and adding rows is stage 3, which will change `LineEdits`'s storage but not its callers.
- **Saved line rules** (the same as the small-file editor's `ExpandedRecords`): an expanded record that wasn't changed saves its original line; a changed one saves `expander.collapse(text)`; if that throws, its lines are trimmed and joined with single spaces (`ExpandedRecords.joined`), so nothing typed is lost.
- **Undo decision:** typing inside an expanded record has its own undo manager while that record has focus (the record's text view asks its delegate for it). Expanding, collapsing and the line changes they make go on the document's undo manager. This keeps the document's undo stack free of actions that target text views which collapsing destroys. The spec says "the same undo list"; this is the deliberate exception, and the results write-up must say so.
- **Run tests** with `swift test --filter <name>`; the full suite with `swift test` must pass after every task.
- **Commit trailer:** end every commit message with `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`.

## Files

- Modify `Sources/PlainviewKit/LineFile.swift`: `LineList.init(file:starts:)`, `LineFile.listFormat`.
- Create `Sources/PlainviewKit/LineEdits.swift`: replaced lines.
- Create `Sources/PlainviewKit/LineFileWriter.swift`: writes lines plus edits, returns the new line starts.
- Create `Sources/PlainviewKit/ListRows.swift`: table rows ↔ file lines with expanded records.
- Modify `Sources/PlainviewKit/LineSearch.swift`: search through edits.
- Modify `Sources/PlainviewKit/ExpandedRecords.swift`: `savedLine(text:original:isChanged:collapse:)`.
- Modify `Sources/PlainviewApp/Document.swift`: line mode (map, edits, saving, entering and leaving).
- Modify `Sources/PlainviewEditor/RecordListView.swift`: rows through edits; no hidden text; expanded records.
- Create `Sources/PlainviewEditor/ExpandedRecordView.swift`: one expanded record.
- Modify `Sources/PlainviewApp/DocumentWindowController.swift`, `MainMenu.swift`, `README.md`.
- Tests: `Tests/PlainviewKitTests/LineEditsTests.swift`, `LineFileWriterTests.swift`, `ListRowsTests.swift`, `LineSearchTests.swift`, `LineFileTests.swift`; `Tests/PlainviewAppTests/LineModeTests.swift`, `LargeJSONLTests.swift`; `Tests/PlainviewEditorTests/RecordListViewTests.swift`, `ExpandedRecordTests.swift`.

---

### Task 1: `LineEdits`, `LineList.init(file:starts:)` and the saved line rule

**Files:**
- Create: `Sources/PlainviewKit/LineEdits.swift`
- Modify: `Sources/PlainviewKit/LineFile.swift`, `Sources/PlainviewKit/ExpandedRecords.swift`
- Test: `Tests/PlainviewKitTests/LineEditsTests.swift`

- [ ] **Step 1: Write the failing tests**

```swift
import Foundation
import Testing
@testable import PlainviewKit

struct LineEditsTests {
    func lines(_ text: String) throws -> LineList {
        var lines = LineList(file: try LineFile(data: Data(text.utf8)))
        lines.scanAll()
        return lines
    }

    @Test func rowsReadThroughEdits() throws {
        let file = try lines("a\nb\nc\n")
        var edits = LineEdits()
        #expect(edits.isEmpty)
        edits.replace(line: 1, with: "B", original: "b")
        #expect(edits.text(ofLine: 1, in: file) == "B")
        #expect(edits.text(ofLine: 2, in: file) == "c")
        #expect(edits.isChanged(1) && !edits.isChanged(0))
        #expect(edits.changedLines == [1])
    }

    @Test func goingBackToTheOriginalRemovesTheChange() throws {
        var edits = LineEdits()
        edits.replace(line: 0, with: "x", original: "a")
        edits.replace(line: 0, with: "a", original: "a")
        #expect(edits.isEmpty)
    }

    @Test func savedChangesAreRemovedAndLaterOnesKept() {
        var saved = LineEdits()
        saved.replace(line: 0, with: "x", original: "a")
        saved.replace(line: 5, with: "y", original: "b")
        var now = saved
        now.replace(line: 5, with: "z", original: "b")   // changed again during the save
        now.replace(line: 9, with: "w", original: "c")   // new during the save
        let left = now.removing(saved)
        #expect(left.changedLines == [5, 9])
        #expect(left.replaced[5] == "z")
    }

    @Test func changedLinesAreSorted() {
        var edits = LineEdits()
        for line in [9, 2, 5] { edits.replace(line: line, with: "\(line)", original: "") }
        #expect(edits.changedLines == [2, 5, 9])
    }

    @Test func aListCanBeMadeFromKnownStarts() throws {
        let file = try LineFile(data: Data("ab\ncd\n".utf8))
        let list = LineList(file: file, starts: [0, 3, 6])
        #expect(list.isComplete)
        #expect(list.count == 2)
        #expect(list.text(ofLine: 1) == "cd")
    }

    @Test func savedLinesFollowTheEditorsRules() {
        let collapse: (String) throws -> String = { text in
            guard text.contains("{") else { throw Diagnostic(range: NSRange(location: 0, length: 1), message: "Bad.") }
            return text.replacingOccurrences(of: "\n", with: "").replacingOccurrences(of: " ", with: "")
        }
        #expect(ExpandedRecords.savedLine(text: "{\n  \"a\": 1\n}", original: "{ \"a\":1 }", isChanged: false, collapse: collapse) == "{ \"a\":1 }")
        #expect(ExpandedRecords.savedLine(text: "{\n  \"a\": 2\n}", original: "{\"a\":1}", isChanged: true, collapse: collapse) == "{\"a\":2}")
        #expect(ExpandedRecords.savedLine(text: "bad\n  text", original: "x", isChanged: true, collapse: collapse) == "bad text")
    }
}
```

- [ ] **Step 2: Run them to see them fail**

Run: `swift test --filter LineEditsTests`
Expected: build failure, `cannot find 'LineEdits' in scope`.

- [ ] **Step 3: Write the code**

Create `Sources/PlainviewKit/LineEdits.swift`:

```swift
import Foundation

/// Changes to a `LineList`, by line. In this stage a change replaces a line's text; the number of lines never changes.
/// A value type, so undo can keep the value before a change.
public struct LineEdits: Sendable, Equatable {
    /// Replaced lines: the new text, without a line ending.
    public private(set) var replaced: [Int: String] = [:]

    public init() {}

    public var isEmpty: Bool { replaced.isEmpty }

    public func isChanged(_ line: Int) -> Bool { replaced[line] != nil }

    /// The changed lines in order.
    public var changedLines: [Int] { replaced.keys.sorted() }

    /// A line's text: its replacement, or the line as it is in the file.
    public func text(ofLine line: Int, in lines: LineList) -> String {
        replaced[line] ?? lines.text(ofLine: line)
    }

    /// Replaces a line. Text equal to the line's `original` (its text in the file) removes the change.
    public mutating func replace(line: Int, with text: String, original: String) {
        precondition(!text.contains("\n"), "A line can't hold a line break.")
        replaced[line] = text == original ? nil : text
    }

    /// The changes left once `saved` has been written: those made or changed since.
    public func removing(_ saved: LineEdits) -> LineEdits {
        var left = self
        for (line, text) in saved.replaced where left.replaced[line] == text { left.replaced[line] = nil }
        return left
    }
}
```

In `Sources/PlainviewKit/LineFile.swift`, add to `LineList` after `init(file:)`:

```swift
    /// A complete list from line starts already known, such as those `LineFileWriter` returns.
    public init(file: LineFile, starts: ContiguousArray<UInt32>) {
        precondition(starts.first.map { Int($0) == file.bodyStart } ?? false, "Line starts must begin at the body.")
        self.file = file
        self.starts = starts
        scanned = file.data.count
    }
```

In `Sources/PlainviewKit/ExpandedRecords.swift`, add next to `joined(_:)`:

```swift
    /// The line an expanded record is saved as: its original line if unchanged; otherwise `collapse(text)`,
    /// or its lines joined with single spaces if that throws, so nothing typed is lost.
    public static func savedLine(text: String, original: String, isChanged: Bool,
                                 collapse: (String) throws -> String) -> String {
        guard isChanged else { return original }
        return (try? collapse(text)) ?? joined(text)
    }
```

and use it where `ExpandedRecords` builds a record's saved line today (the line `let line = record.isChanged ? ((try? collapse(body)) ?? Self.joined(body)) : record.original` becomes `let line = Self.savedLine(text: body, original: record.original, isChanged: record.isChanged, collapse: collapse)`).

- [ ] **Step 4: Run the tests**

Run: `swift test --filter "LineEditsTests|ExpandedRecords|LineFileTests"`
Expected: all pass.

- [ ] **Step 5: Commit**

```bash
git add Sources/PlainviewKit/LineEdits.swift Sources/PlainviewKit/LineFile.swift Sources/PlainviewKit/ExpandedRecords.swift Tests/PlainviewKitTests/LineEditsTests.swift
git commit -m "feat: add LineEdits, and lists made from known line starts"
```

---

### Task 2: `LineFileWriter`

**Files:**
- Create: `Sources/PlainviewKit/LineFileWriter.swift`
- Test: `Tests/PlainviewKitTests/LineFileWriterTests.swift`

- [ ] **Step 1: Write the failing tests**

```swift
import Foundation
import Testing
@testable import PlainviewKit

struct LineFileWriterTests {
    let folder = FileManager.default.temporaryDirectory.appending(path: "writer-\(UUID().uuidString)")

    init() throws { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }

    func lines(_ bytes: [UInt8]) throws -> LineList {
        var lines = LineList(file: try LineFile(data: Data(bytes)))
        lines.scanAll()
        return lines
    }

    /// Writes, then checks the bytes and that the returned starts match a fresh scan of the new file.
    func write(_ bytes: [UInt8], _ changes: [Int: String]) throws -> [UInt8] {
        let list = try lines(bytes)
        var edits = LineEdits()
        for (line, text) in changes { edits.replace(line: line, with: text, original: list.text(ofLine: line)) }
        let url = folder.appending(path: "\(UUID().uuidString).jsonl")
        let starts = try LineFileWriter.write(list, edits: edits, to: url)
        let written = try Data(contentsOf: url)
        var scanned = LineList(file: try LineFile(data: written))
        scanned.scanAll()
        #expect(Array(scanned.starts) == Array(starts), "starts for \(changes)")
        return Array(written)
    }

    func write(_ text: String, _ changes: [Int: String]) throws -> String {
        String(decoding: try write(Array(text.utf8), changes), as: UTF8.self)
    }

    @Test func unchangedFilesAreCopiedExactly() throws {
        #expect(try write("a\nb\r\nc", [:]) == "a\nb\r\nc")
    }

    @Test func changedLinesKeepTheirLineEnding() throws {
        #expect(try write("a\r\nb\r\nc\r\n", [1: "BB"]) == "a\r\nBB\r\nc\r\n")
        #expect(try write("a\nb\nc\n", [0: "", 2: "CCC"]) == "\nb\nCCC\n")
    }

    @Test func aLastLineWithoutABreakStaysWithoutOne() throws {
        #expect(try write("a\nb", [1: "bee"]) == "a\nbee")
    }

    @Test func theByteOrderMarkIsKept() throws {
        let bom: [UInt8] = [0xEF, 0xBB, 0xBF]
        #expect(try write(bom + Array("x\ny\n".utf8), [0: "é"]) == bom + Array("é\ny\n".utf8))
    }

    @Test func linesThatGrowOrShrinkMoveTheOthers() throws {
        let text = (0..<200).map { "{\"n\":\($0)}" }.joined(separator: "\n") + "\n"
        let out = try write(text, [3: String(repeating: "x", count: 500), 100: "", 199: "{}"])
        let rows = out.split(separator: "\n", omittingEmptySubsequences: false)
        #expect(rows[3] == Substring(String(repeating: "x", count: 500)))
        #expect(rows[100] == "")
        #expect(rows[199] == "{}")
        #expect(rows[150] == "{\"n\":150}")
    }

    @Test func invalidUTF8InUnchangedLinesIsCopied() throws {
        let bytes: [UInt8] = Array("a\n".utf8) + [0xFF, 0xFE, 0x0A] + Array("c\n".utf8)
        #expect(try write(bytes, [2: "C"]) == Array("a\n".utf8) + [0xFF, 0xFE, 0x0A] + Array("C\n".utf8))
    }

    @Test func savingOneLineOfALargeFileIsFast() throws {
        let line = Array(#"{"id":12345,"name":"Ada Lovelace","tags":["x","y"],"note":"nothing to see here"}"#.utf8) + [0x0A]
        var data = Data(capacity: line.count * 2_000_000)
        for _ in 0..<2_000_000 { data.append(contentsOf: line) }   // about 170 MB
        var list = LineList(file: try LineFile(data: data))
        list.scanAll()
        var edits = LineEdits()
        edits.replace(line: 1_000_000, with: "{}", original: list.text(ofLine: 1_000_000))
        let url = folder.appending(path: "big.jsonl")
        let start = ContinuousClock.now
        let starts = try LineFileWriter.write(list, edits: edits, to: url)
        let elapsed = ContinuousClock.now - start
        print("Wrote \(data.count) bytes in \(elapsed)")
        #expect(starts.count == list.starts.count)
        #expect(elapsed < .seconds(5))
    }
}
```

- [ ] **Step 2: Run them to see them fail**

Run: `swift test --filter LineFileWriterTests`
Expected: build failure, `cannot find 'LineFileWriter' in scope`.

- [ ] **Step 3: Write the code**

```swift
import Foundation

/// Writes a `LineList` with its `LineEdits` to a new file: the byte ranges between changed lines are copied
/// as they are, so line endings, a byte order mark and even invalid bytes survive; changed lines are written
/// as UTF-8 with the line ending they had.
public enum LineFileWriter {
    /// Writes to `url`, replacing any file there, and returns the line starts of the new file, so it needs no scan.
    /// `lines` must be complete. Throws `LineFile.Failure.tooLarge` when the result would reach 4 GB.
    public static func write(_ lines: LineList, edits: LineEdits, to url: URL) throws -> ContiguousArray<UInt32> {
        precondition(lines.isComplete, "Write a list once it has been scanned.")
        let data = lines.file.data
        FileManager.default.createFile(atPath: url.path, contents: nil)
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }

        var starts = ContiguousArray<UInt32>()
        starts.reserveCapacity(lines.starts.count)
        var written = 0   // bytes written so far
        func put(_ bytes: Data) throws {
            try handle.write(contentsOf: bytes)
            written += bytes.count
            guard written < Int(UInt32.max) else { throw LineFile.Failure.tooLarge }
        }
        /// Copies the lines in `range` unchanged, with their line endings, and records where they start.
        func copy(_ range: Range<Int>) throws {
            guard !range.isEmpty else { return }
            let from = Int(lines.starts[range.lowerBound])
            let to = range.upperBound < lines.starts.count ? Int(lines.starts[range.upperBound]) : data.count
            let delta = written - from
            for line in range { starts.append(UInt32(Int(lines.starts[line]) + delta)) }
            if to > from { try put(data.subdata(in: from..<to)) }
        }

        try put(data.subdata(in: 0..<lines.file.bodyStart))   // the byte order mark, if any
        var next = 0
        for line in edits.changedLines where line < lines.count {
            try copy(next..<line)
            starts.append(UInt32(written))
            let text = lines.byteRange(ofLine: line)
            let end = line + 1 < lines.starts.count ? Int(lines.starts[line + 1]) : data.count
            try put(Data(edits.replaced[line]!.utf8))
            if end > text.upperBound { try put(data.subdata(in: text.upperBound..<end)) }   // its line ending
            next = line + 1
        }
        // The rest, including the start of the empty line after a final line break, which the list also keeps.
        try copy(next..<lines.starts.count)
        return starts
    }
}
```

Note: `lines.starts` has one entry more than `lines.count` when the file ends with a line break (the start of the empty line after it); `copy(next..<lines.starts.count)` keeps it, and copies nothing for it because its start equals the end of the data.

- [ ] **Step 4: Run the tests**

Run: `swift test --filter LineFileWriterTests`
Expected: all 7 pass. Print the speed test's time; it must stay under 5 s in a debug build.

- [ ] **Step 5: Commit**

```bash
git add Sources/PlainviewKit/LineFileWriter.swift Tests/PlainviewKitTests/LineFileWriterTests.swift
git commit -m "feat: write a line file with its changes, copying unchanged bytes"
```

---

### Task 3: `ListRows`, `LineFile.listFormat`, and search through edits

**Files:**
- Create: `Sources/PlainviewKit/ListRows.swift`
- Modify: `Sources/PlainviewKit/LineFile.swift`, `Sources/PlainviewKit/LineSearch.swift`
- Test: `Tests/PlainviewKitTests/ListRowsTests.swift`, `LineFileTests.swift`, `LineSearchTests.swift`

- [ ] **Step 1: Write the failing tests**

`Tests/PlainviewKitTests/ListRowsTests.swift`:

```swift
import Testing
@testable import PlainviewKit

struct ListRowsTests {
    @Test func withoutExpansionsRowsAreLines() {
        let rows = ListRows()
        #expect(rows.rowCount(lineCount: 10) == 10)
        #expect(rows.place(ofRow: 4) == ListRows.Place(line: 4, offset: 0))
        #expect(rows.row(ofLine: 4) == 4)
    }

    @Test func anExpansionAddsFillerRowsAfterItsLine() {
        var rows = ListRows()
        #expect(rows.expand(line: 2, rows: 4))
        #expect(rows.rowCount(lineCount: 10) == 13)
        #expect(rows.place(ofRow: 2) == ListRows.Place(line: 2, offset: 0))
        #expect(rows.place(ofRow: 5) == ListRows.Place(line: 2, offset: 3))
        #expect(rows.place(ofRow: 6) == ListRows.Place(line: 3, offset: 0))
        #expect(rows.row(ofLine: 3) == 6)
        #expect(rows.row(ofLine: 1) == 1)
    }

    @Test func severalExpansionsAddUp() {
        var rows = ListRows()
        rows.expand(line: 8, rows: 2)
        rows.expand(line: 1, rows: 3)
        #expect(rows.expansions.map(\.line) == [1, 8])
        #expect(rows.row(ofLine: 8) == 10)
        #expect(rows.place(ofRow: 11) == ListRows.Place(line: 8, offset: 1))
        #expect(rows.place(ofRow: 12) == ListRows.Place(line: 9, offset: 0))
        rows.setRows(1, forLine: 1)
        #expect(rows.row(ofLine: 8) == 8)
        rows.collapse(line: 8)
        #expect(rows.rowCount(lineCount: 10) == 10)
    }

    @Test func atMostTenAtATime() {
        var rows = ListRows()
        for line in 0..<ListRows.limit { #expect(rows.expand(line: line * 2, rows: 1)) }
        #expect(rows.isFull)
        #expect(!rows.expand(line: 99, rows: 1))
        #expect(!rows.expand(line: 0, rows: 1))   // already expanded
    }
}
```

Add to `LineFileTests`:

```swift
    @Test func listFormatsAreFoundFromTheStartOfTheFile() throws {
        #expect(try LineFile(data: Data("{}\n[]\n".utf8)).listFormat == TextFormat(encoding: .utf8, byteOrderMark: [], lineEnding: .lf))
        #expect(try LineFile(data: Data("{}\r\n".utf8)).listFormat?.lineEnding == .crlf)
        #expect(try LineFile(data: Data([0xEF, 0xBB, 0xBF] + Array("x\n".utf8))).listFormat?.byteOrderMark == [0xEF, 0xBB, 0xBF])
        #expect(try LineFile(data: Data([0xFF, 0xFE, 0x41, 0x00, 0x0A, 0x00])).listFormat == nil)   // UTF-16
        #expect(try LineFile(data: Data([0x41, 0xE9, 0x0A])).listFormat == nil)   // Latin 1
        #expect(try LineFile(data: Data("no break".utf8)).listFormat?.lineEnding == .lf)
        #expect(try LineFile(data: Data("a\rb\r".utf8)).listFormat == nil)   // CR only
    }
```

Add to `LineSearchTests`:

```swift
    @Test func searchingReadsChangedLines() throws {
        let list = try lines("{\"n\":\"Ada\"}\n{\"n\":\"Bo\"}\n")
        var edits = LineEdits()
        edits.replace(line: 0, with: "{\"n\":\"Cy\"}", original: list.text(ofLine: 0))
        edits.replace(line: 1, with: "{\"n\":\"ada\"}", original: list.text(ofLine: 1))
        #expect(LineSearch.lines(containing: "ada", in: list, edits: edits) == [LineMatch(line: 1, range: NSRange(location: 6, length: 3))])
    }
```

- [ ] **Step 2: Run them to see them fail**

Run: `swift test --filter "ListRowsTests|listFormats|searchingReadsChangedLines"`
Expected: build failure, `cannot find 'ListRows' in scope`.

- [ ] **Step 3: Write the code**

Create `Sources/PlainviewKit/ListRows.swift`:

```swift
/// Table rows for a list of lines in which a few lines are expanded. An expanded line keeps its own row and
/// adds filler rows after it, which its record's editor covers, so every row has the same height.
public struct ListRows: Sendable, Equatable {
    public static let limit = 10

    public struct Expansion: Sendable, Equatable {
        public let line: Int
        /// Rows the expanded record covers, its own included. At least 1.
        public fileprivate(set) var rows: Int
    }

    /// Where a row is: its line, and how far into that line's expansion (0 for the line's own row).
    public struct Place: Sendable, Equatable {
        public let line: Int
        public let offset: Int
        public init(line: Int, offset: Int) { self.line = line; self.offset = offset }
    }

    /// Sorted by line.
    public private(set) var expansions: [Expansion] = []

    public init() {}

    public var isFull: Bool { expansions.count >= Self.limit }

    public func expansion(ofLine line: Int) -> Expansion? { expansions.first { $0.line == line } }

    public func rowCount(lineCount: Int) -> Int { lineCount + expansions.reduce(0) { $0 + $1.rows - 1 } }

    public func row(ofLine line: Int) -> Int {
        line + expansions.lazy.filter { $0.line < line }.reduce(0) { $0 + $1.rows - 1 }
    }

    public func place(ofRow row: Int) -> Place {
        var extra = 0   // filler rows before `row`
        for expansion in expansions {
            let start = expansion.line + extra
            if row < start { break }
            if row < start + expansion.rows { return Place(line: expansion.line, offset: row - start) }
            extra += expansion.rows - 1
        }
        return Place(line: row - extra, offset: 0)
    }

    /// False when ten lines are already expanded, or this one is.
    @discardableResult
    public mutating func expand(line: Int, rows: Int) -> Bool {
        guard !isFull, expansion(ofLine: line) == nil else { return false }
        expansions.append(Expansion(line: line, rows: max(1, rows)))
        expansions.sort { $0.line < $1.line }
        return true
    }

    public mutating func collapse(line: Int) { expansions.removeAll { $0.line == line } }

    public mutating func setRows(_ rows: Int, forLine line: Int) {
        guard let index = expansions.firstIndex(where: { $0.line == line }) else { return }
        expansions[index].rows = max(1, rows)
    }
}
```

In `Sources/PlainviewKit/LineFile.swift`, add to `LineFile`:

```swift
    /// How the file is stored, when the record list can show it: UTF-8 or ASCII, with or without a byte order mark,
    /// with LF or CRLF line endings, judged from its first megabyte. Nil otherwise, such as for UTF-16, Latin 1 or CR.
    public var listFormat: TextFormat? {
        let utf16 = data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF])
        let utf32 = data.starts(with: [0x00, 0x00, 0xFE, 0xFF])
        guard !utf16, !utf32 else { return nil }
        let end = min(data.count, bodyStart + (1 << 20))
        var sample = data.subdata(in: bodyStart..<end)
        // A character cut at the end of the sample isn't invalid: drop up to three bytes of it.
        for _ in 0..<3 where String(data: sample, encoding: .utf8) == nil && end < data.count && !sample.isEmpty {
            sample.removeLast()
        }
        guard String(data: sample, encoding: .utf8) != nil else { return nil }
        let breakAt = sample.firstIndex(of: 0x0A)
        if breakAt == nil, sample.contains(0x0D) { return nil }
        let crlf = breakAt.map { $0 > sample.startIndex && sample[$0 - 1] == 0x0D } ?? false
        return TextFormat(encoding: .utf8, byteOrderMark: bodyStart == 3 ? [0xEF, 0xBB, 0xBF] : [],
                          lineEnding: crlf ? .crlf : .lf)
    }
```

In `Sources/PlainviewKit/LineSearch.swift`, add an `edits: LineEdits = LineEdits()` parameter to `lines(containing:in:limit:isCancelled:)` (after `in lines:`). Inside the loop, walk the sorted changed lines with a cursor so unchanged lines pay nothing:

```swift
        let changed = edits.changedLines
        var nextChanged = 0
        // in the per-line loop, before the byte prefilter:
        if nextChanged < changed.count, changed[nextChanged] == line {
            nextChanged += 1
            let text = edits.replaced[line]!
            if let match = text.range(of: query, options: .caseInsensitive) {
                found.append(LineMatch(line: line, range: NSRange(match, in: text)))
                if found.count >= limit { break }
            }
            continue
        }
```

- [ ] **Step 4: Run the tests**

Run: `swift test --filter "ListRowsTests|LineFileTests|LineSearchTests"`
Expected: all pass.

- [ ] **Step 5: Commit**

```bash
git add Sources/PlainviewKit/ListRows.swift Sources/PlainviewKit/LineFile.swift Sources/PlainviewKit/LineSearch.swift Tests/PlainviewKitTests/ListRowsTests.swift Tests/PlainviewKitTests/LineFileTests.swift Tests/PlainviewKitTests/LineSearchTests.swift
git commit -m "feat: add ListRows, list formats, and search through changed lines"
```

---

### Task 4: Line mode in `Document`: reading, entering and leaving

**Files:**
- Modify: `Sources/PlainviewApp/Document.swift`
- Test: `Tests/PlainviewAppTests/LineModeTests.swift`

The document decides line mode when it reads: a file whose type's bundle has a record expander, larger than `DocumentWindowController.largeFileLimit` **bytes**, with a `listFormat`, is mapped and not decoded. (Stage 1 compared UTF-16 units of the decoded text; bytes are the same or more for UTF-8, so a few files just over the limit now get the list. That's intended.)

- [ ] **Step 1: Write the failing tests**

```swift
import AppKit
import Testing
import PlainviewKit
@testable import PlainviewApp

extension AppTests {
    @MainActor @Suite(.serialized) final class LineModeTests {
        let folder = FileManager.default.temporaryDirectory
            .appending(path: "plainview-lines-\(UUID().uuidString)").resolvingSymlinksInPath()
        static let recordCount = DocumentWindowController.largeFileLimit / 90 + 100
        private var opened: [Document] = []

        init() throws {
            _ = testController
            AppSettings.shared.disabledBundles = []
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }

        isolated deinit {
            for document in opened { document.close() }
            try? FileManager.default.removeItem(at: folder)
        }

        static func record(_ n: Int) -> String {
            "{\"id\":\(n),\"name\":\"row \(n)\",\"pad\":\"" + String(repeating: "x", count: 60) + "\"}"
        }

        static var contents: String { (0..<recordCount).map(record).joined(separator: "\n") + "\n" }

        func open(_ data: Data, name: String = "big.jsonl") throws -> Document {
            let url = folder.appending(path: name)
            try data.write(to: url)
            let document = try Document(contentsOf: url, ofType: "public.data")
            opened.append(document)
            return document
        }

        func open(_ text: String = LineModeTests.contents, name: String = "big.jsonl") throws -> Document {
            try open(Data(text.utf8), name: name)
        }

        @Test func largeJSONLIsMappedNotDecoded() throws {
            let document = try open()
            #expect(document.isLineMode)
            #expect(document.text.isEmpty)
            #expect(document.format == TextFormat(encoding: .utf8, byteOrderMark: [], lineEnding: .lf))
            var lines = try #require(document.lines)
            lines.scanAll()
            #expect(lines.count == Self.recordCount)
        }

        @Test func otherFilesAreDecodedAsBefore() throws {
            #expect(try !open("{\"a\":1}\n", name: "small.jsonl").isLineMode)
            #expect(try !open(Self.contents, name: "big.txt").isLineMode)
            var utf16 = Data([0xFF, 0xFE])
            utf16.append(Self.contents.data(using: .utf16LittleEndian)!)
            #expect(try !open(utf16, name: "wide.jsonl").isLineMode)
        }

        @Test func leavingLineModeDecodesTheFile() throws {
            let document = try open()
            try document.leaveLineMode()
            #expect(!document.isLineMode)
            #expect(document.text == Self.contents)
        }

        @Test func enteringLineModeMapsTheFile() throws {
            let document = try open(Self.contents, name: "big.txt")
            document.chooseType("jsonl")
            #expect(document.enterLineMode())
            #expect(document.isLineMode)
            #expect(document.text.isEmpty)
        }

        @Test func lineModeNeedsTheFileToHoldTheText() throws {
            let document = try open(Self.contents, name: "big.txt")
            document.chooseType("jsonl")
            document.text = "changed"
            document.textDidChange()
            #expect(!document.enterLineMode())
        }

        @Test func emptyDraftChecksDoNotDecode() throws {
            let document = try open()
            #expect(!document.isPlainviewDraft)
            #expect(document.displayName == "big.jsonl")
        }
    }
}
```

- [ ] **Step 2: Run them to see them fail**

Run: `swift test --filter LineModeTests`
Expected: build failure, `value of type 'Document' has no member 'isLineMode'`.

- [ ] **Step 3: Write the code**

In `Document.swift`, add after `format`:

```swift
    /// The file as lines, in line mode: large JSONL is mapped rather than decoded into `text`, which is then empty.
    public private(set) var lines: LineList?
    /// Changes to `lines` not yet saved.
    public private(set) var lineEdits = LineEdits()
    public var isLineMode: Bool { lines != nil }
```

Add a helper that decides line mode for a mapped file, and read files through it:

```swift
    /// The format for line mode, when the file at `url` should be read that way: its type has a record expander,
    /// it's larger than the large file limit, and its bytes are UTF-8 with LF or CRLF.
    private func lineFormat(for file: LineFile, at url: URL) -> TextFormat? {
        let registry = BundleRegistry.builtIn
        let found = if let chosenType { registry.bundle(id: chosenType) } else { registry.bundle(forExtension: url.pathExtension) }
        let bundle = found.flatMap { AppSettings.shared.disabledBundles.contains($0.info.id) ? nil : $0 }
        guard bundle?.recordExpander != nil, file.data.count > DocumentWindowController.largeFileLimit else { return nil }
        return file.listFormat
    }

    public override nonisolated func read(from url: URL, ofType typeName: String) throws {
        let file = try? LineFile(contentsOf: url)
        let format = MainActor.assumeIsolated { file.flatMap { lineFormat(for: $0, at: url) } }
        guard let file, let format else {
            MainActor.assumeIsolated { self.lines = nil; self.lineEdits = LineEdits() }
            try super.read(from: url, ofType: typeName)   // calls read(from data:)
            return
        }
        MainActor.assumeIsolated {
            self.lines = LineList(file: file)
            self.lineEdits = LineEdits()
            self.loadedText = ""
            self.format = format
            self.counts.withLock { $0.saved = $0.edits }
            self.diskText = nil
            self.onReload?()
        }
    }
```

(`BundleRegistry` is where `bundle` already looks types up; check the exact type and method names in `Document.bundle` and use the same.)

Add entering and leaving:

```swift
    /// Switches to line mode, such as after JSONL is chosen for a large file. False when the file doesn't hold
    /// the text (unsaved edits or a change on disk waiting) or can't be read as lines; nothing changes then.
    @discardableResult
    public func enterLineMode() -> Bool {
        guard !isLineMode, let url = fileURL, !hasUnautosavedChanges, problem != .changedOnDisk,
              let file = try? LineFile(contentsOf: url), let format = lineFormat(for: file, at: url) else { return false }
        lines = LineList(file: file)
        lineEdits = LineEdits()
        loadedText = ""
        self.format = format
        diskText = nil
        return true
    }

    /// Leaves line mode by decoding the file, such as after another type is chosen. The window saves first:
    /// this needs no unsaved changes.
    public func leaveLineMode() throws {
        guard let lines else { return }
        precondition(!hasUnautosavedChanges, "Save before leaving line mode.")
        let (text, format) = try TextFile.decode(lines.file.data)
        self.lines = nil
        lineEdits = LineEdits()
        loadedText = text
        self.format = format
        diskText = text
    }

    /// The window's scan of `lines` has finished: keep the complete list, which saving needs.
    func linesScanned(_ scanned: LineList) {
        guard let lines, scanned.file.data == lines.file.data, scanned.isComplete else { return }
        self.lines = scanned
    }
```

`Data ==` on two mappings of the same file compares bytes; compare identity cheaply instead if available (e.g. keep a `UUID` on `LineFile`, or compare `data.count` plus `withUnsafeBytes` base addresses). Use whichever is cheap; don't compare gigabytes.

Make `text`'s doc comment say it's empty in line mode, and check the callers that read it: `close()` and `DocumentController.replaceLaunchDraft` only do so for drafts (never in line mode), and `displayName` only for drafts.

- [ ] **Step 4: Run the tests**

Run: `swift test --filter LineModeTests`, then `swift test` (the window still builds the list from `document.text`, which is now empty for large JSONL: expect `LargeJSONLTests` failures; fix them in Task 6, and in this task only make sure everything else passes. Note the failures in the commit message).

- [ ] **Step 5: Commit**

```bash
git add Sources/PlainviewApp/Document.swift Tests/PlainviewAppTests/LineModeTests.swift
git commit -m "feat: map large JSONL files in the document instead of decoding them"
```

If you prefer not to leave failing tests between commits, do Task 6's window change in the same commit; say so in the report.

---

### Task 5: Saving in line mode

**Files:**
- Modify: `Sources/PlainviewApp/Document.swift`
- Test: `Tests/PlainviewAppTests/LineModeTests.swift`

- [ ] **Step 1: Write the failing tests**

Add to `LineModeTests` (`scanned(_:)` completes the document's list as the window will):

```swift
        func scanned(_ document: Document) {
            var lines = document.lines!
            lines.scanAll()
            document.linesScanned(lines)
        }

        func saved(_ document: Document) async {
            await withCheckedContinuation { done in document.saveNow { done.resume() } }
        }

        @Test func savingWritesOnlyTheChangedLine() async throws {
            let document = try open()
            scanned(document)
            let before = try Data(contentsOf: document.fileURL!)
            document.replaceLine(5, with: "{\"id\":5}")
            #expect(document.hasUnautosavedChanges)
            await saved(document)
            #expect(!document.hasUnautosavedChanges)
            let after = try Data(contentsOf: document.fileURL!)
            var expected = Self.contents.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
            expected[5] = "{\"id\":5}"
            #expect(String(decoding: after, as: UTF8.self) == expected.joined(separator: "\n"))
            #expect(after.count == before.count - Self.record(5).utf8.count + 8)
            // The document now maps the new file and has no changes left.
            #expect(document.lineEdits.isEmpty)
            #expect(document.lines?.text(ofLine: 5) == "{\"id\":5}")
            #expect(document.lines?.isComplete == true)
        }

        @Test func changesMadeDuringASaveAreKept() async throws {
            let document = try open()
            scanned(document)
            document.replaceLine(1, with: "{}")
            let save = Task { await saved(document) }
            document.replaceLine(2, with: "[]")   // after the snapshot
            await save.value
            #expect(document.lineEdits.changedLines == [2] || document.lineEdits.isEmpty)
            await saved(document)
            #expect(document.lines?.text(ofLine: 2) == "[]")
        }

        @Test func expandedRecordsAreSavedAsOneLine() async throws {
            let document = try open()
            scanned(document)
            document.expandedLinesSource = { [3: "{\"id\":3,\"x\":true}"] }
            document.textDidChange()   // as the window does when an expanded record is edited
            await saved(document)
            #expect(document.lines?.text(ofLine: 3) == "{\"id\":3,\"x\":true}")
        }

        @Test func undoingEveryChangeClearsEdited() throws {
            let document = try open()
            scanned(document)
            let original = document.lines!.text(ofLine: 7)
            document.replaceLine(7, with: "{}")
            #expect(document.isDocumentEdited)
            document.replaceLine(7, with: original)
            #expect(!document.hasUnautosavedChanges)
        }

        @Test func savingWaitsForTheScan() async throws {
            let document = try open()
            document.replaceLine(0, with: "{}")
            let save = Task { await saved(document) }
            try await Task.sleep(for: .milliseconds(50))
            #expect(document.hasUnautosavedChanges)
            scanned(document)
            await save.value
            #expect(!document.hasUnautosavedChanges)
        }

        @Test func aChangeOnDiskRemapsTheFile() async throws {
            let document = try open()
            scanned(document)
            try await Task.sleep(for: .milliseconds(20))
            try Data((Self.contents + "{\"new\":1}\n").utf8).write(to: document.fileURL!)
            document.checkDisk()
            #expect(document.isLineMode)
            var lines = try #require(document.lines)
            lines.scanAll()
            #expect(lines.count == Self.recordCount + 1)
        }
```

- [ ] **Step 2: Run them to see them fail**

Run: `swift test --filter LineModeTests`
Expected: build failure, `value of type 'Document' has no member 'replaceLine'`.

- [ ] **Step 3: Write the code**

In `Document.swift`:

1. The window's expanded records and line changes:

```swift
    /// The lines that expanded records would be saved as, by line, for records that were changed. Set by the window.
    var expandedLinesSource: (() -> [Int: String])?
    /// Called after a save in line mode, once `lines` is the new file. Set by the window.
    var onLinesSaved: (() -> Void)?

    /// Replaces a line in line mode, as collapsing a changed record does. Going back to the file's text undoes the change.
    func replaceLine(_ line: Int, with text: String) {
        guard let lines else { return }
        lineEdits.replace(line: line, with: text, original: lines.text(ofLine: line))
        lineEditsDidChange()
    }

    /// Sets every change at once, such as for undo.
    func setLineEdits(_ edits: LineEdits) {
        lineEdits = edits
        lineEditsDidChange()
    }

    private func lineEditsDidChange() {
        textDidChange()
        linesMayMatchDisk()
    }

    /// In line mode, with no changes and no changed expanded record, the document matches the disk again.
    func linesMayMatchDisk() {
        guard isLineMode, hasUnautosavedChanges, problem != .changedOnDisk, lineEdits.isEmpty,
              expandedLinesSource?().isEmpty ?? true else { return }
        pendingSave?.cancel()
        counts.withLock { $0.saved = $0.edits }
        updateChangeCount(.changeCleared)
    }
```

2. Saving. A snapshot is taken on the main thread when a save starts, written on a background thread, and applied when the save ends:

```swift
    /// What a save in line mode writes, taken on the main thread when the save starts.
    private struct LineSnapshot: Sendable {
        let lines: LineList
        let edits: LineEdits
    }
    private nonisolated let lineWrite = Mutex<(snapshot: LineSnapshot?, starts: ContiguousArray<UInt32>?)>((nil, nil))
    /// A save waiting for the window's scan to finish.
    private var saveAfterScan: (() -> Void)?

    public override nonisolated func canAsynchronouslyWrite(to url: URL, ofType typeName: String,
                                                            for saveOperation: NSDocument.SaveOperationType) -> Bool {
        lineWrite.withLock { $0.snapshot != nil }
    }

    public override nonisolated func write(to url: URL, ofType typeName: String) throws {
        guard let snapshot = lineWrite.withLock({ $0.snapshot }) else { return try super.write(to: url, ofType: typeName) }
        unblockUserInteraction()
        let starts = try LineFileWriter.write(snapshot.lines, edits: snapshot.edits, to: url)
        lineWrite.withLock { $0.starts = starts }
    }
```

In `save(to:ofType:for:completionHandler:)`, before calling `super.save`, take the snapshot in line mode, and apply it in the completion:

```swift
        if let lines {
            var edits = lineEdits
            for (line, text) in expandedLinesSource?() ?? [:] { edits.replace(line: line, with: text, original: lines.text(ofLine: line)) }
            counts.withLock { $0.written = $0.edits }
            lineWrite.withLock { $0 = (LineSnapshot(lines: lines, edits: edits), nil) }
        }
        // in the completion, before the existing success handling:
        let (snapshot, starts) = self.lineWrite.withLock { state in defer { state = (nil, nil) }; return state }
        if error == nil, let snapshot, let starts, let file = try? LineFile(contentsOf: url) {
            self.lines = LineList(file: file, starts: starts)
            self.lineEdits = self.lineEdits.removing(snapshot.edits)
            self.onLinesSaved?()
        }
```

`data(ofType:)` is not used for line mode saves (`write(to:ofType:)` handles them). If AppKit calls it anyway in line mode (for example to duplicate), write a snapshot with `LineFileWriter` to a temporary file and return its mapped `Data`.

3. `saveNow` in line mode waits for the scan: if `lines?.isComplete == false`, store the save in `saveAfterScan` and run it from `linesScanned(_:)`.

4. `read(from url:)` already re-maps on a change on disk (`revert` reads through it). `useDiskVersion` and `checkDisk` need no change. Clear `expandedLinesSource`'s effect on reload: the window rebuilds the list (Task 6).

- [ ] **Step 4: Run the tests**

Run: `swift test --filter LineModeTests` (expect all 12 to pass), then `swift test` (same expectation as Task 4 for `LargeJSONLTests`).

- [ ] **Step 5: Commit**

```bash
git add Sources/PlainviewApp/Document.swift Tests/PlainviewAppTests/LineModeTests.swift
git commit -m "feat: save line mode documents by writing only the changed lines"
```

---

### Task 6: The window and the list use the document's lines

**Files:**
- Modify: `Sources/PlainviewApp/DocumentWindowController.swift`, `Sources/PlainviewEditor/RecordListView.swift`
- Test: `Tests/PlainviewAppTests/LargeJSONLTests.swift`, `Tests/PlainviewEditorTests/RecordListViewTests.swift`

The list no longer takes the text, and the window no longer decides line mode from the text's length.

- [ ] **Step 1: Change the tests**

1. `RecordListViewTests.makeList`: build the list with `RecordListView(lines: LineList(file: try LineFile(data: Data(text.utf8))), grammar:font:)`. Replace `theTextIsKeptForSavingAndTheListTakesFocus` with a test that the list's `textView` is empty and `focusView === tableView`.
2. Add to `RecordListViewTests`:

```swift
    @Test func rowsShowChangedLines() async throws {
        let list = try makeList()
        #expect(await scanned(list))
        var edits = LineEdits()
        edits.replace(line: 1, with: "[3]", original: "[2, \"x\"]")
        list.edits = edits
        #expect(try row(list, 1).content.stringValue == "[3]")
        list.tableView.selectRowIndexes(IndexSet([0, 1, 2]), byExtendingSelection: false)
        #expect(list.copiedText() == "{\"a\":1}\n[3]\n")
    }

    @Test func newLinesKeepTheSelectionAndScroll() async throws {
        let list = try makeList()
        #expect(await scanned(list))
        list.select(line: 2)
        var lines = LineList(file: try LineFile(data: Data(sample.utf8)))
        lines.scanAll()
        list.replaceLines(lines, edits: LineEdits())
        #expect(list.selectedLine == 2)
        #expect(list.lines.isComplete)
    }
```

3. `LargeJSONLTests`: the list is now built from `document.lines`. Keep every existing test's intent; update setup where it relied on decoded text. Add:

```swift
        @Test func theListHoldsNoCopyOfTheText() throws {
            let (document, window) = try open()
            #expect(document.isLineMode)
            #expect(document.text.isEmpty)
            #expect(window.surface.textView.string.isEmpty)
        }

        @Test func theScannedListGoesBackToTheDocument() async throws {
            let (document, window) = try open()
            let list = try #require(window.surface as? RecordListView)
            #expect(await waitUntil { list.lines.isComplete })
            #expect(document.lines?.isComplete == true)
        }

        @Test func choosingPlainTextDecodesTheFile() throws {
            let (document, window) = try open()
            document.chooseType(Document.plainTextID)
            #expect(!document.isLineMode)
            #expect(window.surface is LargeTextView)
            #expect(window.surface.textView.string == Self.contents())
        }
```

- [ ] **Step 2: Run them to see them fail**

Run: `swift test --filter "LargeJSONLTests|RecordListViewTests"`
Expected: build failures for `RecordListView(lines:...)`, `edits`, `replaceLines`.

- [ ] **Step 3: Write the code**

`RecordListView`:

- `init(lines: LineList, grammar: Grammar?, font: NSFont)`: starts from `lines`; if it isn't complete, scans the rest in the background as now (start the scan at `lines.scanned`). `textView` is an empty, non-editable `NSTextView(usingTextLayoutManager: false)` kept only because `TextSurface` requires one.
- `public var edits = LineEdits()`: rows, copying and Find read through it. On set, drop cached rows for lines whose text changed (the union of old and new `changedLines`) and update the made rows. `copiedText` copies a run of rows as one byte slice only when no line in the run is changed; otherwise it joins the rows' texts with "\n" for that run.
- Find passes `edits` to `LineSearch.lines(containing:in:edits:...)`.
- `public func replaceLines(_ lines: LineList, edits: LineEdits)`: after a save, swaps in the new file's complete list, keeps the selection, scroll position, highlight and (Task 7) expanded records, clears the row cache and updates made rows.

`DocumentWindowController`:

- The kind of surface: `source.isLineMode ? .list : (length > largeFileLimit ? .simplified : .editor)`. Remove the length-based list decision, `canUseList`'s use for choosing, and building the list from text.
- `makeSurface` for `.list`: `RecordListView(lines: source.lines!, grammar: source.bundle?.grammar, font: font)`.
- `connectSurface` for the list: `list.onScanned` also calls `source.linesScanned($0)`. Don't set `source.textSource`/`textPrefixSource` for the list (they'd return the empty hidden text). Set `source.onLinesSaved = { [weak self] in self?.linesSaved() }`, where `linesSaved()` calls `list.replaceLines(source.lines!, edits: source.lineEdits)`.
- Type changes (`applyType`):
  - list → a type without a record expander: if `source.hasUnautosavedChanges`, save first (as `saveForList` does today, the other way round) and continue when the save ends; then `try source.leaveLineMode()` and `replaceSurface(text: source.text)`. If leaving fails (the file isn't text Plainview can write back), show the error as a notice and stay in the list.
  - simplified → JSONL: the existing save-then-switch path ends with `source.enterLineMode()`; on `true`, `replaceSurface(text: "")`; on `false`, remember the file as unmappable, as now.
- `reload()` in line mode rebuilds the list from `source.lines`.
- `refreshStatus`, `surfaceKind(ignoringEdits:)` and the other places that read `surface.textView.string.utf16.count` for the list must use the document instead.
- `isWaitingForList` and the type picker keep working as in stage 1.

- [ ] **Step 4: Run the tests**

Run: `swift test --filter "LargeJSONLTests|RecordListViewTests|LineModeTests"`, then `swift test`. Everything must pass.

- [ ] **Step 5: Commit**

```bash
git add Sources/PlainviewApp/DocumentWindowController.swift Sources/PlainviewEditor/RecordListView.swift Tests/PlainviewAppTests/LargeJSONLTests.swift Tests/PlainviewEditorTests/RecordListViewTests.swift
git commit -m "feat: build the record list from the document's lines, with no copy of the text"
```

---

### Task 7: Expanded records in the list

**Files:**
- Create: `Sources/PlainviewEditor/ExpandedRecordView.swift`
- Modify: `Sources/PlainviewEditor/RecordListView.swift`
- Test: `Tests/PlainviewEditorTests/ExpandedRecordTests.swift`

The list expands and collapses; the window (Task 8) adds undo and saving. Each expanded record is an `ExpandedRecordView` holding an `EditorView` with the JSON grammar, laid over the table from the record's own row across its filler rows (`ListRows`). The record's own row shows its line number and ▾; filler rows show nothing.

- [ ] **Step 1: Write the failing tests**

```swift
import AppKit
import Testing
import JSONBundle
import PlainviewKit
@testable import PlainviewEditor

@MainActor @Suite(.serialized) final class ExpandedRecordTests {
    let sample = "{\"a\":1,\"b\":[1,2]}\n[2]\n\n{bad}\n{\"c\":3}\n"
    private var made: [RecordListView] = []
    private var windows: [NSWindow] = []

    isolated deinit {
        for list in made { list.close() }
        for window in windows { window.close() }
    }

    func makeList(_ text: String? = nil) async throws -> RecordListView {
        var lines = LineList(file: try LineFile(data: Data((text ?? sample).utf8)))
        lines.scanAll()
        let list = RecordListView(lines: lines, grammar: JSONLLanguage().grammar,
                                  font: .monospacedSystemFont(ofSize: 13, weight: .regular))
        list.expander = JSONLLanguage().recordExpander
        made.append(list)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 600), styleMask: [.titled, .resizable],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = list.scrollView
        window.layoutIfNeeded()
        windows.append(window)
        return list
    }

    @Test func expandingShowsTheRecordIndentedOverFillerRows() async throws {
        let list = try await makeList()
        #expect(list.expand(line: 0))
        let record = try #require(list.expandedRecord(ofLine: 0))
        #expect(record.text == "{\n  \"a\": 1,\n  \"b\": [\n    1,\n    2\n  ]\n}")
        let rows = try #require(list.rows.expansion(ofLine: 0)).rows
        #expect(rows >= 2)
        #expect(list.numberOfRows(in: list.tableView) == 5 + rows - 1)
        #expect(list.selectedLine == 0)
        #expect(record.frame.minY == list.tableView.rect(ofRow: 0).minY)
        #expect(record.frame.height == CGFloat(rows) * list.tableView.rowHeight)
        // The next line's row comes after the filler rows.
        list.select(line: 1)
        #expect(list.tableView.selectedRow == rows)
    }

    @Test func blankAndInvalidLinesDoNotExpand() async throws {
        let list = try await makeList()
        var problems: [Diagnostic] = []
        list.onProblem = { problems.append($0) }
        #expect(!list.expand(line: 2))
        #expect(!list.expand(line: 3))
        #expect(problems.first?.message.hasPrefix("Line 4:") == true)
    }

    @Test func atMostTenExpand() async throws {
        let list = try await makeList((0..<12).map { "{\"n\":\($0)}" }.joined(separator: "\n") + "\n")
        var notices: [String] = []
        list.onNotice = { notices.append($0) }
        for line in 0..<10 { #expect(list.expand(line: line)) }
        #expect(!list.expand(line: 10))
        #expect(notices == ["You can expand up to 10 records at a time. Collapse one first."])
    }

    @Test func collapsingAnUnchangedRecordChangesNothing() async throws {
        let list = try await makeList()
        var changed: [(Int, String)] = []
        list.onLineChange = { changed.append(($0, $1)) }
        list.expand(line: 0)
        #expect(list.collapse(line: 0))
        #expect(changed.isEmpty)
        #expect(list.expandedRecord(ofLine: 0) == nil)
        #expect(list.numberOfRows(in: list.tableView) == 5)
    }

    @Test func collapsingAChangedRecordGivesCompactJSON() async throws {
        let list = try await makeList()
        var changed: [(Int, String)] = []
        list.onLineChange = { changed.append(($0, $1)) }
        list.expand(line: 1)
        list.expandedRecord(ofLine: 1)!.text = "[\n  2,\n  3\n]"
        #expect(list.collapse(line: 1))
        #expect(changed.map(\.0) == [1])
        #expect(changed.first?.1 == "[2,3]")
    }

    @Test func anInvalidRecordStaysExpanded() async throws {
        let list = try await makeList()
        var problems: [Diagnostic] = []
        list.onProblem = { problems.append($0) }
        list.expand(line: 1)
        list.expandedRecord(ofLine: 1)!.text = "[2,"
        #expect(!list.collapse(line: 1))
        #expect(list.expandedRecord(ofLine: 1) != nil)
        #expect(!problems.isEmpty)
    }

    @Test func changedRecordsGiveTheirSavedLines() async throws {
        let list = try await makeList()
        list.expand(line: 0)
        list.expand(line: 1)
        list.expandedRecord(ofLine: 1)!.text = "[2,"   // invalid: saved joined
        #expect(list.expandedSavedLines() == [1: "[2,"])
        #expect(list.hasChangedRecords)
    }

    @Test func theRowGrowsWithItsTextUpToTwoThirdsOfTheWindow() async throws {
        let list = try await makeList()
        list.expand(line: 1)
        let before = list.rows.expansion(ofLine: 1)!.rows
        list.expandedRecord(ofLine: 1)!.text = "[\n" + (0..<200).map { "  \($0)," }.joined(separator: "\n") + "\n  0\n]"
        let after = list.rows.expansion(ofLine: 1)!.rows
        #expect(after > before)
        #expect(CGFloat(after) * list.tableView.rowHeight <= list.scrollView.contentSize.height * 2 / 3 + list.tableView.rowHeight)
    }

    @Test func keysExpandAndCollapse() async throws {
        let list = try await makeList()
        list.select(line: 0)
        list.tableView.handle(key: .return)
        #expect(list.expandedRecord(ofLine: 0) != nil)
        list.tableView.handle(key: .left)
        #expect(list.expandedRecord(ofLine: 0) == nil)
        list.tableView.handle(key: .right)
        #expect(list.expandedRecord(ofLine: 0) != nil)
    }

    @Test func theRowsButtonIsNamedForVoiceOver() async throws {
        let list = try await makeList()
        let row = try #require(list.tableView(list.tableView, viewFor: list.tableView.tableColumns.first, row: 0) as? RecordRow)
        #expect(row.toggle.accessibilityLabel() == "Expand record on line 1")
        list.expand(line: 0)
        let expanded = try #require(list.tableView(list.tableView, viewFor: list.tableView.tableColumns.first, row: 0) as? RecordRow)
        #expect(expanded.toggle.accessibilityLabel() == "Collapse record on line 1")
    }

    @Test func typingHasItsOwnUndo() async throws {
        let list = try await makeList()
        list.expand(line: 1)
        let record = list.expandedRecord(ofLine: 1)!
        #expect(record.undoManager !== list.tableView.undoManager)
        #expect(record.editor.textView.delegate === record)
    }
}
```

- [ ] **Step 2: Run them to see them fail**

Run: `swift test --filter ExpandedRecordTests`
Expected: build failure, `value of type 'RecordListView' has no member 'expand'`.

- [ ] **Step 3: Write the code**

Create `Sources/PlainviewEditor/ExpandedRecordView.swift`:

```swift
import AppKit
import PlainviewKit

/// One expanded record in the record list: an editor for its indented JSON, with its own undo for typing.
@MainActor
public final class ExpandedRecordView: NSView, NSTextViewDelegate {
    public let line: Int
    /// The line as it was in the file (or its change) when it was expanded.
    public let original: String
    public let editor: EditorView
    public private(set) var isChanged = false
    private let ownUndo = UndoManager()
    var onTextChange: (() -> Void)?
    /// Escape in the record.
    var onEscape: (() -> Void)?

    init(line: Int, original: String, text: String, grammar: Grammar?, font: NSFont) {
        self.line = line
        self.original = original
        editor = EditorView(text: text, grammar: grammar)
        super.init(frame: .zero)
        editor.textView.font = font
        editor.textView.delegate = self
        editor.scrollView.frame = bounds
        editor.scrollView.autoresizingMask = [.width, .height]
        addSubview(editor.scrollView)
        wantsLayer = true
        layer?.borderColor = NSColor.separatorColor.cgColor
        layer?.borderWidth = 1
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not supported") }

    public var text: String {
        get { editor.textView.string }
        set {
            editor.textView.string = newValue
            textDidChange(Notification(name: NSText.didChangeNotification))
        }
    }

    public override var undoManager: UndoManager? { ownUndo }

    /// The height the text needs, in points.
    var contentHeight: CGFloat {
        let textView = editor.textView
        if let layoutManager = textView.textLayoutManager {
            layoutManager.ensureLayout(for: layoutManager.documentRange)
            return layoutManager.usageBoundsForTextContainer.height + textView.textContainerInset.height * 2
        }
        return textView.intrinsicContentSize.height
    }

    public func undoManager(for view: NSTextView) -> UndoManager? { ownUndo }

    public func textDidChange(_ notification: Notification) {
        isChanged = true
        onTextChange?()
    }

    public func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard selector == #selector(NSResponder.cancelOperation(_:)) else { return false }
        onEscape?()
        return true
    }
}
```

In `RecordListView.swift`:

- Properties: `public var expander: (any RecordExpander)?`, `public var options: () -> FormatOptions = { FormatOptions() }`, `public private(set) var rows = ListRows()`, `private var records: [Int: ExpandedRecordView] = [:]`, `public var onProblem: ((Diagnostic) -> Void)?`, `public var onNotice: ((String) -> Void)?`, `public var onLineChange: ((Int, String) -> Void)?` (a collapse produced a changed line), `public var onRecordsChange: (() -> Void)?` (expanded, collapsed or typed in an expanded record), `static let limitNotice = "You can expand up to 10 records at a time. Collapse one first."`.
- `numberOfRows` is `rows.rowCount(lineCount: lines.count)`. Everything that maps rows and lines goes through `rows.place(ofRow:)` and `rows.row(ofLine:)`: `selectedLine`, `select(line:)`, the cell for a row (filler rows get an empty `RecordRow` with no number, dot or toggle), problems, the Find highlight and `reveal`, copying (unique lines in order), and the pending Go to Line line. Selecting a filler row selects its record's row (`tableView(_:selectionIndexesForProposedSelection:)`).
- `public func expand(line: Int) -> Bool`: false for an expanded line, a blank line (no notice), when `rows.isFull` (call `onNotice(limitNotice)`), or when `expander.expand(text, options: options())` throws (call `onProblem` with the message prefixed "Line N: " and the range in the line). Otherwise make an `ExpandedRecordView` with `original` = the line's current text (through `edits`), add it as a subview of `tableView`, `rows.expand(line:rows:)` with the height from `contentHeight` (Step "rows for a record" below), insert the filler rows with `tableView.insertRows(at:withAnimation: [])` after the line's row, lay out records, select the line, and call `onRecordsChange`.
- Rows for a record: `max(1, min(Int(ceil(contentHeight / tableView.rowHeight)), maxRows))`, where `maxRows = max(3, Int(scrollView.contentSize.height * 2 / 3 / tableView.rowHeight))`. When a record's text changes, recompute; if the count changes, `rows.setRows`, insert or remove filler rows at the end of its rows, and lay out.
- Laying out records: each record's frame is from the text start (`RecordRow.textStart(gutter:)`, the same x the rows' text starts at) to the table's right edge, and from `tableView.rect(ofRow: row).minY` for `rows.expansion.rows` rows. Do it after row changes, in `RecordTable.layout()` and when the gutter or font changes.
- `public func collapse(line: Int) -> Bool`: an unchanged record just goes; a changed one becomes `expander.collapse(text)`; if that throws, call `onProblem` with the error (named "Line N: …") and return false, leaving it expanded. On success, remove the view and the filler rows, then if the line's text differs from `original`, call `onLineChange(line, newText)`. Call `onRecordsChange`.
- `public func restore(line: Int, original: String, text: String, isChanged: Bool)` for undo in Task 8: expands with exactly this text and state, without the expander.
- `public func expandedRecord(ofLine:) -> ExpandedRecordView?`, `public var hasChangedRecords: Bool`, and `public func expandedSavedLines() -> [Int: String]`: for changed records, `ExpandedRecords.savedLine(text:original:isChanged:collapse:)` with the expander's `collapse`.
- Expanded records' problems: on each text change, `expander.validate(text)` goes to `record.editor.controller.diagnostics`, and the first one (prefixed "Line N: ") to `problems[line]` so the row's dot follows it.
- Escape in a record: collapse it; if it collapsed, make the table first responder with the line selected; if not, the record keeps focus.
- `RecordRow` gets a `toggle` button at the dot's right (chevron.right / chevron.down, borderless, small) with accessibility labels "Expand record on line N" / "Collapse record on line N", hidden on blank lines and filler rows. Its action calls the list (through a closure set in the cell) to expand or collapse that line.
- `RecordTable` handles keys: Return and → expand the selected line, ← collapses it, Tab moves focus into the selected line's expanded record. Factor the key handling into `func handle(key: ListKey) -> Bool` (an enum of return, left, right, tab) that `keyDown(with:)` calls, so tests can call it directly.
- Find also searches expanded records: after `LineSearch` returns, replace matches on expanded lines by searching each record's text; revealing such a match selects its range in the record's text view and scrolls it into view.
- `replaceLines(_:edits:)` keeps expanded records (their `line` numbers don't change in this stage).
- `close()` also removes the records' views.

- [ ] **Step 4: Run the tests**

Run: `swift test --filter "ExpandedRecordTests|RecordListViewTests"`, then `swift test`.

- [ ] **Step 5: Commit**

```bash
git add Sources/PlainviewEditor/ExpandedRecordView.swift Sources/PlainviewEditor/RecordListView.swift Tests/PlainviewEditorTests/ExpandedRecordTests.swift
git commit -m "feat: expand records in place in the record list"
```

---

### Task 8: Undo, saving and menus for expanded records in the window

**Files:**
- Modify: `Sources/PlainviewApp/DocumentWindowController.swift`, `Sources/PlainviewApp/MainMenu.swift`, `README.md`
- Test: `Tests/PlainviewAppTests/LargeJSONLTests.swift`

- [ ] **Step 1: Write the failing tests**

Add to `LargeJSONLTests` (use the suite's helpers; `list(_:)` waits for the scan and returns the list):

```swift
        func list(_ window: DocumentWindowController) async throws -> RecordListView {
            let list = try #require(window.surface as? RecordListView)
            #expect(await waitUntil { list.lines.isComplete })
            return list
        }

        @Test func editingARecordSavesOneLine() async throws {
            let (document, window) = try open(Self.contents(clean: true))
            let list = try await list(window)
            window.expandRecord(line: 3)
            list.expandedRecord(ofLine: 3)!.text = "{\"id\":3}"
            #expect(document.hasUnautosavedChanges)
            await withCheckedContinuation { done in document.saveNow { done.resume() } }
            let saved = try String(contentsOf: document.fileURL!, encoding: .utf8)
            #expect(saved.split(separator: "\n")[3] == "{\"id\":3}")
            #expect(saved.split(separator: "\n")[4] == Substring(Self.record(4)))
            #expect(list.expandedRecord(ofLine: 3) != nil)   // still expanded after the save
        }

        @Test func collapsingAChangedRecordChangesTheLineAndUndoes() async throws {
            let (document, window) = try open(Self.contents(clean: true))
            let list = try await list(window)
            window.expandRecord(line: 1)
            list.expandedRecord(ofLine: 1)!.text = "{\n  \"id\": 1\n}"
            window.collapseRecord(line: 1)
            #expect(document.lineEdits.replaced[1] == "{\"id\":1}")
            #expect(list.expandedRecord(ofLine: 1) == nil)
            document.undoManager?.undo()   // Collapse Record
            #expect(list.expandedRecord(ofLine: 1)?.text == "{\n  \"id\": 1\n}")
            #expect(document.lineEdits.isEmpty)
            document.undoManager?.redo()
            #expect(document.lineEdits.replaced[1] == "{\"id\":1}")
        }

        @Test func undoingAnExpandCollapsesIt() async throws {
            let (document, window) = try open(Self.contents(clean: true))
            let list = try await list(window)
            window.expandRecord(line: 2)
            #expect(document.undoManager?.undoActionName == "Expand Record")
            document.undoManager?.undo()
            #expect(list.expandedRecord(ofLine: 2) == nil)
            #expect(!document.hasUnautosavedChanges)
        }

        @Test func expandingAloneLeavesTheDocumentUnedited() async throws {
            let (document, window) = try open(Self.contents(clean: true))
            _ = try await list(window)
            window.expandRecord(line: 0)
            window.collapseRecord(line: 0)
            #expect(!document.isDocumentEdited)
        }

        @Test func theMenusExpandAndCollapseTheSelectedRecord() async throws {
            let (_, window) = try open(Self.contents(clean: true))
            let list = try await list(window)
            list.select(line: 4)
            let expand = NSMenuItem(title: "", action: #selector(DocumentWindowController.expandRecord(_:)), keyEquivalent: "")
            let collapse = NSMenuItem(title: "", action: #selector(DocumentWindowController.collapseRecord(_:)), keyEquivalent: "")
            #expect(window.validateMenuItem(expand))
            window.expandRecord(expand)
            #expect(list.expandedRecord(ofLine: 4) != nil)
            #expect(window.validateMenuItem(collapse))
            window.collapseRecord(collapse)
            #expect(list.expandedRecord(ofLine: 4) == nil)
        }

        @Test func collapseAllCollapsesValidRecords() async throws {
            let (_, window) = try open(Self.contents(clean: true))
            let list = try await list(window)
            window.expandRecord(line: 0)
            window.expandRecord(line: 1)
            list.expandedRecord(ofLine: 1)!.text = "{"
            window.collapseAll(nil)
            #expect(list.expandedRecord(ofLine: 0) == nil)
            #expect(list.expandedRecord(ofLine: 1) != nil)
        }

        @Test func aChangedLineIsCheckedAgain() async throws {
            let (_, window) = try open()   // lines 3 (blank) and 5 ({bad}) have problems
            let list = try await list(window)
            #expect(await waitUntil { window.status.totalProblems == 2 })
            window.expandRecord(line: 0)
            list.expandedRecord(ofLine: 0)!.text = "{\"ok\":true}"
            window.collapseRecord(line: 0)
            #expect(list.problems[0] == nil)
            #expect(window.status.totalProblems == 2)
        }
```

- [ ] **Step 2: Run them to see them fail**

Run: `swift test --filter LargeJSONLTests`
Expected: build failure, `value of type 'DocumentWindowController' has no member 'expandRecord(line:)'`.

- [ ] **Step 3: Write the code**

In `DocumentWindowController.swift`:

1. Connecting the list (in `connectSurface`): `list.expander = typeBundle?.recordExpander`, `list.options = { [weak self] in self?.settings.formatOptions ?? FormatOptions() }` (use whatever the editor's record expanding passes today), `list.edits = source.lineEdits`, `list.onProblem` and `list.onNotice` as the editor's record editor has them, `list.onLineChange = { [weak self] line, text in self?.lineChanged(line, to: text) }`, `list.onRecordsChange = { [weak self] in self?.source.textDidChange(); self?.source.linesMayMatchDisk() }` — but only when a record's text changed (expanding and collapsing an unchanged record must not mark the document edited: call `textDidChange` only from typing, and `linesMayMatchDisk` after every change). Set `source.expandedLinesSource = { [weak list] in list?.expandedSavedLines() ?? [:] }`.
2. Undoable operations, all on `source.undoManager`:

```swift
    /// Expands a record in the list, as one undo step that collapses it again.
    func expandRecord(line: Int) {
        guard let list = surface as? RecordListView, list.expand(line: line) else { return }
        source.undoManager?.registerUndo(withTarget: self) { $0.collapseRecord(line: line) }
        source.undoManager?.setActionName("Expand Record")
    }

    /// Collapses a record in the list. Its undo restores the record as it was, and the line's earlier change.
    func collapseRecord(line: Int) {
        guard let list = surface as? RecordListView, let record = list.expandedRecord(ofLine: line) else { return }
        let state = (original: record.original, text: record.text, isChanged: record.isChanged)
        let editsBefore = source.lineEdits
        guard list.collapse(line: line) else { return }   // invalid: it stays, and its problem shows
        source.undoManager?.registerUndo(withTarget: self) { window in
            window.source.setLineEdits(editsBefore)
            (window.surface as? RecordListView)?.edits = editsBefore
            (window.surface as? RecordListView)?.restore(line: line, original: state.original, text: state.text,
                                                         isChanged: state.isChanged)
            window.source.undoManager?.registerUndo(withTarget: window) { $0.collapseRecord(line: line) }
        }
        source.undoManager?.setActionName("Collapse Record")
    }

    /// A collapse changed a line: the document keeps the change, and the line is checked again.
    private func lineChanged(_ line: Int, to text: String) {
        source.replaceLine(line, with: text)
        (surface as? RecordListView)?.edits = source.lineEdits
        recheck(line: line, text: text)
    }
```

   `recheck(line:text:)` validates the one line with the expander, replaces that line's entries in `lineProblems` and the list's `problems`, adjusts `status.totalProblems` by the difference, and refreshes the status.
3. Menu actions: `@objc func expandRecord(_ sender: Any?)` and `@objc func collapseRecord(_ sender: Any?)` already exist for the editor (View > Expand Record / Collapse Record); for the list they act on `list.selectedLine`. `collapseAll(_:)` for the list collapses every expanded record that can, as one undo step ("Collapse All") that restores them all, and shows the first invalid one's problem. Enable these in `isAvailable(_:)` for the list when they'd do something. Format, Expand All, Sort Keys and the bundle's commands stay disabled for the list (stage 3).
4. `linesSaved()` (Task 6) also passes the new `source.lineEdits` to the list.
5. On reload or a change of surface, the list's expanded records go with it; undo was already cleared there.

In `README.md`, replace the sentence saying the list is read-only with one that says records can be expanded (click ▸, Return or →), edited, and collapsed (▾, ← or Escape), up to 10 at a time, and that saving writes only the changed lines. Keep the note that the list needs UTF-8 with LF or CRLF line endings.

- [ ] **Step 4: Run the tests**

Run: `swift test --filter "LargeJSONLTests|LineModeTests|ExpandedRecordTests"`, then `swift test` twice.

- [ ] **Step 5: Commit**

```bash
git add Sources/PlainviewApp/DocumentWindowController.swift Sources/PlainviewApp/MainMenu.swift README.md Tests/PlainviewAppTests/LargeJSONLTests.swift
git commit -m "feat: undo, save and menus for expanded records in large JSONL files"
```

---

### Task 9: Checks by hand and results

**Files:**
- Create: `docs/superpowers/results/large-jsonl-stage2.md`

- [ ] **Step 1: Build the app and make a test file**

```bash
scripts/build-app.sh
S=/private/tmp/large-jsonl-stage2; rm -rf "$S"; mkdir -p "$S/drafts"
for i in 1 2 3 4; do cat build/jsonl/large.jsonl; done > "$S/big.jsonl"   # about 19 MB
printf '\n{bad}\n' >> "$S/big.jsonl"
cp "$S/big.jsonl" "$S/before.jsonl"
build/Plainview.app/Contents/MacOS/Plainview -DraftsFolder "$S/drafts" "$S/big.jsonl"
```

- [ ] **Step 2: Check, and note each result**

1. ▸ on line 2 expands it as indented JSON over a few rows; the next line follows after them; the line numbers stay right.
2. Typing in the record; ⌘Z undoes the typing while the record has focus.
3. Escape collapses it to compact JSON; ⌘Z (in the list) brings the expanded record back.
4. Wait two seconds, then `cmp -l "$S/before.jsonl" "$S/big.jsonl" | head`: only line 2's bytes differ (and the bytes after it shifted). `diff <(sed -n 3,200000p "$S/before.jsonl") <(sed -n 3,200000p "$S/big.jsonl")` prints nothing.
5. An invalid edit stays expanded with its error; the file saves it joined on one line, and the row's dot is red.
6. Ten records expanded; the 11th shows the notice.
7. Find matches text inside an expanded record and selects it there.
8. The title bar shows Edited after a change, and not after only expanding and collapsing.
9. Choosing Plain Text with a record expanded and changed: it saves, then shows the simplified view with the change.
10. Memory: Activity Monitor shows Plainview using far less than the file size times three (stage 1 kept the text twice).
11. VoiceOver reads ▸ as "Expand record on line N". Light and dark mode.

- [ ] **Step 3: Write the results**

Write `docs/superpowers/results/large-jsonl-stage2.md` with the date, the branch, the test count, each check and its result, anything not tested, the undo decision (typing has its own undo while a record has focus), and a "Decision" section asking the user whether to merge.

- [ ] **Step 4: Commit**

```bash
git add docs/superpowers/results/large-jsonl-stage2.md
git commit -m "docs: record large JSONL stage 2 check results"
```

Do not merge into `main` until the user says so.
