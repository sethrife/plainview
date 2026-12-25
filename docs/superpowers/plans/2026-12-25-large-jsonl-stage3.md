# Large JSONL, Stage 3: Deleting and Adding Rows, Format and Sort Keys — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** In the record list for large JSONL files, delete selected rows, add a record below the selection, and run Format and Sort Keys on the whole file, each as one undo step, without loading the file into memory.

**Architecture:** `LineEdits` stops being a dictionary of replaced lines and becomes the document's lines in order, as runs: lines of the mapped file, lines of another mapped file (the file before a save, or one Format wrote), and lines of new text. Everything that reads the document (rows, Find, the checker, the writer) reads through those runs. Deleting and adding rows edit the runs; Format writes a new file in the background and makes the document read every line from it. Undo keeps a whole `LineEdits` value made independent of the mapped file (`absolute(in:)`), so it stays right after a save replaces the file. A save that ends after the document's lines moved can't line the new file up with them, so it keeps the document reading the old file and saves again.

**Tech Stack:** Swift 6.4, SwiftPM, Swift Testing, AppKit. Build and test with `swift build` and `swift test` from `/Users/srife/Projects/Plainview`.

**Design:** `docs/superpowers/specs/2026-12-24-large-jsonl-design.md`, section 3 ("Rows as a whole", "Undo", "Format and Sort Keys") and section 4 ("Undo for Format and Sort Keys"). Stage 1 and 2 plans: `docs/superpowers/plans/2026-12-24-large-jsonl-stage1.md`, `…-stage2.md`.

---

## Background every task needs

- **Line mode.** A JSONL file over 5 MB opens in line mode: `Document.lines` (`LineList`) maps a private clone of the file and lists where each line starts; `Document.lineEdits` (`LineEdits`) holds the changes. The window shows a `RecordListView` (an `NSTableView`, one row per line). Up to 10 rows can be expanded into an `ExpandedRecordView` editor laid over filler rows (`ListRows`).
- **Document lines vs file lines.** Until now they were the same number. From Task 1 on, "line" means the document's line as it is now; "file line" or "base line" means a line of the mapped file (`Document.lines`). Only `LineEdits` maps between them.
- **Scanning.** `LineList` may still be scanning when edits start (`isComplete == false`); `count` grows. Replacing a line works before the scan ends. Deleting rows, adding rows, Format and Sort Keys need a complete scan: the window turns them off until then.
- **Saving.** `Document.save(to:…)` takes a `LineSnapshot` (the complete `lines`, the edits to write, the edit count), writes off the main thread with `LineFileWriter.write(_:edits:to:)`, then `linesSaved(_:output:writtenDate:at:)` maps the new file and keeps the changes made during the save.
- **Undo.** The document's `undoManager` holds the window's undo steps (expand, collapse; now delete, add, Format). Typing inside an expanded record has the record's own undo manager. Undo steps must not hold values relative to the mapped file: a save replaces it.
- **Problems.** The window checks every line in the background with `LineChecker` (`checkLines`), keeps `lineProblems: [LineProblem]` in line order (at most 1,000 errors and 1,000 warnings kept, all counted), and shows them in the list (`list.problems: [Int: Diagnostic]`) and the status bar. Messages start "Line N: ".
- **Tests.** Model tests in `Tests/PlainviewKitTests`, list tests in `Tests/PlainviewEditorTests/RecordListViewTests.swift`, window and document tests in `Tests/PlainviewAppTests/LargeJSONLTests.swift` (helpers: `open(_:)`, `list(_:)` waits for the scan, `endEvent()` closes the undo group, `saved(_:)` waits for a save, `waitUntil(_:)`, `Self.contents(clean:)`, `Self.record(_:)`).
- **Commits.** On the branch `large-jsonl-rows`. Use the repo's configured address (never change git config). End every message with `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`. Run `swift test` before each commit; all tests must pass.

## File structure

| File | Change |
|---|---|
| `Sources/PlainviewKit/LineEdits.swift` | Rewritten: runs, document-line API, delete, insert, `absolute`/`relative`, `left(afterWriting:over:to:)`, `segments`. |
| `Sources/PlainviewKit/LineFile.swift` | `LineList: Equatable`, `ending(ofLine:)`, `defaultEnding`, `endsWithBreak`. |
| `Sources/PlainviewKit/LineFileWriter.swift` | Writes segments: copies runs of any list, line endings by rule. |
| `Sources/PlainviewKit/LineSearch.swift` | Searches segments. |
| `Sources/PlainviewKit/LineDocument.swift` | New: a list read through its edits. |
| `Sources/PlainviewKit/LineChecker.swift` | Checks a `LineDocument`; `LineProblem.moved(to:)`. |
| `Sources/PlainviewKit/LineMove.swift` | New: how line numbers move when lines are removed and added. |
| `Sources/PlainviewKit/ListRows.swift` | `move(_:)`. |
| `Sources/PlainviewKit/LineTransform.swift` | New: writes a document through a change to each line (Format, Sort Keys). |
| `Sources/PlainviewKit/LanguageBundle.swift` | `BundleCommand.lineChange`. |
| `Sources/JSONBundle/JSONLLanguage.swift` | Sort Keys gets a `lineChange`. |
| `Sources/PlainviewApp/Document.swift` | `setLineEdits(_:)`, layout counter, new rebase in `linesSaved`. |
| `Sources/PlainviewEditor/RecordListView.swift`, `RecordListView+Records.swift`, `ExpandedRecordView.swift` | Line count through edits, `move(_:)`, Delete key, empty records, read-only. |
| `Sources/PlainviewApp/DocumentWindowController.swift` | `changeLines`, Delete, Add Record Below, Format and Sort Keys in the list. |
| `Sources/PlainviewApp/MainMenu.swift`, `CommandPalette.swift`, `StatusViews.swift` | Menu items, commands for the list, progress. |

---

### Task 1: `LineEdits` as runs

The model change everything else builds on. Behaviour stays as it is for replaced lines; the new operations (delete, insert, absolute, relative) are tested here and used from Task 4 on.

**Files:**
- Modify: `Sources/PlainviewKit/LineEdits.swift` (rewrite)
- Modify: `Sources/PlainviewKit/LineFile.swift` (add `Equatable` and three helpers at the end of `LineList`)
- Modify: `Sources/PlainviewApp/Document.swift` (`replaceLine`, `isLastLineWithoutBreak`, `linesPrefix`, `linesSaved`)
- Modify: `Sources/PlainviewEditor/RecordListView.swift` (`edits` didSet, `rowText`, `copiedText`)
- Modify: `Sources/PlainviewKit/LineFileWriter.swift`, `Sources/PlainviewKit/LineSearch.swift` (`replaced[x]` → `replacement(ofLine: x)`)
- Test: `Tests/PlainviewKitTests/LineEditsTests.swift`

- [ ] **Step 1: Write the failing tests**

Add to `Tests/PlainviewKitTests/LineEditsTests.swift` (inside `struct LineEditsTests`, which has `func lines(_ text: String) throws -> LineList`):

```swift
    func texts(_ edits: LineEdits, _ file: LineList) -> [String] {
        (0..<edits.count(in: file)).map { edits.text(ofLine: $0, in: file) }
    }

    @Test func deletingLinesMovesTheRestUp() throws {
        let file = try lines("a\nb\nc\nd\n")
        var edits = LineEdits()
        edits.delete(1..<3)
        #expect(texts(edits, file) == ["a", "d"])
        #expect(edits.baseLine(ofLine: 1) == 3)
        #expect(edits.line(ofBaseLine: 3) == 1)
        #expect(edits.line(ofBaseLine: 1) == nil)
        #expect(edits.changedLines.isEmpty)
        #expect(!edits.isEmpty)
    }

    @Test func addedLinesAreNewText() throws {
        let file = try lines("a\nb\n")
        var edits = LineEdits()
        edits.insert(["x", "y"], at: 1)
        #expect(texts(edits, file) == ["a", "x", "y", "b"])
        #expect(edits.changedLines == [1, 2])
        #expect(edits.baseLine(ofLine: 3) == 1)
        #expect(edits.origin(ofLine: 1) == nil)
        edits.insert(["z"], at: edits.count(in: file))
        #expect(texts(edits, file) == ["a", "x", "y", "b", "z"])
    }

    @Test func deletingWhatWasAddedLeavesNoChange() throws {
        let file = try lines("a\nb\n")
        var edits = LineEdits()
        edits.insert(["x"], at: 1)
        edits.delete(1..<2)
        #expect(edits.isEmpty)
        #expect(texts(edits, file) == ["a", "b"])
    }

    @Test func aReplacedLineAfterADeleteGoesBackToItsOwnText() throws {
        let file = try lines("a\nb\nc\n")
        var edits = LineEdits()
        edits.delete(0..<1)
        edits.replace(line: 0, with: "B", original: "b")
        #expect(texts(edits, file) == ["B", "c"])
        #expect(edits.origin(ofLine: 0) == 1)
        #expect(edits.original(ofLine: 0, in: file) == "b")
        edits.replace(line: 0, with: "b", original: "b")
        #expect(edits.changedLines.isEmpty)
        #expect(texts(edits, file) == ["b", "c"])
    }

    @Test func linesBeyondTheScanFollowTheChanges() throws {
        var file = LineList(file: try LineFile(data: Data("a\nb\nc\nd\n".utf8)))
        file.scan(next: 4)   // "a\nb\n"
        var edits = LineEdits()
        edits.replace(line: 1, with: "B", original: "b")
        #expect(edits.count(in: file) == 2)
        file.scanAll()
        #expect(texts(edits, file) == ["a", "B", "c", "d"])
    }

    @Test func anAbsoluteValueReadsTheSameAfterTheFileIsReplaced() throws {
        let old = try lines("a\nb\nc\n")
        var edits = LineEdits()
        edits.delete(0..<1)
        edits.replace(line: 1, with: "C", original: "c")
        let kept = edits.absolute(in: old)
        let new = try lines("b\nC\n")
        #expect(texts(kept.relative(to: new), new) == ["b", "C"])
        // Back on the same file it reads the same, line 0 from the file again.
        let back = kept.relative(to: old)
        #expect(texts(back, old) == ["b", "C"])
        #expect(back.baseLine(ofLine: 0) == 1 && back.changedLines == [1])
        // With no change, it is no change again.
        #expect(LineEdits().absolute(in: old).relative(to: old).isEmpty)
    }

    @Test func allLinesCanComeFromAnotherFile() throws {
        let file = try lines("a\nb\n")
        let other = try lines("x\ny\nz\n")
        let edits = LineEdits.lines(of: other, replacing: file)
        #expect(texts(edits, file) == ["x", "y", "z"])
        #expect(edits.changedLines.isEmpty)
        #expect(edits.place(ofLine: 2, in: file)?.line == 2)
    }

    @Test func changesLeftAfterASaveLineUpWithTheNewFile() throws {
        let old = try lines("a\nb\nc\nd\n")
        var written = LineEdits()
        written.delete(0..<1)
        written.replace(line: 0, with: "B", original: "b")
        // Changed during the save: another line, and one the save wrote, back.
        var now = written
        now.replace(line: 2, with: "D", original: "d")
        now.replace(line: 0, with: "b", original: "b")
        let new = try lines("B\nc\nd\n")
        let left = now.left(afterWriting: written, over: old, to: new)
        #expect(texts(left, new) == ["b", "c", "D"])
        #expect(left.changedLines == [0, 2])
        // Nothing changed during the save leaves nothing.
        #expect(written.left(afterWriting: written, over: old, to: new).isEmpty)
    }

    @Test func segmentsCoverTheDocumentInOrder() throws {
        let file = try lines("a\nb\nc\n")
        var edits = LineEdits()
        edits.replace(line: 1, with: "B", original: "b")
        let segments = edits.segments(in: file)
        #expect(segments.count == 3)
        guard case .lines(_, let first) = segments[0], case .text("B", origin: 1?) = segments[1],
              case .lines(_, let last) = segments[2] else { Issue.record("Wrong segments"); return }
        #expect(first == 0..<1 && last == 2..<3)
        #expect(edits.segments(in: file, for: 1..<3).count == 2)
    }
```

