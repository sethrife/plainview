# Large JSONL, Stage 1: Read-Only Record List — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Open JSONL files over 5 MB as a read-only list with one row per line: line numbers, JSON colors, error and warning dots, the type menu, copying rows, Find and Go to Line.

**Architecture:** `LineFile` maps the file into memory and finds line breaks; `LineList` holds the line starts found so far. `LineChecker` and `LineSearch` work over a `LineList` in the background. `RecordListView` is a third kind of `TextSurface`, next to `EditorView` and `LargeTextView`: an `NSTableView` that draws only visible rows. In this stage the document still loads its text as before. The list keeps that text in a hidden text view, so saving, reloading and the window's plumbing keep working unchanged, and reads the rows from the mapped file. Stage 2 stops loading the whole text.

**Tech Stack:** Swift 6.4, AppKit (`NSTableView`), Swift Testing, SwiftTreeSitter with tree-sitter-json.

**Spec:** `docs/superpowers/specs/2026-12-24-large-jsonl-design.md` (stage 1 of section "Stages").

---

## Background

- **Branch:** create one before Task 1, and check the commit email (it must be the repo's GitHub private address):

```bash
cd /Users/srife/Projects/Plainview
git switch -c large-jsonl-list
git config user.email   # 8890591+sethrife@users.noreply.github.com
```

- **Byte offsets vs UTF-16:** `LineFile`, `LineList` and their tests use byte offsets into the file. Everything that reaches a view or a `Diagnostic` uses UTF-16 offsets within one line's text, as in the rest of the app.
- **Lines:** a line ends at `\n`. A `\r` just before it is dropped from the line's text. The empty line after a final `\n` is not a row. A last line without `\n` is a row once scanning is done.
- **Only JSONL in UTF-8 or ASCII with LF or CRLF line endings** uses the list. `TextFile.decode` reports ASCII as `.utf8`. Anything else over 5 MB keeps `LargeTextView`.
- **Run tests** with `swift test --filter <name>`. The full suite is `swift test`; it must stay green after every task. Test names below are the ones to filter on.
- **Commit trailer:** end every commit message with `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`.

## Files

- Create `Sources/PlainviewKit/LineFile.swift`: `LineFile` (mapped bytes, line breaks) and `LineList` (line starts found so far, row text).
- Create `Sources/PlainviewKit/LineChecker.swift`: `LineProblem`, `LineChecker` (checks every line with a `RecordExpander`).
- Create `Sources/PlainviewKit/LineSearch.swift`: `LineMatch`, `LineSearch` (lines containing a string).
- Modify `Sources/PlainviewKit/LanguageBundle.swift`: `RecordExpander.blankLineWarning`.
- Modify `Sources/JSONBundle/JSONLLanguage.swift`: `JSONRecordExpander.blankLineWarning`.
- Create `Sources/PlainviewEditor/RowText.swift`: colors one row.
- Create `Sources/PlainviewEditor/RecordListView.swift`: the surface, its table and its rows.
- Create `Sources/PlainviewEditor/ListFindBar.swift`: the find bar.
- Modify `Sources/PlainviewEditor/TextSurface.swift`: `focusView` on `TextSurface`.
- Modify `Sources/PlainviewApp/DocumentWindowController.swift`, `StatusViews.swift`, `MainMenu.swift`, `README.md`.
- Tests: `Tests/PlainviewKitTests/LineFileTests.swift`, `LineCheckerTests.swift`, `LineSearchTests.swift`; `Tests/JSONBundleTests/JSONLTests.swift`; `Tests/PlainviewEditorTests/RecordListViewTests.swift`; `Tests/PlainviewAppTests/LargeJSONLTests.swift`.

---

### Task 1: `LineFile` and `LineList`

**Files:**
- Create: `Sources/PlainviewKit/LineFile.swift`
- Test: `Tests/PlainviewKitTests/LineFileTests.swift`

- [ ] **Step 1: Write the failing tests**

```swift
import Foundation
import Testing
@testable import PlainviewKit

struct LineFileTests {
    func list(_ bytes: [UInt8], chunk: Int = 3) throws -> LineList {
        var list = LineList(file: try LineFile(data: Data(bytes)))
        while list.scan(next: chunk) {}
        return list
    }

    func list(_ text: String, chunk: Int = 3) throws -> LineList { try list(Array(text.utf8), chunk: chunk) }

    func rows(_ list: LineList) -> [String] { (0..<list.count).map { list.text(ofLine: $0) } }

    @Test func linesEndAtLineFeedsAndDropCarriageReturns() throws {
        #expect(rows(try list("a\nbc\r\nd\n")) == ["a", "bc", "d"])
    }

    @Test func aLastLineWithoutABreakIsARow() throws {
        #expect(rows(try list("a\nb")) == ["a", "b"])
    }

    @Test func emptyFilesHaveNoRows() throws {
        #expect(try list("").count == 0)
    }

    @Test func blankLinesAreRows() throws {
        #expect(rows(try list("a\n\n\nb\n")) == ["a", "", "", "b"])
    }

    @Test func aByteOrderMarkIsSkipped() throws {
        let file = try LineFile(data: Data([0xEF, 0xBB, 0xBF] + Array("x\ny\n".utf8)))
        #expect(file.bodyStart == 3)
        var lines = LineList(file: file)
        lines.scanAll()
        #expect(rows(lines) == ["x", "y"])
    }

    @Test func linesAcrossScanChunksAreFound() throws {
        let text = (0..<50).map { "{\"n\":\($0)}" }.joined(separator: "\n") + "\n"
        for chunk in [1, 2, 7, 64, 1 << 20] {
            #expect(rows(try list(text, chunk: chunk)) == (0..<50).map { "{\"n\":\($0)}" })
        }
    }

    @Test func rowsGrowWhileScanning() throws {
        var lines = LineList(file: try LineFile(data: Data("aa\nbb\ncc".utf8)))
        #expect(lines.count == 0)
        lines.scan(next: 4)   // finds the break after "aa"
        #expect(lines.count == 1)
        #expect(!lines.isComplete)
        lines.scanAll()
        #expect(lines.isComplete)
        #expect(lines.count == 3)   // "cc" counts once scanning is done
    }

    @Test func textIsUTF8() throws {
        #expect(rows(try list("é\n日本\n")) == ["é", "日本"])
    }

    @Test func breaksCanComeFromElsewhere() throws {
        let file = try LineFile(data: Data("a\nb\nc\n".utf8))
        var lines = LineList(file: file)
        lines.add(file.lineBreaks(in: 0..<file.data.count), through: file.data.count)
        #expect(rows(lines) == ["a", "b", "c"])
    }

    @Test func mappedFilesWork() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "linefile-\(UUID().uuidString).jsonl")
        try Data("{}\n[]\n".utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        var lines = LineList(file: try LineFile(contentsOf: url))
        lines.scanAll()
        #expect(rows(lines) == ["{}", "[]"])
    }

    @Test func scanningIsFast() throws {
        let line = Array(String(repeating: "x", count: 99).utf8) + [0x0A]
        let data = Data((0..<1_000_000).flatMap { _ in line })   // 100 MB
        let file = try LineFile(data: data)
        let start = ContinuousClock.now
        var lines = LineList(file: file)
        lines.scanAll()
        #expect(lines.count == 1_000_000)
        #expect(ContinuousClock.now - start < .seconds(2))
    }
}
```

- [ ] **Step 2: Run them to see them fail**

Run: `swift test --filter LineFileTests`
Expected: build failure, `cannot find 'LineList' in scope`.

- [ ] **Step 3: Write the code**

```swift
import Foundation

/// A file of lines, mapped into memory instead of read. Lines end at `\n`.
public struct LineFile: Sendable {
    public enum Failure: Error, Equatable {
        /// Line starts are kept in 4 bytes.
        case tooLarge
    }

    /// The whole file. Indices start at 0.
    public let data: Data
    /// Where the text starts, after a UTF-8 byte order mark.
    public let bodyStart: Int

    public init(contentsOf url: URL) throws {
        try self.init(data: Data(contentsOf: url, options: .alwaysMapped))
    }

    public init(data: Data) throws {
        guard data.count < Int(UInt32.max) else { throw Failure.tooLarge }
        self.data = data.startIndex == 0 ? data : Data(data)
        bodyStart = self.data.starts(with: [0xEF, 0xBB, 0xBF]) ? 3 : 0
    }

    /// The offset just after each `\n` in `range`, which is kept within the body.
    public func lineBreaks(in range: Range<Int>) -> [UInt32] {
        let lower = max(range.lowerBound, bodyStart)
        let upper = min(range.upperBound, data.count)
        guard lower < upper else { return [] }
        var found: [UInt32] = []
        data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            guard let base = raw.baseAddress else { return }
            var index = lower
            while index < upper, let hit = memchr(base + index, 0x0A, upper - index) {
                let offset = base.distance(to: UnsafeRawPointer(hit))
                found.append(UInt32(offset + 1))
                index = offset + 1
            }
        }
        return found
    }
}

/// The lines of a `LineFile` found so far. Scanning adds line breaks in chunks, here or elsewhere.
public struct LineList: Sendable {
    public let file: LineFile
    /// The start of every line found so far. The first is the start of the body.
    public private(set) var starts: ContiguousArray<UInt32>
    /// How far scanning has got, in bytes.
    public private(set) var scanned: Int

    public init(file: LineFile) {
        self.file = file
        starts = [UInt32(file.bodyStart)]
        scanned = file.bodyStart
    }

    public var isComplete: Bool { scanned >= file.data.count }

    /// Adds line breaks found up to `end`, such as by a scan in the background.
    public mutating func add(_ breaks: [UInt32], through end: Int) {
        starts.append(contentsOf: breaks)
        scanned = max(scanned, min(end, file.data.count))
    }

    /// Scans the next `length` bytes. False when there was nothing left to scan.
    @discardableResult
    public mutating func scan(next length: Int) -> Bool {
        guard !isComplete else { return false }
        let end = min(scanned + length, file.data.count)
        add(file.lineBreaks(in: scanned..<end), through: end)
        return true
    }

    public mutating func scanAll() {
        while scan(next: 4 << 20) {}
    }

    /// Rows: every line ended by a break. Once scanning is done, also a last line without one,
    /// but not the empty line after a final break.
    public var count: Int {
        guard isComplete else { return starts.count - 1 }
        return Int(starts[starts.count - 1]) == file.data.count ? starts.count - 1 : starts.count
    }

    /// The bytes of a row, without `\n` or a `\r` before it.
    public func byteRange(ofLine line: Int) -> Range<Int> {
        let start = Int(starts[line])
        var end = line + 1 < starts.count ? Int(starts[line + 1]) - 1 : file.data.count
        if end > start, file.data[end - 1] == 0x0D { end -= 1 }
        return start..<end
    }

    public func text(ofLine line: Int) -> String {
        String(decoding: file.data[byteRange(ofLine: line)], as: UTF8.self)
    }
}
```

- [ ] **Step 4: Run the tests**

Run: `swift test --filter LineFileTests`
Expected: all 11 pass.

- [ ] **Step 5: Commit**

```bash
git add Sources/PlainviewKit/LineFile.swift Tests/PlainviewKitTests/LineFileTests.swift
git commit -m "feat: add LineFile and LineList for mapped line files"
```

---

### Task 2: `LineChecker` and the blank-line warning

**Files:**
- Modify: `Sources/PlainviewKit/LanguageBundle.swift` (the `RecordExpander` protocol and its extension)
- Modify: `Sources/JSONBundle/JSONLLanguage.swift` (`JSONRecordExpander`)
- Create: `Sources/PlainviewKit/LineChecker.swift`
- Test: `Tests/PlainviewKitTests/LineCheckerTests.swift`, `Tests/JSONBundleTests/JSONLTests.swift`

- [ ] **Step 1: Write the failing tests**

`Tests/PlainviewKitTests/LineCheckerTests.swift`:

```swift
import Foundation
import Testing
@testable import PlainviewKit

/// Valid when a line starts with "{". Warns about "!".
private struct FakeExpander: RecordExpander {
    var blankLineWarning: String? { "No blank lines." }
    func expand(_ line: String, options: FormatOptions) throws -> String { line }
    func collapse(_ text: String) throws -> String { text }
    func validate(_ text: String) -> [Diagnostic] {
        var found: [Diagnostic] = []
        if !text.hasPrefix("{") { found.append(Diagnostic(range: NSRange(location: 0, length: 1), message: "Expected {.")) }
        if let bang = text.firstIndex(of: "!") {
            found.append(Diagnostic(range: NSRange(location: text.utf16.distance(from: text.startIndex, to: bang), length: 1),
                                    severity: .warning, message: "Bang."))
        }
        return found
    }
}

struct LineCheckerTests {
    func check(_ text: String, every: Int = 20_000, progress: ((LineChecker.Result) -> Void)? = nil) throws -> LineChecker.Result {
        var lines = LineList(file: try LineFile(data: Data(text.utf8)))
        lines.scanAll()
        return LineChecker(expander: FakeExpander()).check(lines, every: every, progress: progress)
    }

    @Test func problemsNameTheirLine() throws {
        let result = try check("{}\nx\n{!}\n")
        #expect(result.problems == [
            LineProblem(line: 1, diagnostic: Diagnostic(range: NSRange(location: 0, length: 1), message: "Line 2: Expected {.")),
            LineProblem(line: 2, diagnostic: Diagnostic(range: NSRange(location: 1, length: 1), severity: .warning, message: "Line 3: Bang.")),
        ])
        #expect(result.errors == 1)
        #expect(result.warnings == 1)
    }

    @Test func blankLinesBetweenRecordsWarn() throws {
        let result = try check("{}\n\n  \n{}\n\n")
        #expect(result.problems.map(\.line) == [1, 2])
        #expect(result.problems.map(\.diagnostic.message) == ["Line 2: No blank lines.", "Line 3: No blank lines."])
        #expect(result.problems.allSatisfy { $0.diagnostic.severity == .warning })
    }

    @Test func blankLinesAtTheEndDoNotWarn() throws {
        #expect(try check("{}\n\n\n").problems.isEmpty)
    }

    @Test func eachKindIsCappedButCounted() throws {
        let text = String(repeating: "x!\n", count: LineChecker.maxEach + 5)
        let result = try check(text)
        #expect(result.errors == LineChecker.maxEach + 5)
        #expect(result.warnings == LineChecker.maxEach + 5)
        #expect(result.problems.count == 2 * LineChecker.maxEach)
    }

    @Test func progressIsReported() throws {
        var reports: [Int] = []
        _ = try check(String(repeating: "x\n", count: 25), every: 10) { reports.append($0.errors) }
        #expect(reports == [10, 20])
    }

    @Test func checkingStopsWhenCancelled() throws {
        var lines = LineList(file: try LineFile(data: Data(String(repeating: "x\n", count: 5000).utf8)))
        lines.scanAll()
        let result = LineChecker(expander: FakeExpander()).check(lines, isCancelled: { true })
        #expect(result.errors < 5000)
    }
}
```

Add to `Tests/JSONBundleTests/JSONLTests.swift`, inside the existing `@Suite struct`:

```swift
    @Test func theExpanderNamesBlankLines() throws {
        let expander = try #require(JSONLLanguage().recordExpander)
        #expect(expander.blankLineWarning == "JSONL doesn't allow blank lines.")
    }
```

- [ ] **Step 2: Run them to see them fail**

Run: `swift test --filter "LineCheckerTests|theExpanderNamesBlankLines"`
Expected: build failure, `cannot find 'LineChecker' in scope` and `value of type 'any RecordExpander' has no member 'blankLineWarning'`.

- [ ] **Step 3: Write the code**

In `Sources/PlainviewKit/LanguageBundle.swift`, add to `protocol RecordExpander` after `validate(_:)`:

```swift
    /// The warning for a blank line between records, or nil when blank lines are fine.
    var blankLineWarning: String? { get }
```

and add after the protocol:

```swift
extension RecordExpander {
    public var blankLineWarning: String? { nil }
}
```

In `Sources/JSONBundle/JSONLLanguage.swift`, add to `struct JSONRecordExpander`:

```swift
    var blankLineWarning: String? { "JSONL doesn't allow blank lines." }
```

and in `JSONLines.problems(in:)`, replace the literal message so the two never drift apart:

```swift
                        severity: .warning, message: "Line \(number + 1): \(JSONRecordExpander().blankLineWarning ?? "")"))
```

Create `Sources/PlainviewKit/LineChecker.swift`:

```swift
import Foundation

/// A problem on one line of a `LineList`. The range is in the line's text; the message starts with "Line N:".
public struct LineProblem: Sendable, Equatable {
    public let line: Int
    public let diagnostic: Diagnostic

    public init(line: Int, diagnostic: Diagnostic) {
        self.line = line
        self.diagnostic = diagnostic
    }
}

/// Checks every line of a `LineList` with a bundle's `RecordExpander`, for a list too large to check as one text.
public struct LineChecker: Sendable {
    /// The most errors, and separately the most warnings, kept, as in the editor.
    public static let maxEach = 1000

    public struct Result: Sendable, Equatable {
        /// In line order, with at most `maxEach` errors and `maxEach` warnings.
        public var problems: [LineProblem] = []
        /// Every error and warning found, including those not kept.
        public var errors = 0
        public var warnings = 0
    }

    public let expander: any RecordExpander

    public init(expander: any RecordExpander) { self.expander = expander }

    /// Checks lines in order. `progress` gets the result so far every `every` lines;
    /// `isCancelled` is asked every 1,000 lines.
    public func check(_ lines: LineList, every: Int = 20_000, isCancelled: () -> Bool = { false },
                      progress: ((Result) -> Void)? = nil) -> Result {
        var result = Result()
        // Blank lines are only a problem once a record follows them.
        var blanks: [Int] = []
        func add(_ problem: Diagnostic, line: Int) {
            if problem.severity == .error { result.errors += 1 } else { result.warnings += 1 }
            let kept = problem.severity == .error ? result.errors : result.warnings
            guard kept <= Self.maxEach else { return }
            result.problems.append(LineProblem(line: line, diagnostic: Diagnostic(
                range: problem.range, severity: problem.severity, message: "Line \(line + 1): \(problem.message)")))
        }
        for line in 0..<lines.count {
            if line % 1000 == 0, isCancelled() { break }
            if line > 0, line % every == 0 { progress?(result) }
            let text = lines.text(ofLine: line)
            if text.utf8.allSatisfy({ $0 == 0x20 || $0 == 0x09 || $0 == 0x0D }) {
                blanks.append(line)
                continue
            }
            if let warning = expander.blankLineWarning {
                for blank in blanks {
                    let length = max(1, lines.text(ofLine: blank).utf16.count)
                    add(Diagnostic(range: NSRange(location: 0, length: length), severity: .warning, message: warning), line: blank)
                }
            }
            blanks.removeAll()
            for problem in expander.validate(text) { add(problem, line: line) }
        }
        return result
    }
}
```

- [ ] **Step 4: Run the tests**

Run: `swift test --filter "LineCheckerTests|JSONLTests"`
Expected: all pass, including the existing JSONL tests.

- [ ] **Step 5: Commit**

```bash
git add Sources/PlainviewKit/LanguageBundle.swift Sources/PlainviewKit/LineChecker.swift Sources/JSONBundle/JSONLLanguage.swift Tests/PlainviewKitTests/LineCheckerTests.swift Tests/JSONBundleTests/JSONLTests.swift
git commit -m "feat: check every line of a large file with LineChecker"
```

---

### Task 3: `LineSearch`

**Files:**
- Create: `Sources/PlainviewKit/LineSearch.swift`
- Test: `Tests/PlainviewKitTests/LineSearchTests.swift`

- [ ] **Step 1: Write the failing tests**

```swift
import Foundation
import Testing
@testable import PlainviewKit

struct LineSearchTests {
    func lines(_ text: String) throws -> LineList {
        var lines = LineList(file: try LineFile(data: Data(text.utf8)))
        lines.scanAll()
        return lines
    }

    @Test func findsLinesIgnoringCase() throws {
        let found = LineSearch.lines(containing: "ada", in: try lines("{\"n\":\"Ada\"}\n{\"n\":\"Bo\"}\n[\"ADA\"]\n"))
        #expect(found == [LineMatch(line: 0, range: NSRange(location: 6, length: 3)),
                          LineMatch(line: 2, range: NSRange(location: 2, length: 3))])
    }

    @Test func rangesAreUTF16() throws {
        let found = LineSearch.lines(containing: "x", in: try lines("日本x\n"))
        #expect(found == [LineMatch(line: 0, range: NSRange(location: 2, length: 1))])
    }

    @Test func emptyQueriesFindNothing() throws {
        #expect(LineSearch.lines(containing: "", in: try lines("a\n")).isEmpty)
    }

    @Test func searchingStopsWhenCancelled() throws {
        let found = LineSearch.lines(containing: "a", in: try lines(String(repeating: "a\n", count: 5000)), isCancelled: { true })
        #expect(found.count < 5000)
    }
}
```

- [ ] **Step 2: Run them to see them fail**

Run: `swift test --filter LineSearchTests`
Expected: build failure, `cannot find 'LineSearch' in scope`.

- [ ] **Step 3: Write the code**

```swift
import Foundation

/// A line that contains what was searched for, with the UTF-16 range of the first match in its text.
public struct LineMatch: Sendable, Equatable {
    public let line: Int
    public let range: NSRange

    public init(line: Int, range: NSRange) {
        self.line = line
        self.range = range
    }
}

/// Finds lines of a `LineList` containing a string, ignoring case.
public enum LineSearch {
    /// Matching lines in order. `isCancelled` is asked every 1,000 lines.
    public static func lines(containing query: String, in lines: LineList,
                             isCancelled: () -> Bool = { false }) -> [LineMatch] {
        guard !query.isEmpty else { return [] }
        var found: [LineMatch] = []
        for line in 0..<lines.count {
            if line % 1000 == 0, isCancelled() { break }
            let text = lines.text(ofLine: line)
            if let match = text.range(of: query, options: .caseInsensitive) {
                found.append(LineMatch(line: line, range: NSRange(match, in: text)))
            }
        }
        return found
    }
}
```

- [ ] **Step 4: Run the tests**

Run: `swift test --filter LineSearchTests`
Expected: all 4 pass.

- [ ] **Step 5: Commit**

```bash
git add Sources/PlainviewKit/LineSearch.swift Tests/PlainviewKitTests/LineSearchTests.swift
git commit -m "feat: find lines in a large file with LineSearch"
```

---

### Task 4: Colored rows and the `RecordListView` surface

**Files:**
- Modify: `Sources/PlainviewEditor/TextSurface.swift`
- Create: `Sources/PlainviewEditor/RowText.swift`
- Create: `Sources/PlainviewEditor/RecordListView.swift`
- Test: `Tests/PlainviewEditorTests/RecordListViewTests.swift`

- [ ] **Step 1: Write the failing tests**

```swift
import AppKit
import Testing
import JSONBundle
import PlainviewKit
@testable import PlainviewEditor

@MainActor @Suite(.serialized) struct RecordListViewTests {
    let sample = "{\"a\":1}\n[2, \"x\"]\n\n{bad}\n"

    func makeList(_ text: String? = nil) throws -> RecordListView {
        let text = text ?? sample
        return RecordListView(file: try LineFile(data: Data(text.utf8)), text: text,
                              grammar: JSONLLanguage().grammar, font: .monospacedSystemFont(ofSize: 13, weight: .regular))
    }

    func scanned(_ list: RecordListView) async -> Bool {
        for _ in 0..<400 {
            if list.lines.isComplete { return true }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return false
    }

    func row(_ list: RecordListView, _ index: Int) throws -> RecordRow {
        try #require(list.tableView(list.tableView, viewFor: list.tableView.tableColumns.first, row: index) as? RecordRow)
    }

    @Test func rowsAreTheLinesOfTheFile() async throws {
        let list = try makeList()
        #expect(await scanned(list))
        #expect(list.numberOfRows(in: list.tableView) == 4)
        #expect(try row(list, 1).content.stringValue == "[2, \"x\"]")
        #expect(try row(list, 1).number.stringValue == "2")
    }

    @Test func rowsAreColoredAsJSON() async throws {
        let list = try makeList()
        #expect(await scanned(list))
        let text = try row(list, 0).content.attributedStringValue
        let key = text.attribute(.foregroundColor, at: 1, effectiveRange: nil) as? NSColor
        let brace = text.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor
        #expect(key != nil && key != brace)
    }

    @Test func longRowsAreCut() async throws {
        let long = "[\"" + String(repeating: "x", count: 5000) + "\"]\n"
        let list = try makeList(long)
        #expect(await scanned(list))
        let shown = try row(list, 0).content.stringValue
        #expect(shown.count == RowText.maxLength + 1)
        #expect(shown.hasSuffix("…"))
    }

    @Test func problemsShowADotAndAreRead() async throws {
        let list = try makeList()
        #expect(await scanned(list))
        list.problems = [3: Diagnostic(range: NSRange(location: 1, length: 1), message: "Line 4: Expected a key.")]
        let bad = try row(list, 3)
        #expect(!bad.dot.isHidden)
        #expect(bad.accessibilityLabel() == "Line 4: {bad}. Line 4: Expected a key.")
        #expect(try row(list, 0).dot.isHidden)
    }

    @Test func selectingALineReportsIt() async throws {
        let list = try makeList()
        #expect(await scanned(list))
        var selected: [Int?] = []
        list.onSelectLine = { selected.append($0) }
        list.select(line: 2)
        #expect(list.tableView.selectedRow == 2)
        #expect(list.selectedLine == 2)
        #expect(selected == [2])
        list.select(line: 99)   // past the end: the last row
        #expect(list.selectedLine == 3)
    }

    @Test func copyCopiesWholeLines() async throws {
        let list = try makeList()
        #expect(await scanned(list))
        list.tableView.selectRowIndexes(IndexSet([0, 1]), byExtendingSelection: false)
        #expect(list.copiedText() == "{\"a\":1}\n[2, \"x\"]")
    }

    @Test func theTextIsKeptForSavingAndTheListTakesFocus() throws {
        let list = try makeList()
        #expect(list.textView.string == sample)
        #expect(list.focusView === list.tableView)
    }

    @Test func scanningReportsTheFinishedList() async throws {
        let list = try makeList()
        var reported: LineList?
        list.onScanned = { reported = $0 }
        #expect(await scanned(list))
        try? await Task.sleep(for: .milliseconds(20))
        #expect(reported?.count == 4)
    }
}
```

- [ ] **Step 2: Run them to see them fail**

Run: `swift test --filter RecordListViewTests`
Expected: build failure, `cannot find 'RecordListView' in scope`.

- [ ] **Step 3: Write the code**

In `Sources/PlainviewEditor/TextSurface.swift`, add to `protocol TextSurface`:

```swift
    /// The view that takes keyboard focus. The text view, except for the record list.
    var focusView: NSView { get }
```

and after the protocol:

```swift
extension TextSurface {
    public var focusView: NSView { textView }
}
```

Create `Sources/PlainviewEditor/RowText.swift`:

```swift
import AppKit
import PlainviewKit

/// Colors one row of the record list.
enum RowText {
    /// Longer lines are cut, as the row cuts them anyway; this keeps parsing a huge record cheap.
    static let maxLength = 2000

    static func attributed(_ line: String, grammar: Grammar?, font: NSFont) -> NSAttributedString {
        let isCut = line.utf16.count > maxLength
        let text = isCut ? String(decoding: Array(line.utf16.prefix(maxLength)), as: UTF16.self) : line
        let result = NSMutableAttributedString(string: text, attributes: [.font: font, .foregroundColor: NSColor.textColor])
        if let grammar, let tree = SyntaxTree.parse(text, grammar: grammar) {
            for token in tree.tokens(in: NSRange(location: 0, length: result.length)) {
                result.addAttribute(.foregroundColor, value: TokenColors.color(for: token.kind), range: token.range)
            }
        }
        if isCut { result.append(NSAttributedString(string: "…", attributes: [.font: font, .foregroundColor: NSColor.secondaryLabelColor])) }
        return result
    }
}
```

Create `Sources/PlainviewEditor/RecordListView.swift`:

```swift
import AppKit
import PlainviewKit

/// A large line-based file, such as JSONL, as a list with one row per line. Read-only in this stage.
/// Rows are read from the mapped file. The document's text is kept in a text view that is never shown,
/// so saving and reloading work as for the other surfaces.
@MainActor
public final class RecordListView: NSObject, TextSurface, NSTableViewDataSource, NSTableViewDelegate {
    public let scrollView: NSScrollView
    public let textView: NSTextView
    public let tableView: RecordTable
    public var focusView: NSView { tableView }
    public private(set) var lines: LineList
    private let grammar: Grammar?
    private let cache = NSCache<NSNumber, NSAttributedString>()
    private var scanTask: Task<Void, Never>?

    public var font: NSFont {
        didSet {
            cache.removeAllObjects()
            tableView.rowHeight = Self.rowHeight(for: font)
            tableView.reloadData()
        }
    }

    /// The problem to show on each line: a dot, and the message for VoiceOver.
    public var problems: [Int: Diagnostic] = [:] { didSet { reloadVisibleRows() } }
    /// A match from Find, highlighted in its row.
    var highlight: LineMatch? { didSet { reloadVisibleRows() } }
    public var onSelectLine: ((Int?) -> Void)?
    /// Called once scanning has found every line.
    public var onScanned: ((LineList) -> Void)?

    public var selectedLine: Int? { tableView.selectedRow >= 0 ? tableView.selectedRow : nil }

    public init(file: LineFile, text: String, grammar: Grammar?, font: NSFont) {
        lines = LineList(file: file)
        self.grammar = grammar
        self.font = font
        textView = NSTextView(frame: .zero)
        textView.string = text
        textView.isEditable = false
        tableView = RecordTable()
        scrollView = NSScrollView(frame: NSRect(x: 0, y: 0, width: 700, height: 500))
        super.init()
        cache.countLimit = 5000

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("line"))
        column.resizingMask = .autoresizingMask
        tableView.addTableColumn(column)
        tableView.headerView = nil
        tableView.style = .plain
        tableView.intercellSpacing = .zero
        tableView.gridStyleMask = []
        tableView.backgroundColor = .textBackgroundColor
        tableView.allowsMultipleSelection = true
        tableView.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        tableView.rowHeight = Self.rowHeight(for: font)
        tableView.dataSource = self
        tableView.delegate = self
        tableView.copiedText = { [weak self] in self?.copiedText() ?? "" }
        scrollView.documentView = tableView
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        startScan()
    }

    /// Stops scanning, such as when the window replaces this surface.
    public func close() { scanTask?.cancel() }

    private static func rowHeight(for font: NSFont) -> CGFloat {
        ceil(font.ascender - font.descender + font.leading) + 4
    }

    // MARK: Scanning

    private func startScan() {
        let file = lines.file
        scanTask = Task { [weak self] in
            var offset = file.bodyStart
            while offset < file.data.count {
                let start = offset
                let end = min(start + (4 << 20), file.data.count)
                let breaks = await Task.detached(priority: .userInitiated) { file.lineBreaks(in: start..<end) }.value
                guard let self, !Task.isCancelled else { return }
                lines.add(breaks, through: end)
                tableView.noteNumberOfRowsChanged()
                offset = end
            }
            guard let self, !Task.isCancelled else { return }
            tableView.noteNumberOfRowsChanged()
            onScanned?(lines)
        }
    }

    // MARK: Rows

    public func numberOfRows(in tableView: NSTableView) -> Int { lines.count }

    public func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let cell = tableView.makeView(withIdentifier: RecordRow.identifier, owner: nil) as? RecordRow ?? RecordRow()
        var text = rowText(row)
        if let highlight, highlight.line == row, NSMaxRange(highlight.range) <= text.length {
            let marked = NSMutableAttributedString(attributedString: text)
            marked.addAttribute(.backgroundColor, value: NSColor.findHighlightColor, range: highlight.range)
            text = marked
        }
        cell.show(line: row, text: text, problem: problems[row])
        return cell
    }

    public func tableViewSelectionDidChange(_ notification: Notification) { onSelectLine?(selectedLine) }

    private func rowText(_ row: Int) -> NSAttributedString {
        if let cached = cache.object(forKey: row as NSNumber) { return cached }
        let made = RowText.attributed(lines.text(ofLine: row), grammar: grammar, font: font)
        cache.setObject(made, forKey: row as NSNumber)
        return made
    }

    private func reloadVisibleRows() {
        let visible = tableView.rows(in: tableView.visibleRect)
        guard visible.length > 0 else { return }
        tableView.reloadData(forRowIndexes: IndexSet(integersIn: visible.location..<NSMaxRange(visible)), columnIndexes: [0])
    }

    /// Selects a line, or the last row past the end, and scrolls to it.
    public func select(line: Int) {
        guard lines.count > 0 else { return }
        let row = min(max(0, line), lines.count - 1)
        tableView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        tableView.scrollRowToVisible(row)
    }

    /// The selected lines as they are in the file, one per line.
    public func copiedText() -> String {
        tableView.selectedRowIndexes.map { lines.text(ofLine: $0) }.joined(separator: "\n")
    }
}

/// The table, which copies whole lines and handles the Find menu for the list.
public final class RecordTable: NSTableView, NSMenuItemValidation {
    var copiedText: (() -> String)?
    /// Set by the list in Task 5. Find, Find Next and Find Previous.
    var onFind: ((NSTextFinder.Action) -> Void)?
    static let findActions: [NSTextFinder.Action] = [.showFindInterface, .nextMatch, .previousMatch]

    @objc func copy(_ sender: Any?) {
        guard !selectedRowIndexes.isEmpty, let text = copiedText?() else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    // NSResponder declares this; text views handle it themselves, the table hands it to the list.
    public override func performTextFinderAction(_ sender: Any?) {
        guard let item = sender as? NSValidatedUserInterfaceItem, let action = NSTextFinder.Action(rawValue: item.tag),
              Self.findActions.contains(action) else { return }
        onFind?(action)
    }

    // If the compiler reports that NSTableView already has this method, mark it `override` and
    // return `super.validateMenuItem(item)` in the default case.
    public func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(copy(_:)): !selectedRowIndexes.isEmpty
        case #selector(performTextFinderAction(_:)):
            onFind != nil && NSTextFinder.Action(rawValue: item.tag).map(Self.findActions.contains) == true
        default: true
        }
    }
}

/// One row: the problem dot, the line number and the colored line, laid out like the editor's gutter.
public final class RecordRow: NSTableCellView {
    static let identifier = NSUserInterfaceItemIdentifier("RecordRow")
    let number = NSTextField(labelWithString: "")
    let content = NSTextField(labelWithString: "")
    let dot = NSView()

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 700, height: 20))
        identifier = Self.identifier
        number.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        number.textColor = .tertiaryLabelColor
        number.alignment = .right
        content.lineBreakMode = .byTruncatingTail
        content.cell?.truncatesLastVisibleLine = true
        content.maximumNumberOfLines = 1
        dot.wantsLayer = true
        dot.layer?.cornerRadius = 3
        for view in [number, content, dot] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        // The same places as in the editor's gutter: dot at 4, numbers ending at 34, text from 56.
        NSLayoutConstraint.activate([
            dot.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            dot.centerYAnchor.constraint(equalTo: centerYAnchor),
            dot.widthAnchor.constraint(equalToConstant: 6),
            dot.heightAnchor.constraint(equalToConstant: 6),
            number.trailingAnchor.constraint(equalTo: leadingAnchor, constant: 34),
            number.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            number.centerYAnchor.constraint(equalTo: centerYAnchor),
            content.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 56),
            content.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            content.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not supported") }

    func show(line: Int, text: NSAttributedString, problem: Diagnostic?) {
        number.stringValue = "\(line + 1)"
        content.attributedStringValue = text
        dot.isHidden = problem == nil
        dot.layer?.backgroundColor = (problem?.severity == .error ? NSColor.systemRed : NSColor.systemOrange).cgColor
        setAccessibilityLabel("Line \(line + 1): \(text.string)" + (problem.map { ". \($0.message)" } ?? ""))
    }
}
```

- [ ] **Step 4: Run the tests**

Run: `swift test --filter RecordListViewTests`
Expected: all 8 pass. Then `swift test --filter PlainviewEditorTests` to check the `focusView` default didn't break the other surfaces.

- [ ] **Step 5: Commit**

```bash
git add Sources/PlainviewEditor/TextSurface.swift Sources/PlainviewEditor/RowText.swift Sources/PlainviewEditor/RecordListView.swift Tests/PlainviewEditorTests/RecordListViewTests.swift
git commit -m "feat: add RecordListView, a read-only list of a large file's lines"
```

---

### Task 5: Find in the list

**Files:**
- Create: `Sources/PlainviewEditor/ListFindBar.swift`
- Modify: `Sources/PlainviewEditor/RecordListView.swift`
- Test: `Tests/PlainviewEditorTests/RecordListViewTests.swift`

- [ ] **Step 1: Write the failing tests**

Add to `RecordListViewTests`:

```swift
    @Test func findCountsLinesAndJumpsBetweenThem() async throws {
        let list = try makeList("{\"n\":\"Ada\"}\n{\"n\":\"Bo\"}\n[\"ada\"]\n")
        #expect(await scanned(list))
        list.showFind()
        #expect(list.scrollView.isFindBarVisible)
        await list.find("ADA")
        #expect(list.findBar.count.stringValue == "2 lines")
        #expect(list.selectedLine == 0)
        #expect(list.highlight == LineMatch(line: 0, range: NSRange(location: 6, length: 3)))
        list.findNext()
        #expect(list.selectedLine == 2)
        list.findNext()
        #expect(list.selectedLine == 0)   // wraps
        list.findPrevious()
        #expect(list.selectedLine == 2)
    }

    @Test func findReportsNothingFound() async throws {
        let list = try makeList()
        #expect(await scanned(list))
        list.showFind()
        await list.find("zzz")
        #expect(list.findBar.count.stringValue == "Not found")
        #expect(list.highlight == nil)
    }

    @Test func closingFindRemovesTheHighlight() async throws {
        let list = try makeList()
        #expect(await scanned(list))
        list.showFind()
        await list.find("bad")
        #expect(list.highlight != nil)
        list.hideFind()
        #expect(!list.scrollView.isFindBarVisible)
        #expect(list.highlight == nil)
    }

    @Test func theFindMenuWorksInTheTable() async throws {
        let list = try makeList()
        #expect(await scanned(list))
        func item(_ action: NSTextFinder.Action) -> NSMenuItem {
            let item = NSMenuItem(title: "", action: #selector(NSResponder.performTextFinderAction(_:)), keyEquivalent: "")
            item.tag = action.rawValue
            return item
        }
        #expect(list.tableView.validateMenuItem(item(.showFindInterface)))
        #expect(list.tableView.validateMenuItem(item(.nextMatch)))
        #expect(!list.tableView.validateMenuItem(item(.showReplaceInterface)))
        list.tableView.performTextFinderAction(item(.showFindInterface))
        #expect(list.scrollView.isFindBarVisible)
    }

    @Test func theMatchIsHighlightedInItsRow() async throws {
        let list = try makeList()
        #expect(await scanned(list))
        list.showFind()
        await list.find("bad")
        let text = try row(list, 3).content.attributedStringValue
        #expect(text.attribute(.backgroundColor, at: 1, effectiveRange: nil) != nil)
        #expect(text.attribute(.backgroundColor, at: 0, effectiveRange: nil) == nil)
    }
```

- [ ] **Step 2: Run them to see them fail**

Run: `swift test --filter RecordListViewTests`
Expected: build failure, `value of type 'RecordListView' has no member 'showFind'`.

- [ ] **Step 3: Write the code**

Create `Sources/PlainviewEditor/ListFindBar.swift`:

```swift
import AppKit

/// The record list's find bar: a search field, how many lines match, Previous, Next and Done.
/// The standard find bar only works with text views.
@MainActor
final class ListFindBar: NSView, NSSearchFieldDelegate {
    let field = NSSearchField()
    let count = NSTextField(labelWithString: "")
    private let steps = NSSegmentedControl()
    private let done = NSButton(title: "Done", target: nil, action: nil)
    var onChange: ((String) -> Void)?
    var onNext: (() -> Void)?
    var onPrevious: (() -> Void)?
    var onDone: (() -> Void)?

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 700, height: 32))
        field.placeholderString = "Find"
        field.delegate = self
        count.textColor = .secondaryLabelColor
        count.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        steps.segmentCount = 2
        steps.trackingMode = .momentary
        steps.setImage(NSImage(systemSymbolName: "chevron.left", accessibilityDescription: "Previous"), forSegment: 0)
        steps.setImage(NSImage(systemSymbolName: "chevron.right", accessibilityDescription: "Next"), forSegment: 1)
        steps.target = self
        steps.action = #selector(step(_:))
        done.bezelStyle = .push
        done.controlSize = .small
        done.target = self
        done.action = #selector(close(_:))
        let row = NSStackView(views: [field, count, steps, done])
        row.edgeInsets = NSEdgeInsets(top: 4, left: 8, bottom: 4, right: 8)
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor), row.trailingAnchor.constraint(equalTo: trailingAnchor),
            row.topAnchor.constraint(equalTo: topAnchor), row.bottomAnchor.constraint(equalTo: bottomAnchor),
            field.widthAnchor.constraint(greaterThanOrEqualToConstant: 200),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not supported") }

    func controlTextDidChange(_ notification: Notification) { onChange?(field.stringValue) }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)): onNext?()
        case #selector(NSResponder.cancelOperation(_:)): onDone?()
        default: return false
        }
        return true
    }

    @objc private func step(_ sender: NSSegmentedControl) {
        if sender.selectedSegment == 0 { onPrevious?() } else { onNext?() }
    }

    @objc private func close(_ sender: Any?) { onDone?() }
}
```

In `Sources/PlainviewEditor/RecordListView.swift`, add these properties after `onScanned`:

```swift
    private(set) lazy var findBar = makeFindBar()
    private var matches: [LineMatch] = []
    private var searchTask: Task<[LineMatch], Never>?
    private var pendingSearch: Task<Void, Never>?
```

In `init`, after `tableView.copiedText = ...`, add `connectFindMenu()`.

In `startScan()`, after `onScanned?(lines)`, search again when Find is open, since only the lines found so far were searched:

```swift
            if scrollView.isFindBarVisible, !findBar.field.stringValue.isEmpty { await find(findBar.field.stringValue) }
```

and add this section before `// MARK: Rows`:

```swift
    // MARK: Find

    private func makeFindBar() -> ListFindBar {
        let bar = ListFindBar()
        bar.onChange = { [weak self] query in
            self?.pendingSearch?.cancel()
            self?.pendingSearch = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(200))
                guard !Task.isCancelled else { return }
                await self?.find(query)
            }
        }
        bar.onNext = { [weak self] in self?.findNext() }
        bar.onPrevious = { [weak self] in self?.findPrevious() }
        bar.onDone = { [weak self] in self?.hideFind() }
        return bar
    }

    /// Connects the Find menu, through the table. Called from `init`.
    private func connectFindMenu() {
        tableView.onFind = { [weak self] action in
            switch action {
            case .showFindInterface: self?.showFind()
            case .nextMatch: self?.findNext()
            case .previousMatch: self?.findPrevious()
            default: break
            }
        }
    }

    public func showFind() {
        scrollView.findBarView = findBar
        scrollView.isFindBarVisible = true
        tableView.window?.makeFirstResponder(findBar.field)
    }

    public func hideFind() {
        scrollView.isFindBarVisible = false
        highlight = nil
        tableView.window?.makeFirstResponder(tableView)
    }

    /// Searches every line found so far in the background, then selects the first match after the selection.
    public func find(_ query: String) async {
        searchTask?.cancel()
        guard !query.isEmpty else {
            matches = []
            highlight = nil
            findBar.count.stringValue = ""
            return
        }
        findBar.count.stringValue = "Searching…"
        let lines = self.lines
        let task = Task.detached(priority: .userInitiated) {
            LineSearch.lines(containing: query, in: lines, isCancelled: { Task.isCancelled })
        }
        searchTask = task
        let found = await task.value
        guard !task.isCancelled else { return }
        matches = found
        findBar.count.stringValue = found.isEmpty ? "Not found" : found.count == 1 ? "1 line" : "\(found.count) lines"
        if found.isEmpty { highlight = nil } else { findNext() }
    }

    public func findNext() {
        let current = selectedLine ?? -1
        guard let match = matches.first(where: { $0.line > current }) ?? matches.first else { return NSSound.beep() }
        show(match)
    }

    public func findPrevious() {
        let current = selectedLine ?? Int.max
        guard let match = matches.last(where: { $0.line < current }) ?? matches.last else { return NSSound.beep() }
        show(match)
    }

    private func show(_ match: LineMatch) {
        highlight = match
        select(line: match.line)
    }
```

`findNext()` starts from the selection, so the first search selects the first match at or after the top when nothing is selected. In `findCountsLinesAndJumpsBetweenThem` nothing is selected before the search, so it selects line 0.

- [ ] **Step 4: Run the tests**

Run: `swift test --filter RecordListViewTests`
Expected: all 13 pass.

- [ ] **Step 5: Commit**

```bash
git add Sources/PlainviewEditor/ListFindBar.swift Sources/PlainviewEditor/RecordListView.swift Tests/PlainviewEditorTests/RecordListViewTests.swift
git commit -m "feat: find lines in the record list"
```

---

### Task 6: Open large JSONL files as a list

**Files:**
- Modify: `Sources/PlainviewApp/DocumentWindowController.swift`
- Modify: `Sources/PlainviewApp/StatusViews.swift`
- Modify: `Sources/PlainviewApp/MainMenu.swift` (`updateLanguageMenu`)
- Test: `Tests/PlainviewAppTests/LargeJSONLTests.swift`

- [ ] **Step 1: Write the failing tests**

```swift
import AppKit
import Testing
import PlainviewEditor
import PlainviewKit
@testable import PlainviewApp

extension AppTests {
    @MainActor @Suite(.serialized) final class LargeJSONLTests {
        let folder = FileManager.default.temporaryDirectory
            .appending(path: "plainview-large-\(UUID().uuidString)").resolvingSymlinksInPath()
        /// Enough 90-byte records to pass the 5 MB limit.
        static let recordCount = DocumentWindowController.largeFileLimit / 90 + 100

        init() throws {
            _ = testController
            AppSettings.shared.disabledBundles = []
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }

        deinit { try? FileManager.default.removeItem(at: folder) }

        /// About 90 bytes, so the file passes 5 MB with few records.
        static func record(_ n: Int) -> String {
            "{\"id\":\(n),\"name\":\"row \(n)\",\"pad\":\"" + String(repeating: "x", count: 60) + "\"}"
        }

        /// Records with a blank line 3 and an invalid line 5, unless `clean`.
        static func contents(clean: Bool = false) -> String {
            var lines = (0..<recordCount).map(record)
            if !clean {
                lines[2] = ""
                lines[4] = "{bad}"
            }
            return lines.joined(separator: "\n") + "\n"
        }

        func open(_ data: Data, name: String = "big.jsonl") throws -> (Document, DocumentWindowController) {
            let url = folder.appending(path: name)
            try data.write(to: url)
            let document = try Document(contentsOf: url, ofType: "public.data")
            testController.addDocument(document)
            document.makeWindowControllers()
            let window = try #require(document.windowControllers.first as? DocumentWindowController)
            return (document, window)
        }

        func open(_ text: String = LargeJSONLTests.contents(), name: String = "big.jsonl") throws -> (Document, DocumentWindowController) {
            try open(Data(text.utf8), name: name)
        }

        func waitUntil(_ condition: () -> Bool) async -> Bool {
            for _ in 0..<1000 {
                if condition() { return true }
                try? await Task.sleep(for: .milliseconds(10))
            }
            return false
        }

        @Test func largeJSONLOpensAsAList() async throws {
            let (_, window) = try open()
            let list = try #require(window.surface as? RecordListView)
            #expect(await waitUntil { list.lines.isComplete })
            #expect(list.lines.count == Self.recordCount)
            #expect(window.status.typeID == "jsonl")
            #expect(!window.status.isLarge)
            #expect(window.bundle == nil)   // no Format or commands in this stage
            #expect(window.typeBundle?.info.id == "jsonl")
        }

        @Test func problemsAreFoundAndCounted() async throws {
            let (_, window) = try open()
            let list = try #require(window.surface as? RecordListView)
            #expect(await waitUntil { window.status.totalProblems == 2 })
            #expect(list.problems[2]?.severity == .warning)
            #expect(list.problems[4]?.severity == .error)
            #expect(window.status.validity?.hasPrefix("2 problems. Line 5:") == true)
        }

        @Test func theFirstProblemCanBeShown() async throws {
            let (_, window) = try open()
            let list = try #require(window.surface as? RecordListView)
            #expect(await waitUntil { window.status.totalProblems == 2 })
            window.showFirstProblemForTesting()
            #expect(list.selectedLine == 4)
            #expect(window.status.line == 5)
        }

        @Test func theTypeCanChangeBothWays() async throws {
            let (document, window) = try open()
            document.chooseType(Document.plainTextID)
            #expect(window.surface is LargeTextView)
            #expect(window.status.totalProblems == nil)
            document.chooseType("jsonl")
            #expect(window.surface is RecordListView)
        }

        @Test func otherLargeFilesKeepTheSimplifiedView() throws {
            #expect(try open(Self.contents(clean: true), name: "big.txt").1.surface is LargeTextView)
            var utf16 = Data([0xFF, 0xFE])
            utf16.append(Self.contents(clean: true).data(using: .utf16LittleEndian)!)
            #expect(try open(utf16, name: "wide.jsonl").1.surface is LargeTextView)
        }

        @Test func crlfFilesUseTheList() async throws {
            let (_, window) = try open(Self.contents(clean: true).replacingOccurrences(of: "\n", with: "\r\n"))
            let list = try #require(window.surface as? RecordListView)
            #expect(await waitUntil { list.lines.isComplete })
            #expect(list.lines.text(ofLine: 0) == Self.record(0))
        }

        @Test func smallJSONLKeepsTheEditor() throws {
            #expect(try open("{\"a\":1}\n", name: "small.jsonl").1.surface is EditorView)
        }

        @Test func reloadingKeepsTheList() async throws {
            let (document, window) = try open()
            try await Task.sleep(for: .milliseconds(50))
            try Data(Self.contents(clean: true).utf8).write(to: try #require(document.fileURL))
            document.checkDisk()
            let list = try #require(window.surface as? RecordListView)
            #expect(await waitUntil { list.lines.isComplete })
            #expect(list.lines.text(ofLine: 4) == Self.record(4))
        }
    }
}
```

- [ ] **Step 2: Run them to see them fail**

Run: `swift test --filter LargeJSONLTests`
Expected: build failure, `cannot find type 'RecordListView'`-style errors for `typeBundle`, `totalProblems`, `status.line` and `showFirstProblemForTesting`.

- [ ] **Step 3: Write the code**

In `Sources/PlainviewApp/StatusViews.swift`, add to `WindowStatus` after `position`:

```swift
    /// The selected line in the record list, which has no column.
    var line: Int?
    /// Every problem found, when more were found than are kept in `diagnostics`.
    var totalProblems: Int?
```

change `validity` to count every problem:

```swift
    var validity: String? {
        guard let diagnostics else { return nil }
        guard let first = diagnostics.first(where: { $0.severity == .error }) ?? diagnostics.first else { return "Valid" }
        let count = totalProblems ?? diagnostics.count
        return count == 1 ? first.message : "\(count) problems. \(first.message)"
    }
```

and in `StatusBar.body`, after the `position` line:

```swift
            if status.position == nil, let line = status.line { Text("Line \(line)") }
```

In `Sources/PlainviewApp/DocumentWindowController.swift`:

1. Add after `recordEditor`:

```swift
    /// The record list's problems, in line order.
    private var lineProblems: [LineProblem] = []
```

2. In `init`, replace `surface = Self.makeSurface(text: document.text)` with:

```swift
        surface = Self.makeSurface(for: document, text: document.text, font: settings.font)
```

3. Replace `makeSurface(text:)` with:

```swift
    private enum SurfaceKind { case editor, list, simplified }

    /// Small files get the editor. Large JSONL in UTF-8 or ASCII with LF or CRLF gets the record list,
    /// and other large files the simplified view.
    private static func surfaceKind(for document: Document, length: Int) -> SurfaceKind {
        guard length > largeFileLimit else { return .editor }
        let format = document.format
        guard document.bundle?.recordExpander != nil, document.fileURL != nil, format.encoding == .utf8,
              format.lineEnding == .lf || format.lineEnding == .crlf else { return .simplified }
        return .list
    }

    private static func makeSurface(for document: Document, text: String, font: NSFont) -> any TextSurface {
        switch surfaceKind(for: document, length: text.utf16.count) {
        case .editor:
            return EditorView(text: text)
        case .list:
            if let url = document.fileURL, let file = try? LineFile(contentsOf: url) {
                return RecordListView(file: file, text: text, grammar: document.bundle?.grammar, font: font)
            }
            return LargeTextView(text: text)
        case .simplified:
            return LargeTextView(text: text)
        }
    }

    private var currentKind: SurfaceKind {
        surface is EditorView ? .editor : surface is RecordListView ? .list : .simplified
    }

    /// Swaps in a new editing area for `text`, such as after a reload or a change of type.
    private func replaceSurface(text: String) {
        NotificationCenter.default.removeObserver(self, name: nil, object: surface.textView)
        NotificationCenter.default.removeObserver(self, name: nil, object: surface.textView.textStorage)
        (surface as? RecordListView)?.close()
        validation?.cancel()
        lineProblems = []
        status.diagnostics = nil
        status.totalProblems = nil
        let index = stack.arrangedSubviews.firstIndex(of: surface.scrollView) ?? 1
        // Resign the old text view first, so nothing such as Writing Tools keeps working on it once it's gone.
        window?.makeFirstResponder(nil)
        surface.scrollView.removeFromSuperview()
        surface = Self.makeSurface(for: source, text: text, font: settings.font)
        stack.insertArrangedSubview(surface.scrollView, at: index)
        connectSurface()
    }

    /// Settings for the text view, or just the font for the record list, whose rows never wrap.
    private func applySettings() {
        if let list = surface as? RecordListView {
            list.font = settings.font
        } else {
            settings.apply(to: surface.textView, in: surface.scrollView)
        }
    }
```

4. In `reload()`, replace everything from `if (surface is LargeTextView) == ...` through the end of the `else` block with:

```swift
        if Self.surfaceKind(for: source, length: text.utf16.count) == currentKind, !(surface is RecordListView) {
            surface.textView.string = text
            recordEditor?.reset()
        } else {
            // The record list maps the file, so it starts again from the new file.
            replaceSurface(text: text)
        }
```

and in `reload()` and in `observeSettings()`, replace `settings.apply(to: surface.textView, in: surface.scrollView)` (and `self.settings.apply(to: self.surface.textView, in: self.surface.scrollView)`) with `applySettings()` (`self.applySettings()`).

5. In `connectSurface()`, add after the `if let editor = surface as? EditorView { ... } else { recordEditor = nil }` block:

```swift
        if let list = surface as? RecordListView {
            list.onSelectLine = { [weak self] _ in self?.refreshPosition() }
            list.onScanned = { [weak self] lines in self?.checkLines(lines) }
        }
```

replace `settings.apply(to: textView, in: surface.scrollView)` with `applySettings()`, and replace the last two lines with:

```swift
        window?.initialFirstResponder = surface.focusView
        window?.makeFirstResponder(surface.focusView)
```

6. Add after the `bundle` property:

```swift
    /// The file type shown, including for the record list, which has none of the language features yet.
    var typeBundle: (any LanguageBundle)? { surface is LargeTextView ? nil : source.bundle }
```

7. In `applyType()`, replace the first line and add the surface check:

```swift
        status.typeID = typeBundle?.info.id ?? Document.plainTextID
        // A large file switches between the record list and the simplified view when its type changes.
        let wanted = Self.surfaceKind(for: source, length: surface.textView.string.utf16.count)
        if currentKind != .editor, wanted != currentKind {
            replaceSurface(text: surface.textView.string)
            status.typeID = typeBundle?.info.id ?? Document.plainTextID
        }
```

8. Add after `validate()`:

```swift
    /// Checks every line of the record list in the background, showing problems as they are found.
    private func checkLines(_ lines: LineList) {
        validation?.cancel()
        guard let expander = typeBundle?.recordExpander, let list = surface as? RecordListView else { return }
        let checker = LineChecker(expander: expander)
        validation = Task { [weak self] in
            let results = AsyncStream<LineChecker.Result> { continuation in
                let work = Task.detached(priority: .utility) {
                    let final = checker.check(lines, isCancelled: { Task.isCancelled }) { continuation.yield($0) }
                    continuation.yield(final)
                    continuation.finish()
                }
                continuation.onTermination = { _ in work.cancel() }
            }
            for await result in results {
                guard let self, !Task.isCancelled else { return }
                show(result, in: list)
            }
        }
    }

    private func show(_ result: LineChecker.Result, in list: RecordListView) {
        lineProblems = result.problems
        var byLine: [Int: Diagnostic] = [:]
        for problem in result.problems where byLine[problem.line]?.severity != .error {
            byLine[problem.line] = problem.diagnostic
        }
        list.problems = byLine
        status.diagnostics = result.problems.map(\.diagnostic)
        status.totalProblems = result.errors + result.warnings
    }
```

9. At the start of `showFirstProblem()`:

```swift
        if let list = surface as? RecordListView {
            guard let first = lineProblems.first(where: { $0.diagnostic.severity == .error }) ?? lineProblems.first else { return }
            list.select(line: first.line)
            window?.makeFirstResponder(list.tableView)
            return
        }
```

and add after it, for tests:

```swift
    func showFirstProblemForTesting() { showFirstProblem() }
```

10. In `refreshPosition()`, at the start:

```swift
        if let list = surface as? RecordListView {
            status.position = nil
            status.line = list.selectedLine.map { $0 + 1 }
            return
        }
        status.line = nil
```

In `Sources/PlainviewApp/MainMenu.swift`, in `updateLanguageMenu(for:)`, name the menu after the shown type and take commands only from the language features:

```swift
    func updateLanguageMenu(for window: DocumentWindowController? = nil) {
        let window = window ?? currentWindow
        languageMenu.title = window?.typeBundle?.info.name ?? "Plain Text"
        languageItem.title = languageMenu.title
        languageMenu.removeAllItems()
        item(languageMenu, "Format", #selector(format(_:)), "F", target: self)
        guard let commands = window?.bundle?.commands, !commands.isEmpty else { return }
```

(The rest of the function is unchanged.)

- [ ] **Step 4: Run the tests**

Run: `swift test --filter LargeJSONLTests`
Expected: all 8 pass. Then run `swift test` and expect the whole suite to pass.

- [ ] **Step 5: Commit**

```bash
git add Sources/PlainviewApp/DocumentWindowController.swift Sources/PlainviewApp/StatusViews.swift Sources/PlainviewApp/MainMenu.swift Tests/PlainviewAppTests/LargeJSONLTests.swift
git commit -m "feat: open JSONL files over 5 MB as a record list"
```

---

### Task 7: Go to Line

**Files:**
- Modify: `Sources/PlainviewApp/DocumentWindowController.swift`
- Modify: `Sources/PlainviewApp/MainMenu.swift` (`editMenu`)
- Modify: `README.md`
- Test: `Tests/PlainviewAppTests/LargeJSONLTests.swift`, `Tests/PlainviewAppTests/LanguageTests.swift`

- [ ] **Step 1: Write the failing tests**

Add to `LargeJSONLTests`:

```swift
        @Test func goToLineSelectsTheRow() async throws {
            let (_, window) = try open()
            let list = try #require(window.surface as? RecordListView)
            #expect(await waitUntil { list.lines.isComplete })
            window.go(toLine: 500)
            #expect(list.selectedLine == 499)
            #expect(window.status.line == 500)
        }
```

Add to `LanguageTests` (the small-file editor), inside the class:

```swift
        @Test func goToLineMovesTheCaretInTheEditor() throws {
            let (_, window) = try open("[1]\n[2]\n[3]\n", name: "a.jsonl")
            window.go(toLine: 3)
            #expect(window.surface.textView.selectedRange().location == 8)
            #expect(window.status.position?.line == 3)
        }

        @Test func goToLineCountsFileLinesPastExpandedRecords() throws {
            let (_, window) = try open("[1]\n{\"b\": 2}\n[3]\n", name: "a.jsonl")
            expandSecondLine(window)
            window.go(toLine: 3)
            #expect(window.status.position?.line == 3)
        }
```


- [ ] **Step 2: Run them to see them fail**

Run: `swift test --filter "LargeJSONLTests|goToLine"`
Expected: build failure, `value of type 'DocumentWindowController' has no member 'go(toLine:)'`.

- [ ] **Step 3: Write the code**

In `DocumentWindowController.swift`, add before `// MARK: Status`:

```swift
    // MARK: Go to Line

    @objc func goToLine(_ sender: Any?) {
        guard let window else { return }
        let alert = NSAlert()
        alert.messageText = "Go to Line"
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 200, height: 24))
        field.placeholderString = "Line number"
        alert.accessoryView = field
        alert.addButton(withTitle: "Go")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertFirstButtonReturn, let number = Int(field.stringValue.trimmingCharacters(in: .whitespaces)),
                  number > 0 else { return }
            self?.go(toLine: number)
        }
    }

    /// Goes to a one-based file line: a row of the record list, or the start of a line in the editor.
    func go(toLine number: Int) {
        if let list = surface as? RecordListView {
            list.select(line: number - 1)
            window?.makeFirstResponder(list.tableView)
            return
        }
        guard let editor = surface as? EditorView else { return }
        let lines = editor.controller.lines
        let target = (0..<lines.count).first { (recordEditor?.fileLine(ofEditorLine: $0) ?? $0 + 1) >= number } ?? lines.count - 1
        go(to: Diagnostic(range: NSRange(location: lines.starts[target], length: 0), message: ""))
    }
```

In `isAvailable(_:)`, add a case:

```swift
        case #selector(goToLine(_:)): !(surface is LargeTextView)
```

In `Sources/PlainviewApp/MainMenu.swift`, in `editMenu()`, after `submenu(menu, find)`:

```swift
        item(menu, "Go to Line…", #selector(DocumentWindowController.goToLine(_:)), "l")
```

In `README.md`, replace "Files over 5 MB open in a simplified view that stays fast." with:

```markdown
Files over 5 MB open in a simplified view that stays fast. JSONL files over 5 MB open as a list with one row per line, with line numbers, colors, error checking, Find and Go to Line (⌘L).
```

- [ ] **Step 4: Run the tests**

Run: `swift test --filter "LargeJSONLTests|LanguageTests"`
Expected: all pass. Then `swift test`: the whole suite passes.

- [ ] **Step 5: Commit**

```bash
git add Sources/PlainviewApp/DocumentWindowController.swift Sources/PlainviewApp/MainMenu.swift README.md Tests/PlainviewAppTests/LargeJSONLTests.swift Tests/PlainviewAppTests/LanguageTests.swift
git commit -m "feat: add Go to Line"
```

---

### Task 8: Checks by hand and results

**Files:**
- Create: `docs/superpowers/results/large-jsonl-stage1.md`

- [ ] **Step 1: Build the app and make a test file**

```bash
scripts/build-app.sh
S=/private/tmp/large-jsonl-check; mkdir -p "$S/drafts"
for i in 1 2 3 4; do cat build/jsonl/large.jsonl; done > "$S/big.jsonl"   # about 19 MB
printf '\n{bad}\n' >> "$S/big.jsonl"
build/Plainview.app/Contents/MacOS/Plainview -DraftsFolder "$S/drafts" "$S/big.jsonl"
```

- [ ] **Step 2: Check, and note each result**

1. The file opens at the top as a list: line numbers, JSON colors, no "Large file: simplified view", JSONL in the type menu.
2. Scrolling from top to bottom and back is smooth.
3. The last lines show an orange dot (blank line) and a red dot (`{bad}`), and the status bar shows "2 problems. Line …" once checking finishes. Clicking it selects the `{bad}` row.
4. ⌘F: the find bar appears. Typing `row 99999` counts the matching lines and selects the first; Return and the arrows move between matches; Done closes it.
5. ⌘L, 50000, Go: row 50,000 is selected and shown, and the status bar says "Line 50000".
6. Selecting two rows and ⌘C copies them as two lines.
7. The type menu: Plain Text switches to the simplified view, JSONL switches back.
8. VoiceOver reads a row as "Line N: …" with its problem.
9. Light and dark mode.

- [ ] **Step 3: Write the results**

Write `docs/superpowers/results/large-jsonl-stage1.md` with the date, the branch, the test count from `swift test`, each check and its result, anything not tested, and a "Decision" section that asks the user whether to merge the branch.

- [ ] **Step 4: Commit**

```bash
git add docs/superpowers/results/large-jsonl-stage1.md
git commit -m "docs: record large JSONL stage 1 check results"
```

Do not merge into `main` until the user says so.