Delete the old `removing(_:writtenFrom:)` tests in this file (search for `removing(`); `left(afterWriting:over:to:)` replaces it. Keep every other existing test: they use `replace(line:with:original:)`, `set(line:to:)`, `removeChange(line:)`, `text(ofLine:in:)`, `isChanged`, `changedLines`, `isEmpty`, which keep their meaning.

- [ ] **Step 2: Run the tests to see them fail**

Run: `swift test --filter LineEditsTests 2>&1 | grep -E "error:|✘|Test run" | head`
Expected: compile errors (`delete`, `insert`, `absolute`, … don't exist).

- [ ] **Step 3: Add the list helpers**

At the end of `Sources/PlainviewKit/LineFile.swift`, after `struct LineList`:

```swift
extension LineList: Equatable {
    /// The same mapped file, scanned as far.
    public static func == (a: LineList, b: LineList) -> Bool {
        a.file.id == b.file.id && a.starts.count == b.starts.count && a.scanned == b.scanned
    }
}

extension LineList {
    /// The bytes that end a row: `\n`, `\r\n`, or none for a last row without a break.
    public func ending(ofLine line: Int) -> Data {
        let end = line + 1 < starts.count ? Int(starts[line + 1]) : file.data.count
        return file.data[byteRange(ofLine: line).upperBound..<end]
    }

    /// The line ending new lines get: `\r\n` when the first row ends so, otherwise `\n`.
    public var defaultEnding: Data {
        count > 0 && ending(ofLine: 0).count == 2 ? Data("\r\n".utf8) : Data("\n".utf8)
    }

    /// Whether the file ends with a line break, for a complete list.
    public var endsWithBreak: Bool { starts.count > 1 && Int(starts[starts.count - 1]) == file.data.count }
}
```

- [ ] **Step 4: Rewrite `LineEdits`**

Replace the whole of `Sources/PlainviewKit/LineEdits.swift` with:

```swift
import Foundation

/// Changes to a `LineList`, the document's file: lines replaced, deleted and added. Kept as the document's lines in
/// order, in runs: lines of the file, lines of another file, and lines of new text. A value type, so undo can keep it.
///
/// "Line" here is the document's line as it is now; "file line" or "base line" is a line of the list passed in.
/// After the runs, the document goes on with the file's lines from `tail` to its end, so it grows while the file is
/// still being scanned. Deleting and adding lines at the end should wait for the scan: lines found later would follow.
public struct LineEdits: Sendable, Equatable {
    public enum Run: Sendable, Equatable {
        /// Lines of the document's file, read from whichever list of it is passed in.
        case base(Range<Int>)
        /// Lines of another file, from a complete list: the file before a save, or one Format wrote.
        case list(LineList, Range<Int>)
        /// One line of new text, without a line ending. `origin` is the file line it replaced, if any.
        case text(String, origin: Int?)

        var count: Int {
            switch self {
            case .base(let range), .list(_, let range): range.count
            case .text: 1
            }
        }
    }

    /// A stretch of the document as something to read: lines of a list, or one line of new text.
    public enum Segment: Sendable {
        case lines(LineList, Range<Int>)
        case text(String, origin: Int?)
    }

    /// The document's lines before the tail.
    public private(set) var runs: [Run] = []
    /// After `runs`, the document goes on with the file's lines from this one to its end.
    public private(set) var tail = 0
    /// The line each run starts at, and last, the number of lines in runs.
    private var starts: [Int] = [0]

    public init() {}

    /// No change: the document is the file's lines.
    public var isEmpty: Bool { runs.isEmpty && tail == 0 }

    private var runLines: Int { starts[starts.count - 1] }

    /// The document's number of lines, reading the file's from `lines`.
    public func count(in lines: LineList) -> Int { runLines + max(0, lines.count - tail) }

    // MARK: Reading

    /// The run holding `line` and how far into it, or nil for a line of the tail.
    private func run(at line: Int) -> (index: Int, offset: Int)? {
        guard line < runLines else { return nil }
        var low = 0, high = runs.count - 1
        while low < high {
            let middle = (low + high + 1) / 2
            if starts[middle] <= line { low = middle } else { high = middle - 1 }
        }
        return (low, line - starts[low])
    }

    /// The file line a line reads, or nil for new text and lines of another file.
    public func baseLine(ofLine line: Int) -> Int? {
        precondition(line >= 0, "Lines start at 0.")
        guard let (index, offset) = run(at: line) else { return tail + line - runLines }
        if case .base(let range) = runs[index] { return range.lowerBound + offset }
        return nil
    }

    /// The file line a line reads or replaced, if any.
    public func origin(ofLine line: Int) -> Int? {
        precondition(line >= 0, "Lines start at 0.")
        guard let (index, offset) = run(at: line) else { return tail + line - runLines }
        switch runs[index] {
        case .base(let range): return range.lowerBound + offset
        case .text(_, let origin): return origin
        case .list: return nil
        }
    }

    /// The text of the file line a line reads or replaced, which typing back undoes the change; nil when there is none.
    public func original(ofLine line: Int, in lines: LineList) -> String? {
        origin(ofLine: line).map { lines.text(ofLine: $0) }
    }

    /// Where a file line is now, or nil when it was deleted or replaced.
    public func line(ofBaseLine base: Int) -> Int? {
        if base >= tail { return runLines + base - tail }
        for (index, run) in runs.enumerated() {
            if case .base(let range) = run, range.contains(base) { return starts[index] + base - range.lowerBound }
        }
        return nil
    }

    /// The text of a line that is new text, or nil for a line read from a file.
    public func replacement(ofLine line: Int) -> String? {
        guard let (index, _) = run(at: line), case .text(let text, _) = runs[index] else { return nil }
        return text
    }

    public func isChanged(_ line: Int) -> Bool { replacement(ofLine: line) != nil }

    /// The lines of new text, in order.
    public var changedLines: [Int] {
        runs.indices.compactMap { index in
            if case .text = runs[index] { return starts[index] }
            return nil
        }
    }

    /// Where a line read from a file comes from: the list, `lines` or another, and the line there. Nil for new text.
    public func place(ofLine line: Int, in lines: LineList) -> (list: LineList, line: Int)? {
        guard let (index, offset) = run(at: line) else { return (lines, tail + line - runLines) }
        switch runs[index] {
        case .base(let range): return (lines, range.lowerBound + offset)
        case .list(let other, let range): return (other, range.lowerBound + offset)
        case .text: return nil
        }
    }

    public func text(ofLine line: Int, in lines: LineList) -> String {
        if let text = replacement(ofLine: line) { return text }
        let (list, at) = place(ofLine: line, in: lines)!
        return list.text(ofLine: at)
    }

    /// The document in order, the tail included.
    public func segments(in lines: LineList) -> [Segment] {
        var result: [Segment] = runs.map { run in
            switch run {
            case .base(let range): .lines(lines, range)
            case .list(let other, let range): .lines(other, range)
            case .text(let text, let origin): .text(text, origin: origin)
            }
        }
        if tail < lines.count { result.append(.lines(lines, tail..<lines.count)) }
        return result
    }

    /// The segments of the lines in `range` only.
    public func segments(in lines: LineList, for range: Range<Int>) -> [Segment] {
        var result: [Segment] = []
        var start = 0
        for segment in segments(in: lines) {
            let count: Int
            switch segment {
            case .lines(_, let lines): count = lines.count
            case .text: count = 1
            }
            defer { start += count }
            let overlap = max(start, range.lowerBound)..<min(start + count, range.upperBound)
            guard !overlap.isEmpty else { continue }
            switch segment {
            case .lines(let list, let lines):
                let from = lines.lowerBound + overlap.lowerBound - start
                result.append(.lines(list, from..<from + overlap.count))
            case .text: result.append(segment)
            }
            if start + count >= range.upperBound { break }
        }
        return result
    }

    // MARK: Changing

    /// Replaces a line. Text equal to `original`, the text of the file line it reads or replaced
    /// (`original(ofLine:in:)`), puts that file line back.
    /// The text can't hold a line feed. It can't end in a carriage return either, which before an LF ending would join
    /// it, unless `mayEndInCR`, for a line whose ending is CRLF or that has none (`LineList.keepsCarriageReturn(ofLine:)`),
    /// such as undo putting back `x\r` from `x\r\r\n`.
    public mutating func replace(line: Int, with text: String, original: String, mayEndInCR: Bool = false) {
        precondition(line >= 0, "Lines start at 0.")
        let origin = origin(ofLine: line)
        if text == original, let origin {
            splice(line..<line + 1, with: [.base(origin..<origin + 1)])
            return
        }
        Self.checkLine(text, mayEndInCR: mayEndInCR)
        splice(line..<line + 1, with: [.text(text, origin: origin)])
    }

    /// Sets a line's text even when it equals the file's, such as the saved line of an expanded record in a save's
    /// snapshot, so it wins over the file. The text can't hold a line feed; it may end in a carriage return.
    public mutating func set(line: Int, to text: String) {
        precondition(line >= 0, "Lines start at 0.")
        Self.checkLine(text, mayEndInCR: true)
        splice(line..<line + 1, with: [.text(text, origin: origin(ofLine: line))])
    }

    /// Puts back the file line a line of new text replaced. Nothing for other lines.
    public mutating func removeChange(line: Int) {
        guard let (index, _) = run(at: line), case .text(_, let origin?) = runs[index] else { return }
        splice(line..<line + 1, with: [.base(origin..<origin + 1)])
    }

    /// Deletes lines.
    public mutating func delete(_ range: Range<Int>) {
        precondition(range.lowerBound >= 0, "Lines start at 0.")
        splice(range, with: [])
    }

    /// Adds lines of new text before `line`, which may be the line after the last.
    public mutating func insert(_ texts: [String], at line: Int) {
        precondition(line >= 0, "Lines start at 0.")
        for text in texts { Self.checkLine(text, mayEndInCR: false) }
        splice(line..<line, with: texts.map { .text($0, origin: nil) })
    }

    /// Every line of `other`, a complete list of another file, in place of every line of the document.
    public static func lines(of other: LineList, replacing lines: LineList) -> LineEdits {
        precondition(other.isComplete && lines.isComplete, "Replace every line once both files are scanned.")
        var edits = LineEdits()
        edits.splice(0..<lines.count, with: [.list(other, 0..<other.count)])
        return edits
    }

    // MARK: Undo and saving

    /// The same document with nothing read from whichever list of the file is passed in later: the file's lines,
    /// the tail's included, become lines of `lines`, which must be complete. For undo, which a save can outlive.
    public func absolute(in lines: LineList) -> LineEdits {
        precondition(lines.isComplete, "Keep changes once the file is scanned.")
        var edits = LineEdits()
        edits.runs = runs.map { run in
            switch run {
            case .base(let range): .list(lines, range)
            case .text(let text, _): .text(text, origin: nil)
            case .list: run
            }
        }
        if tail < lines.count { edits.runs.append(.list(lines, tail..<lines.count)) }
        edits.tail = lines.count
        edits.rebuildStarts()
        return edits
    }

    /// An `absolute(in:)` value as changes to `lines`: lines of `lines`' own file read from it again.
    public func relative(to lines: LineList) -> LineEdits {
        var edits = LineEdits()
        edits.runs = runs.map { run in
            if case .list(let other, let range) = run, other.file.id == lines.file.id { return .base(range) }
            return run
        }
        edits.tail = lines.count
        edits.normalize()
        return edits
    }

    /// The changes left once a save wrote `written` over `old` to the file now listed as `new`, where `self` is the
    /// document now, also over `old`. Only for a save during which no line was added or deleted: the document's lines
    /// are where the save wrote them, so line N is line N of `new`, and only lines of new text can differ from it.
    public func left(afterWriting written: LineEdits, over old: LineList, to new: LineList) -> LineEdits {
        precondition(written.count(in: old) == count(in: old), "No line may be added or deleted during the save.")
        var left = LineEdits()
        for line in Set(changedLines).union(written.changedLines).sorted() where line < new.count {
            let now = text(ofLine: line, in: old)
            if now != new.text(ofLine: line) { left.set(line: line, to: now) }
        }
        return left
    }

    // MARK: Runs

    /// Replaces `range` with `new`, taking lines of the tail into the runs first where it reaches past them.
    private mutating func splice(_ range: Range<Int>, with new: [Run]) {
        let start = cut(at: range.lowerBound)
        let end = cut(at: range.upperBound)
        runs.replaceSubrange(start..<end, with: new)
        normalize()
    }

    /// Makes `line` the start of a run, or the end of the runs, and returns that run's index.
    private mutating func cut(at line: Int) -> Int {
        if line > runLines {
            let extra = line - runLines
            runs.append(.base(tail..<tail + extra))
            tail += extra
            rebuildStarts()
        }
        guard let (index, offset) = run(at: line) else { return runs.count }
        guard offset > 0 else { return index }
        let (first, second): (Run, Run)
        switch runs[index] {
        case .base(let range):
            (first, second) = (.base(range.lowerBound..<range.lowerBound + offset), .base(range.lowerBound + offset..<range.upperBound))
        case .list(let other, let range):
            (first, second) = (.list(other, range.lowerBound..<range.lowerBound + offset),
                               .list(other, range.lowerBound + offset..<range.upperBound))
        case .text: preconditionFailure("A line of text has one line.")
        }
        runs.replaceSubrange(index...index, with: [first, second])
        rebuildStarts()
        return index + 1
    }

    /// Joins runs that follow on, drops empty ones, and gives file lines that run into the tail back to it.
    private mutating func normalize() {
        var merged: [Run] = []
        merged.reserveCapacity(runs.count)
        for run in runs where run.count > 0 {
            if let last = merged.last, let joined = Self.join(last, run) {
                merged[merged.count - 1] = joined
            } else {
                merged.append(run)
            }
        }
        while case .base(let range)? = merged.last, range.upperBound == tail {
            merged.removeLast()
            tail = range.lowerBound
        }
        runs = merged
        rebuildStarts()
    }

    private static func join(_ a: Run, _ b: Run) -> Run? {
        switch (a, b) {
        case (.base(let x), .base(let y)) where x.upperBound == y.lowerBound:
            .base(x.lowerBound..<y.upperBound)
        case (.list(let l, let x), .list(let m, let y)) where l.file.id == m.file.id && x.upperBound == y.lowerBound:
            .list(l, x.lowerBound..<y.upperBound)
        default: nil
        }
    }

    private mutating func rebuildStarts() {
        var starts = [Int]()
        starts.reserveCapacity(runs.count + 1)
        var line = 0
        for run in runs {
            starts.append(line)
            line += run.count
        }
        starts.append(line)
        self.starts = starts
    }

    private static func checkLine(_ text: String, mayEndInCR: Bool) {
        precondition(!text.utf8.contains(0x0A), "A line can't hold a line break.")
        precondition(mayEndInCR || text.utf8.last != 0x0D, "A line can't end in a carriage return.")
    }
}
```

- [ ] **Step 5: Update the callers**

`replaced` and `removing(_:writtenFrom:)` are gone. Run `swift build 2>&1 | grep error:` and fix each:

1. `Sources/PlainviewKit/LineFileWriter.swift`: `edits.replaced[line]!` → `edits.replacement(ofLine: line)!`. (Task 2 rewrites the writer; this keeps it working for replaced lines.)
2. `Sources/PlainviewKit/LineSearch.swift`: `edits.replaced[line]!` → `edits.replacement(ofLine: line)!`.
3. `Sources/PlainviewEditor/RecordListView.swift`:
   - in `edits` didSet: `oldValue.replaced[line] != edits.replaced[line]` → `oldValue.replacement(ofLine: line) != edits.replacement(ofLine: line)`;
   - in `rowText`: `edits.replaced[row]` → `edits.replacement(ofLine: row)`;
   - in `copiedText`: `edits.replaced[line]` → `edits.replacement(ofLine: line)`.
4. `Sources/PlainviewApp/Document.swift`, `linesPrefix`: replace the body after `guard let lines else { return nil }` with

```swift
        // The first lines as the document has them, about 4,096 bytes' worth.
        var prefix = ""
        var line = 0
        let count = lineEdits.count(in: lines)
        while line < count, prefix.utf8.count < 4096 {
            if line > 0 { prefix += "\n" }
            prefix += lineEdits.text(ofLine: line, in: lines)
            line += 1
        }
        return String(prefix.prefix(4096))
```

5. `Document.replaceLine(_:with:)`: replace its body with

```swift
        guard let lines = scannedLines(through: line), line < lineEdits.count(in: lines),
              !(text.isEmpty && isLastLineWithoutBreak(line, in: lines)) else { return }
        var text = text
        let keepsCR = lineEdits.origin(ofLine: line).map { lines.keepsCarriageReturn(ofLine: $0) } ?? false
        if !keepsCR { while text.utf8.last == 0x0D { text.removeLast() } }
        lineEdits.replace(line: line, with: text, original: lineEdits.original(ofLine: line, in: lines) ?? "",
                          mayEndInCR: keepsCR)
        lineEditsDidChange()
```

   and update its doc comment's last paragraph to say the carriage return is kept where the ending of the file line the line reads or replaced is CRLF or none.

6. `Document.isLastLineWithoutBreak(_:in:)` (static): make it an instance method that asks about the document's last line:

```swift
    /// Whether `line` is the document's last line and reads or replaced the file's last line, which has no line break.
    private func isLastLineWithoutBreak(_ line: Int, in lines: LineList) -> Bool {
        lines.isComplete && !lines.endsWithBreak && line == lineEdits.count(in: lines) - 1
            && lineEdits.origin(ofLine: line) == lines.count - 1
    }
```

   and change its two callers from `Self.isLastLineWithoutBreak` to `isLastLineWithoutBreak`.

7. `Document.linesSaved(_:output:writtenDate:at:)`: replace the four lines from `var left = lineEdits.removing(...)` to the last `for line in left.changedLines where line >= saved.count { … }` with

```swift
        let left = lineEdits.left(afterWriting: snapshot.lineEdits, over: snapshot.lines, to: saved)
```

   (`snapshot.edits` already holds the expanded records' saved lines, so a record saved as it is gives no change; lines past the new file's end are skipped.)

- [ ] **Step 6: Run the tests**

Run: `swift test 2>&1 | grep -E "✘|Test run with|error:" | head`
Expected: every suite passes, including all of `LineEditsTests`, `LineFileWriterTests`, `LineSearchTests`, `LineModeTests` and `LargeJSONLTests`.

- [ ] **Step 7: Commit**

```bash
git add -A Sources Tests
git commit -m "refactor: keep line changes as runs of the document's lines

Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>"
```

---

### Task 2: Writing, finding and checking through runs

The writer, Find and the checker read the document through `segments(in:)`, so deleted, added and other-file lines are written, found and checked.

**Files:**
- Modify: `Sources/PlainviewKit/LineFileWriter.swift`
- Modify: `Sources/PlainviewKit/LineSearch.swift`
- Create: `Sources/PlainviewKit/LineDocument.swift`
- Modify: `Sources/PlainviewKit/LineChecker.swift`
- Test: `Tests/PlainviewKitTests/LineFileWriterTests.swift`, `LineSearchTests.swift`, `LineCheckerTests.swift`

- [ ] **Step 1: Write the failing tests**

In `Tests/PlainviewKitTests/LineFileWriterTests.swift` (it has `func lines(_ bytes: [UInt8]) throws -> LineList`), add:

```swift
    /// Writes and reads back, checking the starts returned are the ones a scan finds.
    func written(_ list: LineList, _ edits: LineEdits) throws -> String {
        let url = FileManager.default.temporaryDirectory.appending(path: "plainview-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: url) }
        let output = try LineFileWriter.write(list, edits: edits, to: url)
        let data = try Data(contentsOf: url)
        var scanned = LineList(file: try LineFile(data: data))
        scanned.scanAll()
        #expect(output.starts == scanned.starts)
        #expect(output.size == data.count)
        return String(decoding: data, as: UTF8.self)
    }

    @Test func deletedLinesAreLeftOut() throws {
        let list = try lines(Array("a\r\nb\r\nc\r\n".utf8))
        var edits = LineEdits()
        edits.delete(1..<2)
        #expect(try written(list, edits) == "a\r\nc\r\n")
    }

    @Test func addedLinesGetTheFilesLineEnding() throws {
        let list = try lines(Array("a\r\nb\r\n".utf8))
        var edits = LineEdits()
        edits.insert(["x"], at: 1)
        #expect(try written(list, edits) == "a\r\nx\r\nb\r\n")
    }

    @Test func aLineAddedAfterALastLineWithoutABreakGetsOne() throws {
        let list = try lines(Array("a\nb".utf8))
        var edits = LineEdits()
        edits.insert(["x"], at: 2)
        #expect(try written(list, edits) == "a\nb\nx\n")
    }

    @Test func movingALastLineWithoutABreakGivesItOne() throws {
        let list = try lines(Array("a\nb".utf8))
        var edits = LineEdits()
        edits.delete(0..<1)
        edits.insert(["a"], at: 1)
        #expect(try written(list, edits) == "b\na\n")
    }

    @Test func linesOfAnotherFileAreCopied() throws {
        let list = try lines(Array("\u{FEFF}a\nb\n".utf8))
        let other = try lines(Array("x\r\ny".utf8))
        #expect(try written(list, LineEdits.lines(of: other, replacing: list)) == "\u{FEFF}x\r\ny")
    }

    @Test func deletingEveryLineLeavesTheByteOrderMark() throws {
        let list = try lines(Array("\u{FEFF}a\nb\n".utf8))
        var edits = LineEdits()
        edits.delete(0..<2)
        #expect(try written(list, edits) == "\u{FEFF}")
    }
```

In `Tests/PlainviewKitTests/LineSearchTests.swift`, add (adapt the file's own `lines` helper name if it differs):

```swift
    @Test func findsLinesWhereTheyAreNow() throws {
        var list = LineList(file: try LineFile(data: Data("apple\npear\napple pie\n".utf8)))
        list.scanAll()
        var edits = LineEdits()
        edits.delete(0..<1)
        edits.insert(["green apple"], at: 0)
        let found = LineSearch.lines(containing: "apple", in: list, edits: edits)
        #expect(found.map(\.line) == [0, 2])
    }
```

In `Tests/PlainviewKitTests/LineCheckerTests.swift`, add (the file builds checkers with a JSON-like expander; reuse its expander and `lines` helper):

```swift
    @Test func checksTheDocumentAsItIsNow() throws {
        var list = LineList(file: try LineFile(data: Data("{}\n{bad}\n{}\n".utf8)))
        list.scanAll()
        var edits = LineEdits()
        edits.delete(1..<2)
        edits.insert(["{bad"], at: 0)
        let result = checker.check(LineDocument(lines: list, edits: edits))
        #expect(result.problems.map(\.line) == [0])
        #expect(result.problems.first?.diagnostic.message.hasPrefix("Line 1: ") == true)
    }

    @Test func aProblemMovesWithItsLine() {
        let problem = LineProblem(line: 4, diagnostic: Diagnostic(range: NSRange(location: 1, length: 2), message: "Line 5: Bad"))
        let moved = problem.moved(to: 9)
        #expect(moved.line == 9 && moved.diagnostic.message == "Line 10: Bad" && moved.diagnostic.range == problem.diagnostic.range)
    }
```

(If `LineCheckerTests` names its checker differently, use that name.)

- [ ] **Step 2: Run them to see them fail**

Run: `swift test --filter "LineFileWriterTests|LineSearchTests|LineCheckerTests" 2>&1 | grep -E "error:|✘|Test run" | head`
Expected: compile errors for `LineDocument` and `moved(to:)`; writer tests fail (deleted lines are still written).

- [ ] **Step 3: Rewrite the writer's body**

In `Sources/PlainviewKit/LineFileWriter.swift`, keep `bufferSize`, `Output`, the file creation, `flush` and `put`. Replace the doc comment of `write` and everything from `var starts = …` to `return Output(…)` so the function reads:

```swift
    /// Writes the document to `url`, replacing any file there, and returns the line starts and size of the new file,
    /// as a scan would find them, so it needs no scan. `lines` must be complete. Throws `LineFile.Failure.tooLarge` when
    /// the result would reach 4 GB. A write that fails may leave part of the file at `url`: write somewhere temporary.
    ///
    /// Line endings: lines read from a file are copied with theirs, byte for byte. A changed line gets the ending of
    /// the file line it replaced. A line that ends up with none but has a line after it gets the file's ending
    /// (`LineList.defaultEnding`), and so do added lines, the last one included. A changed last line without a break
    /// keeps none, so emptying it leaves the file one line shorter: "a\nb" with line 1 emptied is written as "a\n".
    public static func write(_ lines: LineList, edits: LineEdits, to url: URL) throws -> Output {
        precondition(lines.isComplete, "Write a list once it has been scanned.")
        guard FileManager.default.createFile(atPath: url.path, contents: nil) else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: url.path])
        }
        let handle = try FileHandle(forWritingTo: url)
        var isClosed = false
        defer { if !isClosed { try? handle.close() } }   // after an error

        let ending = lines.defaultEnding
        var starts = ContiguousArray<UInt32>([UInt32(lines.file.bodyStart)])
        var written = 0
        var buffer = Data()
        buffer.reserveCapacity(bufferSize)

        func flush() throws {
            guard !buffer.isEmpty else { return }
            try handle.write(contentsOf: buffer)
            buffer.removeAll(keepingCapacity: true)
        }
        func put<Bytes: DataProtocol>(_ bytes: Bytes) throws {
            guard written + bytes.count < Int(UInt32.max) else { throw LineFile.Failure.tooLarge }
            written += bytes.count
            if bytes.count >= bufferSize {
                try flush()
                try handle.write(contentsOf: bytes)
            } else {
                if buffer.count + bytes.count > bufferSize { try flush() }
                buffer.append(contentsOf: bytes)
            }
        }
        /// Whether the last line written has no ending yet, and the one it gets if it ends the file, if any.
        var isOpen = false
        var endingAtEnd: Data?
        func endOpenLine() throws {
            guard isOpen else { return }
            try put(ending)
            starts.append(UInt32(written))
            isOpen = false
        }

        try put(lines.file.data[0..<lines.file.bodyStart])   // the byte order mark, if any
        for segment in edits.segments(in: lines) {
            switch segment {
            case .lines(let list, let range):
                guard !range.isEmpty else { continue }
                try endOpenLine()
                let data = list.file.data
                let from = Int(list.starts[range.lowerBound])
                let hasEnding = range.upperBound < list.starts.count
                let to = hasEnding ? Int(list.starts[range.upperBound]) : data.count
                // Before working out the starts, which past 4 GB don't fit in 4 bytes.
                guard written + (to - from) < Int(UInt32.max) else { throw LineFile.Failure.tooLarge }
                let delta = written - from
                list.starts.withUnsafeBufferPointer { old in
                    for line in range where line + 1 < old.count { starts.append(UInt32(Int(old[line + 1]) + delta)) }
                }
                if to > from { try put(data[from..<to]) }
                isOpen = !hasEnding
                endingAtEnd = nil
            case .text(let text, let origin):
                try endOpenLine()
                try put(Data(text.utf8))
                let own = origin.map { let (list, at) = $0.place(in: lines); return list.ending(ofLine: at) } ?? Data()
                if own.isEmpty {
                    isOpen = true
                    endingAtEnd = origin == nil ? ending : nil
                } else {
                    try put(own)
                    starts.append(UInt32(written))
                }
            }
        }
        if isOpen, let endingAtEnd {
            try put(endingAtEnd)
            starts.append(UInt32(written))
        }
        try flush()
        isClosed = true
        try handle.close()
        return Output(starts: starts, size: written)
    }
```

Note for the reviewer: for `.lines`, `range.upperBound < list.starts.count` is "the range's last line has an ending" (a list keeps a start after every `\n`).

- [ ] **Step 4: Search through segments**

In `Sources/PlainviewKit/LineSearch.swift`, replace the part of `lines(containing:…)` from `// Changed lines in order, walked with a cursor…` to the end of the `withUnsafeBytes` block with:

```swift
        var line = 0   // the document's line
        var isDone = false
        func add(_ match: LineMatch) {
            found.append(match)
            if found.count >= limit { isDone = true }
        }
        for segment in edits.segments(in: lines) where !isDone {
            switch segment {
            case .text(let text, _):
                if line % 1000 == 0, isCancelled() { isDone = true; break }
                if let match = text.range(of: query, options: .caseInsensitive) {
                    add(LineMatch(line: line, range: NSRange(match, in: text)))
                }
                line += 1
            case .lines(let list, let range):
                list.file.data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
                    for fileLine in range where !isDone {
                        let at = line + fileLine - range.lowerBound
                        if at % 1000 == 0, isCancelled() { isDone = true; return }
                        let bytes = UnsafeRawBufferPointer(rebasing: raw[list.byteRange(ofLine: fileLine)])
                        if let folded {
                            let start = firstIndex(of: folded, in: bytes)
                            if isASCII(bytes) {
                                // In ASCII a byte is a UTF-16 unit and a character, and only A–Z have another case,
                                // so the first place the bytes match is String's match.
                                if let start { add(LineMatch(line: at, range: NSRange(location: start, length: folded.count))) }
                                continue
                            }
                            if start == nil, !mayFoldToASCII(bytes) { continue }
                        }
                        // String's search, not NSString's, though it is several times faster: they differ around marks
                        // and joiners after ASCII, and for letters that fold to more than one, such as ᾳ, ﬆ and Å, even
                        // without marks. The prefilter above is exact for String's.
                        let text = String(decoding: bytes, as: UTF8.self)
                        if let match = text.range(of: query, options: .caseInsensitive) {
                            add(LineMatch(line: at, range: NSRange(match, in: text)))
                        }
                    }
                }
                line += range.count
            }
        }
```

and update the function's doc comment: "Matching lines of the document, `lines` read through `edits`, in order, …".

- [ ] **Step 5: Add `LineDocument`**

Create `Sources/PlainviewKit/LineDocument.swift`:

```swift
/// A document's lines as they are now: the file's lines read through its changes.
public struct LineDocument: Sendable {
    public let lines: LineList
    public let edits: LineEdits

    public init(lines: LineList, edits: LineEdits = LineEdits()) {
        self.lines = lines
        self.edits = edits
    }

    public var count: Int { edits.count(in: lines) }

    public func text(ofLine line: Int) -> String { edits.text(ofLine: line, in: lines) }
}
```

- [ ] **Step 6: Check a document**

In `Sources/PlainviewKit/LineChecker.swift`:

1. Change `check(_ lines: LineList, …)` to `check(_ document: LineDocument, …)`, with `let state = State(document: document, expander: expander)` and `let count = document.count`. Add, right after it, the old entry point:

```swift
    /// Checks a file with no changes.
    public func check(_ lines: LineList, every: Int = 20_000, isCancelled: () -> Bool = { false },
                      progress: ((Result) -> Void)? = nil) -> Result {
        check(LineDocument(lines: lines), every: every, isCancelled: isCancelled, progress: progress)
    }
```

2. In `State`: `let lines: LineList` → `let document: LineDocument`; the init takes `document:`; both `lines.text(ofLine:)` become `document.text(ofLine:)`.

3. After `struct LineProblem`, add:

```swift
extension LineProblem {
    /// The same problem on another line, its message naming that line.
    public func moved(to line: Int) -> LineProblem {
        let prefix = "Line \(self.line + 1): "
        let message = diagnostic.message.hasPrefix(prefix) ? String(diagnostic.message.dropFirst(prefix.count)) : diagnostic.message
        return LineProblem(line: line, diagnostic: Diagnostic(range: diagnostic.range, severity: diagnostic.severity,
                                                              message: "Line \(line + 1): \(message)"))
    }
}
```

4. In `DocumentWindowController.checkLines(_:)`, check the document as it is: `checker.check(LineDocument(lines: lines, edits: edits), …)` with `let edits = source.lineEdits` taken before the detached task; and in `show(_:in:)` the line `recheck(lines: recheckedLines.union(source.lineEdits.changedLines).sorted())` becomes `recheck(lines: recheckedLines.sorted())`, since the check now reads the changes it started with. Keep the `count`-based clipping in `show(_:in:)` but count with `source.lineEdits.count(in: list.lines)` instead of `list.lines.count`.

- [ ] **Step 7: Run the tests**

Run: `swift test 2>&1 | grep -E "✘|Test run with|error:" | head`
Expected: all pass, the existing writer tests included (byte-for-byte copies, CRLF, `x\r\r\n`, the 4 GB check, a last line emptied).

- [ ] **Step 8: Commit**

```bash
git add -A Sources Tests
git commit -m "feat: write, find and check a large file's lines through deletes and additions

Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>"
```

---

### Task 3: Moving line numbers, and writing a document through a change

Two pure pieces the window needs: `LineMove` says where each line goes when lines are removed and added (for problems, expanded records and the selection), and `LineTransform` writes Format's and Sort Keys' result.

**Files:**
- Create: `Sources/PlainviewKit/LineMove.swift`
- Modify: `Sources/PlainviewKit/ListRows.swift`
- Create: `Sources/PlainviewKit/LineTransform.swift`
- Test: create `Tests/PlainviewKitTests/LineMoveTests.swift`, `Tests/PlainviewKitTests/LineTransformTests.swift`; add to `ListRowsTests.swift`

- [ ] **Step 1: Write the failing tests**

`Tests/PlainviewKitTests/LineMoveTests.swift`:

```swift
import Foundation
import Testing
@testable import PlainviewKit

struct LineMoveTests {
    @Test func removedLinesGoAndLaterOnesMoveUp() {
        let move = LineMove(removed: [2..<4, 6..<7])
        #expect([0, 1, 2, 3, 4, 5, 6, 7].map(move.line(for:)) == [0, 1, nil, nil, 2, 3, nil, 4])
    }

    @Test func addedLinesPushLaterOnesDown() {
        let move = LineMove(inserted: [1..<3, 5..<6])
        // After: 0, new, new, 1, 2, new, 3
        #expect([0, 1, 2, 3].map(move.line(for:)) == [0, 3, 4, 6])
    }

    @Test func theInverseUndoesIt() {
        let move = LineMove(removed: [1..<2], inserted: [3..<5])
        for line in 0..<8 {
            guard let moved = move.line(for: line) else { continue }
            #expect(move.inverse.line(for: moved) == line)
        }
    }

    @Test func problemsMoveAndThoseOnRemovedLinesAreCounted() {
        func problem(_ line: Int, _ severity: Diagnostic.Severity) -> LineProblem {
            LineProblem(line: line, diagnostic: Diagnostic(range: NSRange(), severity: severity, message: "Line \(line + 1): x"))
        }
        let moved = LineMove(removed: [1..<3]).move([problem(0, .error), problem(1, .error), problem(2, .warning), problem(5, .warning)])
        #expect(moved.problems.map(\.line) == [0, 3])
        #expect(moved.problems[1].diagnostic.message == "Line 4: x")
        #expect(moved.errors == 1 && moved.warnings == 1)
    }
}
```

(Check `Diagnostic`'s init in `Sources/PlainviewKit` for its exact labels and severity type, and adjust.)

Add to `Tests/PlainviewKitTests/ListRowsTests.swift`:

```swift
    @Test func expansionsMoveWithTheirLines() {
        var rows = ListRows()
        rows.expand(line: 2, rows: 3)
        rows.expand(line: 8, rows: 2)
        rows.move(LineMove(removed: [0..<1], inserted: [5..<7]))
        #expect(rows.expansions.map(\.line) == [1, 9])
        rows.move(LineMove(removed: [1..<2]))
        #expect(rows.expansions.map(\.line) == [8])
    }
```

`Tests/PlainviewKitTests/LineTransformTests.swift`:

```swift
import Foundation
import Testing
@testable import PlainviewKit

struct LineTransformTests {
    func document(_ text: String, edits: LineEdits = LineEdits()) throws -> LineDocument {
        var lines = LineList(file: try LineFile(data: Data(text.utf8)))
        lines.scanAll()
        return LineDocument(lines: lines, edits: edits)
    }

    func run(_ document: LineDocument, _ change: @escaping @Sendable (String) throws -> String) throws -> String {
        let url = FileManager.default.temporaryDirectory.appending(path: "plainview-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: url) }
        let output = try LineTransform.write(document, to: url, change: change)
        let data = try Data(contentsOf: url)
        var scanned = LineList(file: try LineFile(data: data))
        scanned.scanAll()
        #expect(output.starts == scanned.starts && output.size == data.count)
        return String(decoding: data, as: UTF8.self)
    }

    @Test func everyLineIsChangedAndBlankLinesGo() throws {
        #expect(try run(document("a\n\n b\n"), { $0.uppercased() }) == "A\n B\n")
    }

    @Test func theFilesLineEndingAndByteOrderMarkStay() throws {
        #expect(try run(document("\u{FEFF}a\r\nb"), { $0 + "!" }) == "\u{FEFF}a!\r\nb!")
    }

    @Test func theDocumentIsReadThroughItsChanges() throws {
        var edits = LineEdits()
        edits.delete(0..<1)
        edits.insert(["z"], at: 1)
        #expect(try run(document("a\nb\nc\n", edits: edits), { $0 }) == "b\nz\nc\n")
    }

    @Test func theFirstProblemStopsItNamingTheLine() throws {
        let failure = #expect(throws: LineTransform.Failure.self) {
            try run(document("ok\nbad\nbad\n"), { text in
                guard text == "ok" else { throw Diagnostic(range: NSRange(location: 0, length: 3), message: "Not ok") }
                return text
            })
        }
        #expect(failure?.line == 1)
        #expect(failure?.diagnostic.message == "Line 2: Not ok")
    }

    @Test func itCanBeCancelled() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "plainview-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(throws: CancellationError.self) {
            try LineTransform.write(try document("a\nb\n"), to: url, isCancelled: { true }, change: { $0 })
        }
    }
}
```

- [ ] **Step 2: Run them to see them fail**

Run: `swift test --filter "LineMoveTests|ListRowsTests|LineTransformTests" 2>&1 | grep -E "error:|✘|Test run" | head`
Expected: compile errors.

- [ ] **Step 3: Write `LineMove`**

`Sources/PlainviewKit/LineMove.swift`:

```swift
/// How line numbers move when lines are removed and added: what was removed, counted as before, and what was added,
/// counted as after. Removing applies first. For problems, expanded records and the selection, after deleting or
/// adding rows or replacing every line.
public struct LineMove: Sendable, Equatable {
    /// Lines removed, counted before the move. Sorted and apart.
    public let removed: [Range<Int>]
    /// Lines added, counted after the move. Sorted and apart.
    public let inserted: [Range<Int>]

    public init(removed: [Range<Int>] = [], inserted: [Range<Int>] = []) {
        self.removed = removed.filter { !$0.isEmpty }
        self.inserted = inserted.filter { !$0.isEmpty }
    }

    /// The move back.
    public var inverse: LineMove { LineMove(removed: inserted, inserted: removed) }

    /// Where a line goes, or nil when it was removed.
    public func line(for old: Int) -> Int? {
        var line = old
        for range in removed {
            if range.contains(old) { return nil }
            if range.upperBound <= old { line -= range.count } else { break }
        }
        for range in inserted {
            if range.lowerBound <= line { line += range.count } else { break }
        }
        return line
    }

    /// Problems in line order, moved, without those on removed lines, which are counted.
    public func move(_ problems: [LineProblem]) -> (problems: [LineProblem], errors: Int, warnings: Int) {
        var kept: [LineProblem] = []
        kept.reserveCapacity(problems.count)
        var errors = 0, warnings = 0
        for problem in problems {
            if let line = line(for: problem.line) {
                kept.append(line == problem.line ? problem : problem.moved(to: line))
            } else if problem.diagnostic.severity == .error {
                errors += 1
            } else {
                warnings += 1
            }
        }
        return (kept, errors, warnings)
    }
}
```

- [ ] **Step 4: Move expansions**

In `Sources/PlainviewKit/ListRows.swift`, add to `ListRows` (and make `Expansion.line` `public fileprivate(set) var`):

```swift
    /// Moves the expansions with their lines. Expansions of removed lines go: remove their records first.
    public mutating func move(_ move: LineMove) {
        expansions = expansions.compactMap { expansion in
            guard let line = move.line(for: expansion.line) else { return nil }
            var moved = expansion
            moved.line = line
            return moved
        }
    }
```

- [ ] **Step 5: Write `LineTransform`**

`Sources/PlainviewKit/LineTransform.swift`:

```swift
import Foundation

/// Writes a document's lines through a change to each, such as Format or Sort Keys, to a new file.
public enum LineTransform {
    /// The first line `change` refused: its line in the document, and the problem, its message starting "Line N: ".
    public struct Failure: Error, Sendable, Equatable {
        public let line: Int
        public let diagnostic: Diagnostic
    }

    /// Writes every line of `document` that isn't blank (`LineChecker.isBlank`) as `change` makes it, to `url`, and
    /// returns the new file's line starts and size. Lines end with the file's ending (`LineList.defaultEnding`); the
    /// last ends with one when the file did. The byte order mark stays. `change` must not return a line break.
    ///
    /// Throws `Failure` for the first line `change` throws a `Diagnostic` for, `CancellationError` once `isCancelled`
    /// says so (asked every 1,000 lines), and `LineFile.Failure.tooLarge` past 4 GB. `progress` gets the share done,
    /// every `every` lines. Both are called on the calling thread; the lines between are changed on a large stack.
    /// A write that fails may leave part of the file at `url`.
    public static func write(_ document: LineDocument, to url: URL, every: Int = 20_000,
                             progress: ((Double) -> Void)? = nil, isCancelled: () -> Bool = { false },
                             change: @escaping @Sendable (String) throws -> String) throws -> LineFileWriter.Output {
        precondition(document.lines.isComplete, "Change a list once it has been scanned.")
        precondition(every > 0, "Report progress every one line or more.")
        let state = try State(url: url, lines: document.lines)
        defer { state.close() }
        let count = document.count
        var line = 0
        while line < count {
            if line % 1000 == 0, isCancelled() { throw CancellationError() }
            if line > 0, line % every == 0 { progress?(Double(line) / Double(count)) }
            let first = line
            let end = min(count, (line / 1000 + 1) * 1000, (line / every + 1) * every)
            try withLargeStack { try state.write(first..<end, of: document, change: change) }
            line = end
        }
        return try state.finish(endsWithBreak: document.lines.endsWithBreak)
    }

    /// The file being written. Safe to share because `withLargeStack` waits for the work it runs.
    private final class State: @unchecked Sendable {
        let handle: FileHandle
        let ending: Data
        var starts: ContiguousArray<UInt32>
        var written = 0
        var buffer = Data()
        var hasLine = false
        var isClosed = false

        init(url: URL, lines: LineList) throws {
            guard FileManager.default.createFile(atPath: url.path, contents: nil) else {
                throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: url.path])
            }
            handle = try FileHandle(forWritingTo: url)
            ending = lines.defaultEnding
            starts = [UInt32(lines.file.bodyStart)]
            buffer.reserveCapacity(LineFileWriter.bufferSize)
            try put(lines.file.data[0..<lines.file.bodyStart])
        }

        func put<Bytes: DataProtocol>(_ bytes: Bytes) throws {
            guard written + bytes.count < Int(UInt32.max) else { throw LineFile.Failure.tooLarge }
            written += bytes.count
            if buffer.count + bytes.count > LineFileWriter.bufferSize { try flush() }
            buffer.append(contentsOf: bytes)
        }

        func flush() throws {
            guard !buffer.isEmpty else { return }
            try handle.write(contentsOf: buffer)
            buffer.removeAll(keepingCapacity: true)
        }

        func write(_ range: Range<Int>, of document: LineDocument, change: (String) throws -> String) throws {
            for line in range {
                let text = document.text(ofLine: line)
                guard !LineChecker.isBlank(text) else { continue }
                let new: String
                do {
                    new = try change(text)
                } catch let problem as Diagnostic {
                    throw Failure(line: line, diagnostic: Diagnostic(range: problem.range, severity: problem.severity,
                                                                    message: "Line \(line + 1): \(problem.message)"))
                }
                precondition(!new.utf8.contains(0x0A), "A changed line can't hold a line break.")
                if hasLine {
                    try put(ending)
                    starts.append(UInt32(written))
                }
                try put(Data(new.utf8))
                hasLine = true
            }
        }

        func finish(endsWithBreak: Bool) throws -> LineFileWriter.Output {
            if hasLine, endsWithBreak {
                try put(ending)
                starts.append(UInt32(written))
            }
            try flush()
            isClosed = true
            try handle.close()
            return LineFileWriter.Output(starts: starts, size: written)
        }

        func close() {
            if !isClosed { try? handle.close() }
        }
    }
}
```

`LineFileWriter.Output` has no public init: add `public init(starts: ContiguousArray<UInt32>, size: Int)` to it, and make `LineFileWriter.bufferSize` internal (it is already `static let` in the same module).

- [ ] **Step 6: Run the tests**

Run: `swift test 2>&1 | grep -E "✘|Test run with|error:" | head`
Expected: all pass.

- [ ] **Step 7: Commit**

```bash
git add -A Sources Tests
git commit -m "feat: move line numbers with deleted and added lines, and write a document through a change

Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>"
```

---

### Task 4: The document keeps moved lines through a save

`Document` gets one way to change every line at once, and its save handles a document whose lines moved while it was writing.

**Files:**
- Modify: `Sources/PlainviewApp/Document.swift`
- Modify: `Sources/PlainviewKit/LanguageBundle.swift`, `Sources/JSONBundle/JSONLLanguage.swift`
- Test: `Tests/PlainviewAppTests/LineModeTests.swift`, `Tests/JSONBundleTests/JSONLTests.swift`

- [ ] **Step 1: Write the failing tests**

In `Tests/PlainviewAppTests/LineModeTests.swift` (helpers: `open(_:)`, `scanned(_:)`, `saved(_:)`, `contents`), add:

```swift
        @Test func deletedAndAddedLinesAreSaved() async throws {
            let document = try open()
            scanned(document)
            let lines = try #require(document.lines)
            var edits = document.lineEdits
            edits.delete(0..<1)
            edits.insert(["{\"added\":true}"], at: 1)
            document.setLineEdits(edits)
            #expect(document.hasUnautosavedChanges)
            await saved(document)
            let text = try String(contentsOf: try #require(document.fileURL), encoding: .utf8)
            var expected = LineModeTests.contents.components(separatedBy: "\n")
            expected.removeFirst()
            expected.insert("{\"added\":true}", at: 1)
            #expect(text == expected.joined(separator: "\n"))
            #expect(document.lineEdits.isEmpty)
            #expect(!document.hasUnautosavedChanges)
            #expect(document.lines?.count == lines.count)
        }

        @Test func linesMovedDuringASaveAreSavedAgain() async throws {
            let document = try open()
            scanned(document)
            document.replaceLine(0, with: "{\"first\":1}")
            // While the save writes, line 1 goes.
            duringNextSave(document) {
                var edits = document.lineEdits
                edits.delete(1..<2)
                document.setLineEdits(edits)
            }
            await saved(document)
            #expect(await waitUntil { !document.hasUnautosavedChanges })
            let text = try String(contentsOf: try #require(document.fileURL), encoding: .utf8)
            let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
            let original = LineModeTests.contents.split(separator: "\n", omittingEmptySubsequences: false)
            #expect(lines[0] == "{\"first\":1}")
            #expect(lines[1] == original[2])
            #expect(document.lineEdits.isEmpty)
        }
```

(`duringNextSave(_:_:)` is this file's helper that runs a change after the next save has taken its snapshot; see `changesMadeDuringASaveAreKept`.)

In `Tests/JSONBundleTests/JSONLTests.swift`, add:

```swift
    @Test func sortKeysWorksOneLineAtATime() throws {
        let command = try #require(JSONLLanguage().commands.first { $0.id == "jsonl.sortKeys" })
        let change = try #require(command.lineChange)
        #expect(try change("{\"b\":1, \"a\":[2]}") == "{\"a\":[2],\"b\":1}")
        #expect(throws: Diagnostic.self) { try change("{bad}") }
    }
```

- [ ] **Step 2: Run them to see them fail**

Run: `swift test --filter "LineModeTests|JSONLTests" 2>&1 | grep -E "error:|✘|Test run" | head`
Expected: compile errors (`setLineEdits`, `lineChange`).

- [ ] **Step 3: Commands that work a line at a time**

In `Sources/PlainviewKit/LanguageBundle.swift`, add to `BundleCommand`:

```swift
    /// The same command on one line of a line-based file, for the record list of a large file, which runs it on every
    /// line in the background. Nil when the command needs the whole text.
    public let lineChange: (@Sendable (String) throws -> String)?
```

with an init parameter `lineChange: (@Sendable (String) throws -> String)? = nil` after `scope`, stored in the init.

In `Sources/JSONBundle/JSONLLanguage.swift`, give Sort Keys one:

```swift
        BundleCommand(id: "jsonl.sortKeys", title: "Sort Keys",
                      lineChange: { line in
                          try withLargeStack { JSONWriter.minified(JSONWriter.sorted(try JSONReader.read(line).value)) }
                      }) { text, _ in
            .replace(try JSONLines.rewrite(text) { JSONWriter.minified(JSONWriter.sorted($0)) })
        },
```

- [ ] **Step 4: Changing every line, and saving after lines moved**

In `Sources/PlainviewApp/Document.swift`:

1. Next to `lineEdits`, add:

```swift
    /// Counts changes that move lines (deleting, adding, replacing every line), so a save can tell whether the document's
    /// lines still line up with what it wrote.
    private var lineMoves = 0
```

2. After `replaceLine(_:with:)`, add:

```swift
    /// Sets every change at once, such as after deleting or adding lines, Format, or undoing them. The edits are
    /// relative to `lines`. Counts as a change that moves lines.
    func setLineEdits(_ edits: LineEdits) {
        guard isLineMode else { return }
        lineEdits = edits
        lineMoves += 1
        lineEditsDidChange()
    }
```

3. `LineSnapshot` gets `let lineMoves: Int`, set from `lineMoves` where the snapshot is made in `save(to:…)`.

4. In `linesSaved`, replace `let left = lineEdits.left(afterWriting: snapshot.lineEdits, over: snapshot.lines, to: saved)` (from Task 1) with:

```swift
        let left: LineEdits
        if lineMoves == snapshot.lineMoves {
            left = lineEdits.left(afterWriting: snapshot.lineEdits, over: snapshot.lines, to: saved)
        } else {
            // Lines were deleted, added or all replaced while the save wrote, so the document's lines no longer line up
            // with the file written: they keep reading the old file, which stays mapped, and are all saved again.
            left = lineEdits.absolute(in: snapshot.lines).relative(to: saved)
            markEdited()
        }
```

(The save's completion has already set the saved count to the snapshot's when `linesSaved` runs, so `markEdited()` leaves a change to save, and the completion's `scheduleSave()` saves it.)

- [ ] **Step 5: Run the tests**

Run: `swift test 2>&1 | grep -E "✘|Test run with|error:" | head`
Expected: all pass.

- [ ] **Step 6: Commit**

```bash
git add -A Sources Tests
git commit -m "feat: save deleted and added lines, and lines moved during a save

Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>"
```

---

### Task 5: The list shows moved lines

`RecordListView` counts and reads rows through the edits, moves what hangs off line numbers, deletes on the Delete key through the window, expands an empty line as an empty record, and can be made read-only.

**Files:**
- Modify: `Sources/PlainviewEditor/RecordListView.swift`, `RecordListView+Records.swift`, `ExpandedRecordView.swift`
- Test: `Tests/PlainviewEditorTests/RecordListViewTests.swift`

- [ ] **Step 1: Write the failing tests**

In `Tests/PlainviewEditorTests/RecordListViewTests.swift`, using its helpers for a scanned list with an expander (read the top of the file; it builds lists from text and waits for the scan), add:

```swift
    @Test func rowsFollowDeletedAndAddedLines() async throws {
        let list = try await scannedList("{\"a\":0}\n{\"a\":1}\n{\"a\":2}\n")
        var edits = list.edits
        edits.delete(0..<1)
        edits.insert(["{\"new\":1}"], at: 2)
        list.move(LineMove(removed: [0..<1], inserted: [2..<3]), edits: edits)
        #expect(list.lineCount == 3)
        #expect(list.tableView.numberOfRows == 3)
        #expect(list.rowTextForTesting(0) == "{\"a\":1}")
        #expect(list.rowTextForTesting(2) == "{\"new\":1}")
    }

    @Test func expandedRecordsAndProblemsMoveWithTheirLines() async throws {
        let list = try await scannedList("{\"a\":0}\n{\"a\":1}\n{bad}\n")
        list.problems = [2: Diagnostic(range: NSRange(), message: "Line 3: Bad")]
        #expect(list.expand(line: 1))
        var edits = list.edits
        edits.delete(0..<1)
        list.move(LineMove(removed: [0..<1]), edits: edits)
        #expect(list.expandedLines == [0])
        #expect(list.expandedRecord(ofLine: 0)?.line == 0)
        #expect(list.problems[1]?.message == "Line 2: Bad")
    }

    @Test func theDeleteKeyAsksTheWindow() async throws {
        let list = try await scannedList("{}\n{}\n")
        var asked: IndexSet?
        list.onDeleteRequest = { asked = $0 }
        list.tableView.selectRowIndexes([1], byExtendingSelection: false)
        #expect(list.tableView.handle(key: .delete))
        #expect(asked == [1])
    }

    @Test func anEmptyLineExpandsAsAnEmptyRecordAndCollapsesBlank() async throws {
        let list = try await scannedList("{}\n\n")
        #expect(list.expand(line: 1))
        #expect(list.expandedRecord(ofLine: 1)?.text == "")
        #expect(list.collapse(line: 1))
    }

    @Test func aReadOnlyListExpandsNothing() async throws {
        let list = try await scannedList("{}\n{}\n")
        list.isReadOnly = true
        list.tableView.selectRowIndexes([0], byExtendingSelection: false)
        #expect(!list.tableView.handle(key: .right) || list.expandedLines.isEmpty)
        #expect(list.expandedLines.isEmpty)
    }
```

Name the helpers after the file's own (`scannedList` stands for "a scanned list with the JSON expander"). Add `rowTextForTesting(_ row: Int) -> String` to `RecordListView` returning the row's shown string.

- [ ] **Step 2: Run them to see them fail**

Run: `swift test --filter RecordListViewTests 2>&1 | grep -E "error:|✘|Test run" | head`
Expected: compile errors.

- [ ] **Step 3: Count and read rows through the edits**

In `RecordListView.swift`:

1. Add `public var lineCount: Int { edits.count(in: lines) }`.
2. Replace every `lines.count` that means rows of the document with `lineCount`: `numberOfRows(in:)`, the gutter (`RecordRow.gutter(forRowCount:)` calls and `updateGutter`), `replaceLines` (its problems filter), `select(line:)`, `selectPendingLine`, the scan's end, and in `RecordListView+Records.swift` the `line < lines.count` guard of `expand(line:)`. Check each hit of `grep -n "lines.count" Sources/PlainviewEditor/RecordListView*.swift`: lines of the *file* (scan progress) keep `lines.count`.
3. `rowText(_:)`: for a row that isn't new text, read its bytes where it comes from:

```swift
        guard let (list, line) = edits.place(ofLine: row, in: lines) else { preconditionFailure("A row is text or read from a file.") }
        let range = list.byteRange(ofLine: line)
        let bytes = Self.shownBytes(of: range)
        let start = String(decoding: list.file.data[bytes], as: UTF8.self)
```

   (and `isCut` compares `bytes != range`).
4. `copiedText(limit:)`: a run of selected rows is copied segment by segment. Replace the size loop's unchanged branch and the final `map` so a run without changed lines is copied as `edits.segments(in: lines, for: run.lines)`, each `.lines(list, range)` as the bytes of `list` from `byteRange(ofLine: range.lowerBound).lowerBound` to `byteRange(ofLine: range.upperBound - 1).upperBound`, segments joined with "\n". Measure the same bytes for the limit. Rows with changed lines keep the per-row path, reading `edits.text(ofLine:in:)`.

- [ ] **Step 4: Move what hangs off line numbers**

Add to `RecordListView` (in `RecordListView+Records.swift`):

```swift
    /// Lines were removed and added (`move`), and `edits` is the document now. Records of removed lines must be dropped
    /// first (`dropRecord(ofLine:)`). Moves the expanded records, the problems and the selection with their lines,
    /// shows every row again and finds the last search again.
    public func move(_ move: LineMove, edits: LineEdits) {
        let selected = IndexSet(selectedLines.compactMap(move.line(for:)))
        let moved = records.values.compactMap { record -> ExpandedRecordView? in
            guard let line = move.line(for: record.line) else { return nil }
            record.line = line
            return record
        }
        records = Dictionary(uniqueKeysWithValues: moved.map { ($0.line, $0) })
        rows.move(move)
        withoutUpdates {
            problems = Dictionary(problems.compactMap { line, problem -> (Int, Diagnostic)? in
                guard let new = move.line(for: line) else { return nil }
                return (new, new == line ? problem : LineProblem(line: line, diagnostic: problem).moved(to: new).diagnostic)
            }, uniquingKeysWith: { first, _ in first })
            self.edits = edits
        }
        clearRowCache()
        tableView.reloadData()
        updateGutter(rowCount: lineCount)
        tableView.selectRowIndexes(IndexSet(selected.map(rows.row(ofLine:))), byExtendingSelection: false)
        layoutRecords()
        searchAgain()
    }
```

(`selectedLines` is the list's selected lines; `clearRowCache()` is a new one-liner `cache.removeAllObjects()` since `cache` is private to the main file. Make `ExpandedRecordView.line` `var`. `searchAgain()`, `layoutRecords()` and `updateGutter(rowCount:)` exist; make any that are `private` `fileprivate`/internal as needed.)

- [ ] **Step 5: The Delete key, empty records, read-only**

1. `ListKey` gets `case delete`, documented "Delete or Forward Delete: delete the selected rows". In `RecordTable.keyDown`, map key codes 51 and 117 to `.delete`.
2. `RecordListView` gets `public var onDeleteRequest: ((IndexSet) -> Void)?` ("Called for the Delete key with the selected lines. Nil does nothing."), and in `handle(_:)` (`RecordListView+Records.swift`), before the `guard let line = selectedLine`:

```swift
        if key == .delete {
            guard !isReadOnly, let onDeleteRequest, !selectedLines.isEmpty else { return false }
            onDeleteRequest(selectedLines)
            return true
        }
```

   (`selectedLines` must be an `IndexSet` of lines; if the existing property is another type, add `var selectedLineSet: IndexSet`.)
3. Empty records: in `expand(line:)`, a blank line opens an empty record instead of returning false:

```swift
        if LineChecker.isBlank(original) {
            guard !rows.isFull else { onNotice?(Self.limitNotice); return false }
            add(line: line, original: original, text: "", isChanged: false)
            return true
        }
```

   In `collapse(line:)`, a changed record whose text is blank collapses to "" without the expander (before the `else if let expander` branch: `} else if LineChecker.isBlank(record.text) { text = "" }`). In `collapses(_:)` and `savedLine(of:)`, blank text collapses to "".
4. Read-only: `public var isReadOnly = false { didSet { for record in records.values { record.editor.textView.isEditable = !isReadOnly } } }`. `requestExpand`, `requestCollapse` and `toggle` do nothing while it is true, and `add(line:…)` makes a new record's text view not editable while it is true.

- [ ] **Step 6: Run the tests**

Run: `swift test 2>&1 | grep -E "✘|Test run with|error:" | head`
Expected: all pass.

- [ ] **Step 7: Commit**

```bash
git add -A Sources Tests
git commit -m "feat: the record list shows deleted and added lines, and asks the window to delete rows

Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>"
```

---

### Task 6: Deleting rows and adding a record, as undo steps

The window turns a change of the document's lines into one undo step that keeps the records, problems and selection in place, and uses it for Delete and Add Record Below.

**Files:**
- Modify: `Sources/PlainviewApp/DocumentWindowController.swift`
- Modify: `Sources/PlainviewApp/MainMenu.swift`
- Test: `Tests/PlainviewAppTests/LargeJSONLTests.swift`

- [ ] **Step 1: Write the failing tests**

Add to `LargeJSONLTests`:

```swift
        @Test func deletingRowsIsOneUndoStep() async throws {
            let (document, window) = try open(Self.contents(clean: true))
            let list = try await list(window)
            let count = list.lineCount
            window.deleteLines([1, 2, 5])
            endEvent()
            #expect(list.lineCount == count - 3)
            #expect(list.rowTextForTesting(1) == Self.record(3))
            #expect(document.hasUnautosavedChanges)
            #expect(document.undoManager?.undoActionName == "Delete Records")
            document.undoManager?.undo()
            endEvent()
            #expect(list.lineCount == count)
            #expect(list.rowTextForTesting(1) == Self.record(1))
            #expect(document.lineEdits.isEmpty)
            document.undoManager?.redo()
            #expect(list.lineCount == count - 3)
        }

        @Test func undoingADeleteAfterTheSaveBringsTheLinesBack() async throws {
            let (document, window) = try open(Self.contents(clean: true))
            let list = try await list(window)
            window.deleteLines([0])
            endEvent()
            await saved(document)
            #expect(list.rowTextForTesting(0) == Self.record(1))
            document.undoManager?.undo()
            #expect(list.rowTextForTesting(0) == Self.record(0))
            await saved(document)
            let text = try String(contentsOf: try #require(document.fileURL), encoding: .utf8)
            #expect(text == Self.contents(clean: true))
        }

        @Test func deletingAnExpandedRecordKeepsItsTextForUndo() async throws {
            let (document, window) = try open(Self.contents(clean: true))
            let list = try await list(window)
            window.expandRecord(line: 1)
            endEvent()
            let record = try #require(list.expandedRecord(ofLine: 1))
            record.editor.textView.string = "{\"changed\":true}"
            record.editor.textView.didChangeText()
            window.deleteLines([1])
            endEvent()
            #expect(list.expandedLines.isEmpty)
            document.undoManager?.undo()
            #expect(list.rowTextForTesting(1) == "{\"changed\":true}")
        }

        @Test func problemsMoveWithTheirLines() async throws {
            let (_, window) = try open(Self.contents())   // blank line 3, invalid line 5
            let list = try await list(window)
            #expect(await waitUntil { !window.status.isChecking && window.status.totalProblems == 2 })
            window.deleteLines([0])
            endEvent()
            #expect(list.problems[3]?.message.hasPrefix("Line 4: ") == true)
            #expect(window.status.totalProblems == 2)
        }

        @Test func addRecordBelowAddsAnEmptyExpandedRecord() async throws {
            let (document, window) = try open(Self.contents(clean: true))
            let list = try await list(window)
            let count = list.lineCount
            list.select(line: 2)
            window.addRecordBelow(nil)
            endEvent()
            #expect(list.lineCount == count + 1)
            #expect(list.expandedRecord(ofLine: 3)?.text == "")
            #expect(document.undoManager?.undoActionName == "Add Record")
            document.undoManager?.undo()
            #expect(list.lineCount == count)
            #expect(list.expandedLines.isEmpty)
        }

```

(`status` is the window's `WindowStatus`; make it internal if it isn't.)

- [ ] **Step 2: Run them to see them fail**

Run: `swift test --filter LargeJSONLTests 2>&1 | grep -E "error:|✘|Test run" | head`
Expected: compile errors (`deleteLines`, `addRecordBelow`, `delete(_:)`).

- [ ] **Step 3: One undo step for a change of lines**

In `DocumentWindowController.swift`, under `// MARK: Records in the list`, add:

```swift
    /// Whether the list's lines can be deleted, added or all replaced: once its scan has found every line, and while
    /// no Format or command is running on it.
    private func canChangeLines(in list: RecordListView) -> Bool {
        list.lines.isComplete && source.lines?.isComplete == true && lineWork == nil
    }

    /// Changes the list's lines as one undo step: `move` says which lines go and come, and `make` the new changes from
    /// the document's, with the changed expanded records of removed lines saved into them first, so undo keeps them.
    /// Records of removed lines go. Undo puts back the document as it was, kept apart from the mapped file, which a save
    /// may replace before then, and its redo puts back the document as it is when undone.
    private func changeLines(_ move: LineMove, actionName: String, make: (LineEdits) -> LineEdits?) {
        guard let list = surface as? RecordListView, let lines = source.lines, lines.isComplete else { return }
        var before = source.lineEdits
        for range in move.removed {
            for line in list.expandedLines where range.contains(line) {
                if let saved = list.expandedSavedLines()[line] { before.set(line: line, to: saved) }
                list.dropRecord(ofLine: line)
            }
        }
        guard let after = make(before) else { return }
        apply(after, move: move, in: list)
        let kept = before.absolute(in: lines)
        let undo = source.undoManager
        undo?.registerUndo(withTarget: self) { window in
            guard let lines = window.source.lines else { return }
            window.changeLines(move.inverse, actionName: actionName) { _ in kept.relative(to: lines) }
        }
        undo?.setActionName(actionName)
    }

    /// Sets the document's changes and moves the list, its problems and the checking with them.
    private func apply(_ edits: LineEdits, move: LineMove, in list: RecordListView) {
        source.setLineEdits(edits)
        list.move(move, edits: source.lineEdits)
        moveProblems(move)
        if source.isPlainviewDraft { synchronizeWindowTitleWithDocumentName() }
    }

    /// Moves the problems with their lines, and checks again the lines added and those next to where lines went. When
    /// the problems shown aren't all the problems, a check is running, or many lines came, everything is checked again.
    private func moveProblems(_ move: LineMove) {
        guard let list = surface as? RecordListView, let lines = source.lines else { return }
        let added = move.inserted.reduce(0) { $0 + $1.count }
        let kept = lineProblems.filter { $0.diagnostic.severity == .error }.count
        let allKept = status.totalProblems == lineProblems.count
        if status.isChecking || !allKept || added > 1000 || kept > LineChecker.maxEach {
            recheckedLines = []
            status.isChecking = true
            checkLines(lines)
            return
        }
        let moved = move.move(lineProblems)
        lineProblems = moved.problems
        status.totalProblems = max(0, (status.totalProblems ?? 0) - moved.errors - moved.warnings)
        var byLine: [Int: Diagnostic] = [:]
        for problem in lineProblems where byLine[problem.line]?.severity != .error { byLine[problem.line] = problem.diagnostic }
        list.problems = byLine
        status.diagnostics = lineProblems.map(\.diagnostic)
        // Added lines, and the lines either side of each change, whose blank line warnings may change.
        var near = Set<Int>()
        for range in move.inserted { near.formUnion(range); near.insert(range.lowerBound - 1); near.insert(range.upperBound) }
        for range in move.removed { if let line = move.line(for: range.upperBound) { near.insert(line); near.insert(line - 1) } }
        let count = source.lineEdits.count(in: lines)
        recheck(lines: near.filter { $0 >= 0 && $0 < count }.sorted())
    }
```

Notes for the implementer:
- `checkLines(_:)` (Task 2) now checks `LineDocument(lines:edits: source.lineEdits)`. Make sure it sets `status.isChecking = true` when it starts if it doesn't already.
- `lineWork` is the running Format or command (Task 7). Add `private var lineWork: Task<Result<LineList, any Error>, Never>?` now, nil, and cancel it in `stopWork()`.
- Undo nests: `changeLines` called from the undo block registers its own undo, which becomes the redo. Don't open a new undo group inside it.
- `list.dropRecord(ofLine:)` is internal in the editor module; add a public wrapper `public func removeRecord(ofLine:)` if the window can't call it.

- [ ] **Step 4: Delete and Add Record Below**

```swift
    /// Deletes lines of the list as one undo step, and selects the line now where the first one was.
    func deleteLines(_ lines: IndexSet) {
        guard let list = surface as? RecordListView, canChangeLines(in: list), !lines.isEmpty else { return }
        let ranges = lines.rangeView.map { $0 }
        changeLines(LineMove(removed: ranges), actionName: lines.count == 1 ? "Delete Record" : "Delete Records") { edits in
            var edits = edits
            for range in ranges.reversed() { edits.delete(range) }
            return edits
        }
        list.select(line: min(lines.first!, max(0, list.lineCount - 1)))
    }

    /// Edit > Delete: the selected rows of the list.
    @objc func delete(_ sender: Any?) {
        guard let list = surface as? RecordListView else { return }
        deleteLines(list.selectedLines)
    }

    /// Adds an empty line after the selected one (or at the end), expanded to type a record in, as one undo step.
    @objc func addRecordBelow(_ sender: Any?) {
        guard let list = surface as? RecordListView, canChangeLines(in: list), !list.rows.isFull else {
            if let list = surface as? RecordListView, list.rows.isFull { show(notice: RecordListView.limitNotice) }
            return
        }
        let line = list.selectedLine.map { $0 + 1 } ?? list.lineCount
        let undo = source.undoManager
        undo?.beginUndoGrouping()
        changeLines(LineMove(inserted: [line..<line + 1]), actionName: "Add Record") { edits in
            var edits = edits
            edits.insert([""], at: line)
            return edits
        }
        expandRecord(line: line)
        undo?.setActionName("Add Record")
        undo?.endUndoGrouping()
        list.select(line: line)
        if let record = list.expandedRecord(ofLine: line) { window?.makeFirstResponder(record.editor.textView) }
    }
```

Connect the list in `connectRecords(of:)`: `list.onDeleteRequest = { [weak self] in self?.deleteLines($0) }`.

In `isAvailable(_:in:)` add:

```swift
        case #selector(delete(_:)): return canChangeLines(in: list) && !list.selectedLines.isEmpty
        case #selector(addRecordBelow(_:)): return canChangeLines(in: list) && list.expander != nil
```

and in the editor branch of `isAvailable(_:)`: `case #selector(addRecordBelow(_:)): return false`. (`delete(_:)` is not handled for the editor surface: a text view in the responder chain takes it first.)

`expandRecord(_:)`'s availability currently refuses blank lines; allow them now that they expand as empty records.

- [ ] **Step 5: Menu items**

In `MainMenu.editMenu()`, after Select All: `item(menu, "Delete", #selector(DocumentWindowController.delete(_:)))`. In `viewMenu()`, after Collapse Record: `item(menu, "Add Record Below", #selector(DocumentWindowController.addRecordBelow(_:)), "\r")` (⌘Return).

- [ ] **Step 6: Run the tests**

Run: `swift test 2>&1 | grep -E "✘|Test run with|error:" | head`
Expected: all pass.

- [ ] **Step 7: Commit**

```bash
git add -A Sources Tests
git commit -m "feat: delete rows and add a record in the record list, as undo steps

Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>"
```

---

### Task 7: Format and Sort Keys in the list

Format and the bundle's line commands run on the whole document in the background, write a new file, and become one undo step that makes the document read every line from it.

**Files:**
- Modify: `Sources/PlainviewApp/DocumentWindowController.swift`
- Modify: `Sources/PlainviewApp/MainMenu.swift`, `Sources/PlainviewApp/CommandPalette.swift`, `Sources/PlainviewApp/StatusViews.swift`
- Test: `Tests/PlainviewAppTests/LargeJSONLTests.swift`

- [ ] **Step 1: Write the failing tests**

```swift
        static func spaced(_ n: Int) -> String {
            "{ \"name\": \"row \(n)\", \"id\": \(n), \"pad\": \"" + String(repeating: "x", count: 60) + "\" }"
        }

        @Test func formatRewritesEveryLineAsOneUndoStep() async throws {
            var lines = (0..<Self.recordCount).map(Self.spaced)
            lines.insert("", at: 3)
            let (document, window) = try open(lines.joined(separator: "\n") + "\n")
            let list = try await list(window)
            #expect(window.isAvailable(#selector(DocumentWindowController.formatDocument(_:))))
            await window.format()
            #expect(list.lineCount == Self.recordCount)
            #expect(list.rowTextForTesting(0) == "{\"name\":\"row 0\",\"id\":0,\"pad\":\"" + String(repeating: "x", count: 60) + "\"}")
            #expect(window.status.totalProblems == 0)
            #expect(document.undoManager?.undoActionName == "Format")
            await saved(document)
            let text = try String(contentsOf: try #require(document.fileURL), encoding: .utf8)
            #expect(!text.contains(" \"id\"") && !text.contains("\n\n"))
            document.undoManager?.undo()
            #expect(list.rowTextForTesting(0) == Self.spaced(0))
            #expect(list.lineCount == Self.recordCount + 1)
        }

        @Test func formatChangesNothingWhileALineIsInvalid() async throws {
            let (document, window) = try open(Self.contents())   // "{bad}" on line 5
            let list = try await list(window)
            await window.format()
            #expect(document.lineEdits.isEmpty)
            #expect(list.selectedLine == 4)
            #expect(document.undoManager?.canUndo == false)
        }

        @Test func sortKeysRunsOnTheList() async throws {
            let (_, window) = try open((0..<Self.recordCount).map(Self.spaced).joined(separator: "\n") + "\n")
            let list = try await list(window)
            let command = try #require(window.commands.first { $0.id == "jsonl.sortKeys" })
            await window.run(command)
            #expect(list.rowTextForTesting(0).hasPrefix("{\"id\":0,\"name\":\"row 0\""))
        }

        @Test func formatIncludesWhatWasTypedInExpandedRecords() async throws {
            let (_, window) = try open(Self.contents(clean: true))
            let list = try await list(window)
            window.expandRecord(line: 0)
            let record = try #require(list.expandedRecord(ofLine: 0))
            record.editor.textView.string = "{ \"typed\" : 1 }"
            record.editor.textView.didChangeText()
            await window.format()
            #expect(list.expandedLines.isEmpty)
            #expect(list.rowTextForTesting(0) == "{\"typed\":1}")
        }

        @Test func theListIsReadOnlyWhileFormatRuns() async throws {
            let (_, window) = try open(Self.contents(clean: true))
            let list = try await list(window)
            let running = Task { await window.format() }
            await Task.yield()
            if window.isFormattingForTesting {
                #expect(list.isReadOnly)
                #expect(!window.isAvailable(#selector(DocumentWindowController.delete(_:))))
            }
            await running.value
            #expect(!list.isReadOnly)
        }
```

- [ ] **Step 2: Run them to see them fail**

Run: `swift test --filter LargeJSONLTests 2>&1 | grep -E "error:|✘|Test run" | head`
Expected: compile errors (`commands`, `isFormattingForTesting`), then failures (Format is off in the list).

- [ ] **Step 3: Run a line change on the list**

In `DocumentWindowController.swift`:

1. Commands for the menus and the palette:

```swift
    /// The commands the window offers: the bundle's, or in the record list, those that work a line at a time.
    var commands: [BundleCommand] {
        if surface is RecordListView { return typeBundle?.commands.filter { $0.lineChange != nil } ?? [] }
        return bundle?.commands ?? []
    }
```

   `MainMenu.updateLanguageMenu` and `runCommand` use `window.commands` instead of `window.bundle?.commands`; so does `CommandPalette` wherever it lists `bundle?.commands` (search for it).

2. `format()` and `run(_:)` hand the list to a new method:

```swift
    func format() async {
        if surface is RecordListView {
            guard let expander = typeBundle?.recordExpander else { return }
            await changeEveryLine(actionName: "Format") { try expander.collapse($0) }
            return
        }
        // … the existing body
    }

    func run(_ command: BundleCommand) async {
        if surface is RecordListView {
            if let change = command.lineChange { await changeEveryLine(actionName: command.title, change) }
            return
        }
        await transform(actionName: command.title, selectionOnly: command.scope == .selection, command.run)
    }
```

3. The work itself:

```swift
    var isFormattingForTesting: Bool { lineWork != nil }

    /// Rewrites every line of the list with `change` in the background, without blank lines, into a new file, which
    /// the document then reads every line from, as one undo step. Expanded records go in as they would be saved, and
    /// go. While it runs the list is read-only and the status bar shows how far it has got. The first line `change`
    /// refuses is selected and its problem shown, and nothing changes; an expanded record that is invalid is too.
    private func changeEveryLine(actionName: String, _ change: @escaping @Sendable (String) throws -> String) async {
        guard let list = surface as? RecordListView, canChangeLines(in: list), let lines = source.lines else { return }
        var edits = source.lineEdits
        for (line, saved) in list.expandedSavedLines() { edits.set(line: line, to: saved) }
        if let problem = list.expandedLines.lazy.compactMap({ list.expandedRecord(ofLine: $0)?.problem }).first {
            showRecordProblem(problem)
            return
        }
        let document = LineDocument(lines: lines, edits: edits)
        let url = FileManager.default.temporaryDirectory.appending(path: "plainview-\(UUID().uuidString).jsonl")
        list.isReadOnly = true
        status.work = "\(actionName)…"
        let task = Task.detached(priority: .userInitiated) { [weak self] () -> Result<LineList, any Error> in
            defer { try? FileManager.default.removeItem(at: url) }
            return Result {
                let output = try LineTransform.write(document, to: url, progress: { share in
                    Task { @MainActor in self?.status.work = "\(actionName)… \(Int(share * 100))%" }
                }, isCancelled: { Task.isCancelled }, change: change)
                // Mapped from a clone, which is deleted, so the new lines live only as long as the document needs them.
                return LineList(file: try LineFile(cloneOf: url), starts: output.starts)
            }
        }
        lineWork = task
        let result = await task.value
        lineWork = nil
        list.isReadOnly = false
        status.work = nil
        guard surface === list, !isClosed else { return }
        switch result {
        case .success(let new):
            let count = source.lineEdits.count(in: lines)
            changeLines(LineMove(removed: [0..<count], inserted: [0..<new.count]), actionName: actionName) { _ in
                LineEdits.lines(of: new, replacing: lines)
            }
        case .failure(let failure as LineTransform.Failure):
            showRecordProblem(failure.diagnostic)
        case .failure(is CancellationError):
            break
        case .failure(let error):
            NSDocumentController.shared.presentError(error)
        }
    }
```

   Notes:
   - `changeLines` drops every expanded record (all lines are removed) after saving their lines into the undo value, so undo brings them back collapsed with what was typed.
   - `ExpandedRecordView.problem` is the record's current problem (stage 2); use the existing property name.
   - `stopWork()` (which `close()` and reloading call) cancels `lineWork`; the transform asks `Task.isCancelled` every 1,000 lines and stops.
   - If the document's lines change while it runs (they can't from the list, which is read-only, but a reload can), `stopWork()` has cancelled it.
   - `LineFile(cloneOf:)` maps a private clone; deleting `url` afterwards is fine.

4. `isAvailable(_:in:)`: `formatDocument(_:)` is available when `canChangeLines(in: list) && typeBundle?.recordExpander != nil`; expanding, collapsing, Delete and Add Record Below are off while `lineWork != nil` (`canChangeLines` covers Delete and Add; add `lineWork == nil` to the expand and collapse cases). The `MainMenu` Format item and command items go through `isAvailable` too (check `MainMenu.validateMenuItem`, and the palette's list of commands, which should leave commands out while they are off).

- [ ] **Step 4: Show progress**

In `StatusViews.swift`, `WindowStatus` gets `var work: String?` ("Work under way on every line, such as Format, with how far it has got."). The status bar shows `work`, when set, in place of `validity`, with a small `ProgressView().controlSize(.small)` before it.

- [ ] **Step 5: Run the tests**

Run: `swift test 2>&1 | grep -E "✘|Test run with|error:" | head`
Expected: all pass.

- [ ] **Step 6: Commit**

```bash
git add -A Sources Tests
git commit -m "feat: Format and Sort Keys in the record list, in the background, as one undo step

Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>"
```

---

### Task 8: README, results, and checks by hand

**Files:**
- Modify: `README.md`
- Create: `docs/superpowers/results/large-jsonl-stage3.md`

- [ ] **Step 1: README**

In the README's large JSONL section, replace the sentence saying deleting and adding rows, Format and Sort Keys aren't available yet with: rows can be deleted (Delete, or Edit > Delete) and a record added below the selection (View > Add Record Below, ⌘Return); Format and Sort Keys work on the whole file in the background, with progress in the status bar, as one undo step.

- [ ] **Step 2: Full test run**

Run: `swift test 2>&1 | grep -E "✘|Test run with|error:"`
Expected: every suite passes. Note the total.

- [ ] **Step 3: Checks by hand**

Build with `scripts/build-app.sh` and open a JSONL file of about 20 MB (generate one with blank lines and an invalid line, as stage 2 did). Check, and record pass or fail for each:

1. Select three rows (⌘-click) and press Delete: they go, the rows below move up, line numbers stay right, problem dots move with their lines.
2. ⌘Z brings them back; ⌘⇧Z deletes them again.
3. Wait a second after a delete: the file on disk has those lines gone and every other line byte for byte the same.
4. Undo after that save: the lines come back, and after the next save the file is the original again.
5. Delete an expanded record you changed; undo: the line comes back with your change, collapsed.
6. ⌘Return on a row: an empty record opens below it with the focus in it; type a record, Escape: it collapses into its own line. ⌘Z twice removes it.
7. ⌘Return then Escape without typing: a blank line with the blank-line warning.
8. Format on a file with an invalid line: the line is selected, its problem shown, nothing changes.
9. Fix it and Format: the status bar shows progress for a large file, the list is read-only while it runs, and then every line is compact and the blank lines are gone. One ⌘Z brings the file back.
10. Sort Keys from the JSONL menu and from the command palette.
11. Format with a record expanded and changed: the change is in the result.
12. Light and dark mode.

- [ ] **Step 4: Write the results**

Create `docs/superpowers/results/large-jsonl-stage3.md` with: what was built, the test total, each check by hand and its result, anything found and fixed, and known limits (deleting very many rows and undoing after a save keeps the old file mapped until the document closes; Format writes a second copy of the file to disk while the document is open).

- [ ] **Step 5: Commit**

```bash
git add README.md docs/superpowers/results/large-jsonl-stage3.md
git commit -m "docs: deleting and adding rows, Format and Sort Keys in large JSONL files

Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>"
```

---

## Decisions made while planning

- **Runs, not a dictionary.** Deleting and adding rows changes every later line's number, so changes are kept as the document's lines in order. A run of unchanged lines costs the same however long it is.
- **Undo keeps a whole value, made independent of the mapped file.** `absolute(in:)` turns the file's lines into lines of that exact list, which stays mapped as long as undo holds it. After a save, undo still reads the right text, and saving afterwards writes it back. Before a save, `relative(to:)` turns it back into the same changes, so the document is unedited again.
- **A save during which lines moved saves again.** Lining up the new file with a document whose lines moved while it was written would need every line traced through both. Instead the document keeps reading the old file (still mapped) and saves once more, which takes a fraction of a second.
- **Format reads from a new file, not from memory.** Its result is written to a temporary file, mapped from a clone and deleted, so neither Format nor its undo holds the file in memory. The design's "temporary folder" became nothing to clean up: the clone's disk space is freed when the document lets go of it.
- **Deleting, adding and Format wait for the scan to finish.** Lines added at the end before the scan ends would end up before lines found later.
- **Problems move instead of being found again**, unless a check is running, more problems exist than are kept, or many lines were added; then the whole file is checked again.
- **Added lines get the file's line ending.** The first line's ending, CRLF or LF. A line added after a last line without a break gives the file a final break.
- **An empty line expands as an empty record**, so Add Record Below can open one, and a record left empty collapses to a blank line (with the blank-line warning) rather than being refused.
- **Format includes what was typed in expanded records** instead of collapsing them first as a separate step: one undo step, and an invalid record stops it like an invalid line.

## Notes added after Task 1's review

- `linesSaved` passes `snapshot.lineEdits`, not `snapshot.edits`, to `left(afterWriting:over:to:)`, and `left` skips a line whose text is unchanged since the snapshot. Otherwise an expanded record's line comes back as a change after every save.
- `LineEdits.replace`/`set` need an existing line. Task 2 limits `randomFilesMatchASimpleWriter` to existing lines.
- Task 4: `savedEdits` must count document lines (`lineEdits.count(in: lines)`), not file lines, and `recheck(lines:)` after a fallback save must use moved line numbers. Task 6 tests saving a record added at the end of the file while it's expanded.
- Task 1's code review: origins became `LineOrigin?` (`.base(Int)` or `.list(LineList, Int)`) so undo values keep where a changed line came from; `replace` takes `original: String?`; `isAligned` guards the old writer and search until Task 2 replaces them; `left` checks that no line moved during the save. Task 2's writer reads a text segment's own ending through `origin.place(in:)`.
