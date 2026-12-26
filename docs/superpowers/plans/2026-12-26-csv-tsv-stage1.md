# CSV and TSV, stage 1 (small files) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** CSV and TSV files up to 5 MB open in the text editor with colors, error checking, Format, a choosable separator and header setting, Convert Separator To…, and rows that expand in place into aligned `label: value` lines, as JSONL records do.

**Architecture:** A new `CSVBundle` module holds the parser, the record expander, the tokenizer (colors) and the two bundles. `PlainviewKit` gains optional bundle members (a record finder for rows that span lines, a tokenizer, a separator choice) and a `RecordContext` for records that need the header. `RecordEditor` and `ExpandedRecords` learn records that span lines and keep each record's context; `FoldingController` colors with a tokenizer when there is no grammar. The app keeps the separator and header setting per document in an extended attribute and offers them in the status bar and the View menu. Large CSV files keep the simplified view until stage 2.

**Tech Stack:** Swift 6.2 tools, SwiftPM, Swift Testing, AppKit (TextKit 2), SwiftUI status bar.

**Spec:** `docs/superpowers/specs/2026-12-26-csv-tsv-design.md` (stage 1 = section 7, item 1).

---

## Background for every task

- Build and test from the repository root: `swift build`, `swift test --filter <Suite or test name>`. The full suite takes about 2½ minutes: `swift test 2>&1 | grep -E "✘|Test run with|error:"`.
- Commits use the repository's own user settings. Never change git config. End every commit message with:
  ```
  Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>
  ```
- Work on the branch `csv-small`. Don't merge, push or publish.
- Offsets in this codebase are UTF-16 (`NSRange`, `NSString`). Small files hold `\n` line breaks only: `TextFile` turns `\r\n` and `\r` into `\n` when reading and puts the file's line ending back when saving.
- `Diagnostic(range:severity:message:)` is a problem; problems found in a whole file name their line: `"Line 4: …"`.
- How JSONL works today, which CSV follows: `Sources/JSONBundle/JSONLLanguage.swift` (bundle), `Sources/PlainviewEditor/RecordEditor.swift` (expanding in the editor), `Sources/PlainviewKit/ExpandedRecords.swift` (tracking expanded records and the text to save).
- CSV rules used everywhere (spec sections 2–4):
  - a quote opens a quoted field only at the start of a field; `""` inside is one quote; a row ends at a line break outside quotes;
  - a quoted field that is never closed, or runs past 1,000 line breaks or 1,000,000 UTF-16 units, is an error on its opening quote, and the row then ends at the first line break after that quote;
  - when written, a value is quoted only if it contains the separator, a quote or a line break, or starts or ends with a space or a tab.

## Files

- Create `Sources/CSVBundle/CSVParser.swift`: rows and fields, problems, row starts, writing values and rows, guessing the separator.
- Create `Sources/CSVBundle/CSVRecordExpander.swift`: the `label: value` layout and back.
- Create `Sources/CSVBundle/CSVLanguage.swift`: the CSV and TSV bundles, validator, formatter, rewriting.
- Create `Sources/CSVBundle/CSVTokenizer.swift`: colors.
- Modify `Package.swift`: the `CSVBundle` target and tests.
- Modify `Sources/PlainviewKit/LanguageBundle.swift`, `Sources/PlainviewKit/Grammar.swift`: new protocols and members.
- Modify `Sources/PlainviewKit/ExpandedRecords.swift`, `Sources/PlainviewEditor/RecordEditor.swift`: records that span lines, contexts.
- Modify `Sources/PlainviewEditor/FoldingController.swift`: tokenizer colors.
- Modify `Sources/PlainviewApp/BuiltInBundles.swift`, `Document.swift`, `DocumentWindowController.swift`, `DocumentWindowController+LineWork.swift`, `StatusViews.swift`, `MainMenu.swift`; create `Sources/PlainviewApp/DocumentWindowController+Separator.swift`, `Sources/PlainviewApp/SeparatorSheet.swift`.
- Tests: create `Tests/CSVBundleTests/CSVParserTests.swift`, `CSVRecordExpanderTests.swift`, `CSVLanguageTests.swift`, `Tests/PlainviewEditorTests/CSVRecordEditorTests.swift`; modify `Tests/PlainviewKitTests/BundleRegistryTests.swift`, `Tests/PlainviewKitTests/ExpandedRecordsTests.swift`, `Tests/PlainviewEditorTests/SyntaxTests.swift`, `Tests/PlainviewAppTests/LanguageTests.swift`.
- Modify `README.md`; create `docs/superpowers/results/csv-stage1.md`.

---

### Task 1: Bundle protocols for CSV

**Files:**
- Modify: `Sources/PlainviewKit/LanguageBundle.swift`
- Modify: `Sources/PlainviewKit/Grammar.swift:9-12`
- Modify: `Sources/PlainviewApp/Document.swift:280`, `Sources/PlainviewApp/DocumentWindowController.swift:195,208,486`, `Sources/PlainviewApp/StatusViews.swift:22`
- Test: `Tests/PlainviewKitTests/BundleRegistryTests.swift`

- [ ] **Step 1: Write the failing tests**

Append to `Tests/PlainviewKitTests/BundleRegistryTests.swift` (inside the file, after the existing suite; keep its imports, adding `import Foundation` if missing):

```swift
private struct PlainBundle: LanguageBundle {
    let info = BundleInfo(id: "plain-test", name: "Plain", fileExtensions: ["pt"])
    let grammar: Grammar? = nil
    let formatter: (any TextFormatter)? = nil
    let validator: (any TextValidator)? = nil
    let commands: [BundleCommand] = []
}

private struct LineExpander: RecordExpander {
    func expand(_ line: String, options: FormatOptions) throws -> String { "[" + line + "]" }
    func collapse(_ text: String) throws -> String { String(text.dropFirst().dropLast()) }
    func validate(_ text: String) -> [Diagnostic] { text.isEmpty ? [Diagnostic(range: NSRange(), message: "empty")] : [] }
}

private struct AnyLineFinder: RecordFinder {
    func recordStarts(in text: NSString, range: NSRange, limit: Int) -> [Int] { [range.location] }
}

private struct RecordBundle: LanguageBundle {
    let info = BundleInfo(id: "record-test", name: "Records", fileExtensions: ["rt"])
    let grammar: Grammar? = nil
    let formatter: (any TextFormatter)? = nil
    let validator: (any TextValidator)? = nil
    let commands: [BundleCommand] = []
    var recordExpander: (any RecordExpander)? { LineExpander() }
    var finds: Bool
    var recordFinder: (any RecordFinder)? { finds ? AnyLineFinder() : nil }
}

@Suite struct BundleDefaultsTests {
    @Test func newMembersDefaultToNothing() {
        let bundle = PlainBundle()
        #expect(bundle.recordFinder == nil)
        #expect(bundle.tokenizer == nil)
        #expect(bundle.separatorChoice == nil)
        #expect(!bundle.canUseRecordList)
    }

    @Test func onlyRecordsOnOneLineCanUseTheList() {
        #expect(RecordBundle(finds: false).canUseRecordList)
        #expect(!RecordBundle(finds: true).canUseRecordList)
    }

    @Test func expandersWithoutContextIgnoreIt() throws {
        let expander = LineExpander()
        let context = RecordContext(labels: ["a"], original: "x")
        #expect(expander.context(forHeader: "anything") == .none)
        #expect(try expander.expand("x", context: context, options: FormatOptions()) == "[x]")
        #expect(try expander.collapse("[x]", context: context) == "x")
        #expect(expander.validate("", context: context).count == 1)
    }

    @Test func tokensCanBeMadeOutsideTheKit() {
        let token = Token(range: NSRange(location: 1, length: 2), kind: .number)
        #expect(token.range.length == 2)
        #expect(token.kind == .number)
    }
}
```

- [ ] **Step 2: Run them to see them fail**

Run: `swift test --filter BundleDefaultsTests`
Expected: build errors such as `cannot find type 'RecordFinder' in scope` and `value of type 'PlainBundle' has no member 'recordFinder'`.

- [ ] **Step 3: Add the protocols and members**

In `Sources/PlainviewKit/Grammar.swift`, replace

```swift
public struct Token: Sendable, Equatable {
    public let range: NSRange
    public let kind: TokenKind
}
```

with

```swift
public struct Token: Sendable, Equatable {
    public let range: NSRange
    public let kind: TokenKind

    public init(range: NSRange, kind: TokenKind) {
        self.range = range
        self.kind = kind
    }
}
```

In `Sources/PlainviewKit/LanguageBundle.swift`, replace the `LanguageBundle` protocol and its extension (from `/// Support for one file type.` through the closing brace of `extension LanguageBundle`) with:

```swift
/// Support for one file type. Bundles receive text and return results; they never touch views or files.
public protocol LanguageBundle: Sendable {
    var info: BundleInfo { get }
    var grammar: Grammar? { get }
    var formatter: (any TextFormatter)? { get }
    var validator: (any TextValidator)? { get }
    var commands: [BundleCommand] { get }
    /// Expands one record of a line-based format, such as JSONL. Nil for most file types.
    var recordExpander: (any RecordExpander)? { get }
    /// Finds where records start when a record can span lines, such as a CSV row with a line break in a quoted field.
    /// Nil: every line is a record.
    var recordFinder: (any RecordFinder)? { get }
    /// Colors text for a type without a grammar, such as CSV, whose separator can change. Nil for none.
    var tokenizer: (any Tokenizer)? { get }
    /// Lets the user choose how fields are separated, such as CSV's comma. Nil for most file types.
    var separatorChoice: (any SeparatorChoice)? { get }
}

extension LanguageBundle {
    public var recordExpander: (any RecordExpander)? { nil }
    public var recordFinder: (any RecordFinder)? { nil }
    public var tokenizer: (any Tokenizer)? { nil }
    public var separatorChoice: (any SeparatorChoice)? { nil }

    /// Whether large files of this type open as a record list. Records that can span lines, such as CSV rows, need a
    /// scan that follows quotes, which the list doesn't have yet.
    public var canUseRecordList: Bool { recordExpander != nil && recordFinder == nil }
}
```

In the same file, replace the `RecordExpander` protocol and its extension (from `/// Turns one record of a line-based format` through the closing brace of `extension RecordExpander`) with:

```swift
/// Turns one record of a line-based format, such as a JSONL line, into indented text and back.
public protocol RecordExpander: Sendable {
    /// The record as indented text, without a final newline. Throws a `Diagnostic` with a range in `line`.
    func expand(_ line: String, options: FormatOptions) throws -> String
    /// The record as one line, without a newline. Throws a `Diagnostic` with a range in `text`.
    func collapse(_ text: String) throws -> String
    /// Problems in one record, expanded or not. Ranges are in `text`.
    func validate(_ text: String) -> [Diagnostic]
    /// The warning for a blank line between records, or nil when blank lines are fine.
    var blankLineWarning: String? { get }
    /// What records after the first need from it, such as CSV's header labels. `header` is the first record as saved.
    func context(forHeader header: String) -> RecordContext
    /// As `expand(_:options:)`, with what the record needs from the rest of the file.
    func expand(_ record: String, context: RecordContext, options: FormatOptions) throws -> String
    /// As `collapse(_:)`, with the context the record was expanded with.
    func collapse(_ text: String, context: RecordContext) throws -> String
    /// As `validate(_:)` for an expanded record, with the context it was expanded with.
    func validate(_ text: String, context: RecordContext) -> [Diagnostic]
}

extension RecordExpander {
    public var blankLineWarning: String? { nil }
    public func context(forHeader header: String) -> RecordContext { .none }
    public func expand(_ record: String, context: RecordContext, options: FormatOptions) throws -> String {
        try expand(record, options: options)
    }
    public func collapse(_ text: String, context: RecordContext) throws -> String { try collapse(text) }
    public func validate(_ text: String, context: RecordContext) -> [Diagnostic] { validate(text) }
}

/// What a record needs from the rest of the file, kept with it while it is expanded.
public struct RecordContext: Sendable, Equatable {
    /// Labels for the record's fields, in order, such as a CSV header's names. Nil: fields are labeled by number.
    public var labels: [String]?
    /// The record as it was before expanding, so parts left unchanged can be kept as written.
    public var original: String?

    public init(labels: [String]? = nil, original: String? = nil) {
        self.labels = labels
        self.original = original
    }

    public static let none = RecordContext()
}

/// Finds where records start, for a format whose records can span lines, such as CSV.
public protocol RecordFinder: Sendable {
    /// UTF-16 offsets where records start within `range` of `text`, sorted, at most `limit` of them. `range` starts
    /// where a record starts, which is always the first offset; an empty range gives just its start. A line break at
    /// the very end of `range` doesn't start another record.
    func recordStarts(in text: NSString, range: NSRange, limit: Int) -> [Int]
}

/// Colors text for a bundle without a Tree-sitter grammar.
public protocol Tokenizer: Sendable {
    /// Tokens for the whole of `text`, sorted by location and never overlapping. `expanded` are the ranges of
    /// expanded records, sorted, colored as expanded records.
    func tokens(in text: String, expanded: [NSRange]) -> [Token]
}

/// A file type whose fields are split by a separator the user can choose, such as CSV.
public protocol SeparatorChoice: Sendable {
    /// The separator this bundle reads fields with.
    var separator: Character { get }
    /// Whether the first row gives the labels of the fields.
    var firstRowIsHeader: Bool { get }
    /// The separator for files of this type when nothing else says.
    var defaultSeparator: Character { get }
    /// The separator `text` suggests when the user hasn't chosen one, or nil for the default.
    func guessedSeparator(in text: String) -> Character?
    /// The same type reading fields split by `separator`, with or without a header row.
    func configured(separator: Character, firstRowIsHeader: Bool) -> any LanguageBundle
    /// `text` with every row written with `separator` instead, quoting only what needs it.
    /// Throws a `Diagnostic` for the first quote that's never closed.
    func converting(_ text: String, to separator: Character) throws -> String
}
```

- [ ] **Step 4: Use `canUseRecordList` where the app decides on the record list**

These keep large CSV files in the simplified view until stage 2. Make exactly these replacements:

`Sources/PlainviewApp/Document.swift`, in `mayUseLineMode(at:size:)`:
```swift
        return bundle?.recordExpander != nil && size > DocumentWindowController.largeFileLimit
```
becomes
```swift
        return bundle?.canUseRecordList == true && size > DocumentWindowController.largeFileLimit
```

`Sources/PlainviewApp/DocumentWindowController.swift`, in `wantsList(_:unmappable:ignoringEdits:)`:
```swift
        guard !document.isLineMode, document.bundle?.recordExpander != nil, canUseList(document),
```
becomes
```swift
        guard !document.isLineMode, document.bundle?.canUseRecordList == true, canUseList(document),
```

In `wantsToLeaveList`:
```swift
        currentKind == .list && source.bundle?.recordExpander == nil && source.lines?.file.id != undecodableFile
```
becomes
```swift
        currentKind == .list && source.bundle?.canUseRecordList != true && source.lines?.file.id != undecodableFile
```

In `isStuckInList`:
```swift
        currentKind == .list && source.bundle?.recordExpander == nil && source.lines?.file.id == undecodableFile
```
becomes
```swift
        currentKind == .list && source.bundle?.canUseRecordList != true && source.lines?.file.id == undecodableFile
```

`Sources/PlainviewApp/StatusViews.swift`, in `typeChoices`:
```swift
        BundleRegistry.builtIn.bundles.filter { !onlyListTypes || $0.recordExpander != nil }.map(\.info)
```
becomes
```swift
        BundleRegistry.builtIn.bundles.filter { !onlyListTypes || $0.canUseRecordList }.map(\.info)
```

- [ ] **Step 5: Run the tests**

Run: `swift test --filter BundleDefaultsTests` → 4 tests pass.
Run: `swift test --filter "JSONLTests|RecordEditorTests|LanguageTests"` → all pass (JSONL is unchanged).

- [ ] **Step 6: Commit**

```bash
git add Sources/PlainviewKit Sources/PlainviewApp Tests/PlainviewKitTests/BundleRegistryTests.swift
git commit -m "feat: bundle protocols for records that span lines, tokenizers and separators

Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>"
```

---

### Task 2: The CSV parser

**Files:**
- Modify: `Package.swift`
- Create: `Sources/CSVBundle/CSVParser.swift`
- Test: `Tests/CSVBundleTests/CSVParserTests.swift`

- [ ] **Step 1: Add the module to the package**

In `Package.swift`, after the `YAMLBundle` target, add:

```swift
        .target(name: "CSVBundle", dependencies: ["PlainviewKit"]),
```

and after the `YAMLBundleTests` test target, add:

```swift
        .testTarget(name: "CSVBundleTests", dependencies: ["CSVBundle", "PlainviewKit"]),
```

- [ ] **Step 2: Write the failing tests**

Create `Tests/CSVBundleTests/CSVParserTests.swift`:

```swift
import Foundation
import Testing
import PlainviewKit
@testable import CSVBundle

private let comma = CSVParser(separator: ",")

private func values(_ text: String, _ parser: CSVParser = comma) -> [[String]] {
    parser.rows(in: text).map { $0.fields.map(\.value) }
}

@Suite struct CSVParserTests {
    @Test func readsRowsAndFields() {
        #expect(values("a,b\n1,2\n") == [["a", "b"], ["1", "2"]])
        #expect(values("a,b\n1,2") == [["a", "b"], ["1", "2"]])
        #expect(values("") == [])
        #expect(values(",\n") == [["", ""]])
        #expect(values("a,\n") == [["a", ""]])
    }

    @Test func quotesHoldSeparatorsQuotesAndLineBreaks() {
        #expect(values("\"a,b\",c\n") == [["a,b", "c"]])
        #expect(values("\"say \"\"hi\"\"\"\n") == [["say \"hi\""]])
        #expect(values("1,\"two\nlines\",3\n4\n") == [["1", "two\nlines", "3"], ["4"]])
        #expect(values("\"\"\n") == [[""]])
    }

    @Test func rowsKnowTheirRangesAndWhereTheNextStarts() {
        let rows = comma.rows(in: "a,b\r\n\"x\ny\"\nz")
        #expect(rows.map(\.range) == [NSRange(location: 0, length: 3), NSRange(location: 5, length: 5), NSRange(location: 11, length: 1)])
        #expect(rows.map(\.next) == [5, 11, 12])
        #expect(rows[1].fields[0].isQuoted)
        #expect(rows[1].fields[0].range == NSRange(location: 5, length: 5))
    }

    @Test func blankRowsAreEmpty() {
        let rows = comma.rows(in: "a\n\nb\n")
        #expect(rows.map(\.isBlank) == [false, true, false])
    }

    @Test func otherSeparators() {
        #expect(values("a;b,c\n", CSVParser(separator: ";")) == [["a", "b,c"]])
        #expect(values("a\tb\n", CSVParser(separator: "\t")) == [["a", "b"]])
        #expect(values("a|\"b|c\"\n", CSVParser(separator: "|")) == [["a", "b|c"]])
    }

    @Test func anUnclosedQuoteEndsItsRowAtTheEndOfItsLine() {
        let rows = comma.rows(in: "a,\"bc\nd,e\n")
        #expect(rows.map { $0.fields.map(\.value) } == [["a", "bc"], ["d", "e"]])
        #expect(rows[0].problems == [Diagnostic(range: NSRange(location: 2, length: 1), message: CSVParser.unclosedQuote)])
        #expect(rows[1].problems.isEmpty)
    }

    @Test func aQuotedFieldPastTheLimitIsUnclosed() {
        let long = "\"" + String(repeating: "x\n", count: CSVParser.quotedLineLimit + 5) + "\""
        let rows = comma.rows(in: "a," + long + "\nb\n")
        #expect(rows[0].problems.first?.message == CSVParser.unclosedQuote)
        #expect(rows[0].range == NSRange(location: 0, length: 4))
        #expect(rows.count == CSVParser.quotedLineLimit + 7)
    }

    @Test func strayQuotesAndTextAfterAQuoteAreWarnings() {
        let stray = comma.rows(in: "ab\"c,d\n")[0]
        #expect(stray.fields.map(\.value) == ["ab\"c", "d"])
        #expect(stray.problems == [Diagnostic(range: NSRange(location: 2, length: 1), severity: .warning, message: CSVParser.strayQuote)])
        let after = comma.rows(in: "\"ab\"c,d\n")[0]
        #expect(after.fields.map(\.value) == ["abc", "d"])
        #expect(after.problems == [Diagnostic(range: NSRange(location: 4, length: 1), severity: .warning, message: CSVParser.textAfterQuote)])
    }

    @Test func writesValuesWithQuotesOnlyWhereNeeded() {
        #expect(comma.written("plain") == "plain")
        #expect(comma.written("a,b") == "\"a,b\"")
        #expect(comma.written("say \"hi\"") == "\"say \"\"hi\"\"\"")
        #expect(comma.written("two\nlines") == "\"two\nlines\"")
        #expect(comma.written("crlf\r\n") == "\"crlf\r\n\"")
        #expect(comma.written(" padded") == "\" padded\"")
        #expect(comma.written("tab\t") == "\"tab\t\"")
        #expect(comma.written("a;b") == "a;b")
        #expect(CSVParser(separator: ";").written("a;b") == "\"a;b\"")
        #expect(comma.written("") == "")
    }

    @Test func rebuildingARowKeepsFieldsThatDidNotChange() {
        let original = "\"a\",\"b c\",d"
        #expect(comma.line(values: ["a", "b c", "d"], original: original) == original)
        #expect(comma.line(values: ["a", "x,y", "d"], original: original) == "\"a\",\"x,y\",d")
        #expect(comma.line(values: ["1", "2"], original: nil) == "1,2")
    }

    @Test func rowStartsMatchTheRows() {
        let text = "a,\"b\nc\"\nd\n\ne,\"f" as NSString
        let starts = comma.recordStarts(in: text, range: NSRange(location: 0, length: text.length), limit: .max)
        #expect(starts == [0, 8, 10, 11])
        #expect(comma.recordStarts(in: text, range: NSRange(location: 0, length: text.length), limit: 2) == [0, 8])
        #expect(comma.recordStarts(in: text, range: NSRange(location: 8, length: 3), limit: .max) == [8, 10])
        #expect(comma.recordStarts(in: text, range: NSRange(location: 4, length: 0), limit: .max) == [4])
    }

    @Test func rowStartsAgreeWithReadingRowsOnAnyText() {
        // A small fixed generator, so failures repeat.
        var seed: UInt64 = 42
        func next() -> UInt64 {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return seed >> 33
        }
        let pieces = ["a", ",", "\"", "\n", "\r", "\r\n", " ", "\"\""]
        for _ in 0..<500 {
            let text = (0..<Int(next() % 30)).map { _ in pieces[Int(next() % UInt64(pieces.count))] }.joined()
            let string = text as NSString
            let fromRows = comma.rows(in: text).map(\.range.location)
            let found = comma.recordStarts(in: string, range: NSRange(location: 0, length: string.length), limit: .max)
            #expect(found == (fromRows.isEmpty ? [0] : fromRows), "\(text.debugDescription)")
        }
    }

    @Test func guessesSemicolonsAndPipesFromTheFirstRow() {
        #expect(CSVParser.guessSeparator(in: "a;b;c\n1;2;3\n") == ";")
        #expect(CSVParser.guessSeparator(in: "a|b\n") == "|")
        #expect(CSVParser.guessSeparator(in: "a;b|c|d\n") == "|")
        #expect(CSVParser.guessSeparator(in: "a,b;c\n") == nil)
        #expect(CSVParser.guessSeparator(in: "\"a,b\";c\n") == ";")
        #expect(CSVParser.guessSeparator(in: "single\n1;2\n") == nil)
        #expect(CSVParser.guessSeparator(in: "") == nil)
    }
}
```

- [ ] **Step 3: Run them to see them fail**

Run: `swift test --filter CSVParserTests`
Expected: build error `cannot find 'CSVParser' in scope` (or "no such module" until the file exists).

- [ ] **Step 4: Write the parser**

Create `Sources/CSVBundle/CSVParser.swift`:

```swift
import Foundation
import PlainviewKit

/// Reads and writes rows of separated values, such as CSV. A quote opens a quoted field only at the start of a field,
/// and a row ends at a line break outside quotes. Offsets are UTF-16.
public struct CSVParser: RecordFinder {
    /// A quoted field running past this many line breaks, or this many UTF-16 units, is taken as never closed.
    public static let quotedLineLimit = 1_000
    public static let quotedLengthLimit = 1_000_000

    static let unclosedQuote = "This quote is never closed."
    static let strayQuote = "A quote inside a field that doesn't start with one is kept as part of the value."
    static let textAfterQuote = "Text after a closing quote is kept as part of the value."

    static let quote: UInt16 = 0x22
    static let lf: UInt16 = 0x0A
    static let cr: UInt16 = 0x0D

    public struct Field: Sendable, Equatable {
        /// The value: without the quotes around it, and with doubled quotes made single.
        public var value: String
        /// The field as written, quotes included.
        public var range: NSRange
        public var isQuoted: Bool
    }

    public struct Row: Sendable, Equatable {
        public var fields: [Field]
        /// The row without its line ending.
        public var range: NSRange
        /// Problems in the row, with ranges in the text. Their messages don't name the line.
        public var problems: [Diagnostic]
        /// Where the next row starts: past this row's line ending, or the end of what was read.
        public var next: Int
        /// A row with nothing on it, such as an empty line.
        public var isBlank: Bool { range.length == 0 }
    }

    public let separator: Character
    let separatorUnit: UInt16

    /// `separator` must be one UTF-16 unit that isn't a quote or a line break.
    public init(separator: Character) {
        self.separator = separator
        separatorUnit = separator.utf16.first ?? 0x2C
    }

    // MARK: Reading

    /// Every row in `text`. A line break at the very end doesn't start another row.
    public func rows(in text: String) -> [Row] {
        let units = Array(text.utf16)
        var rows: [Row] = []
        var start = 0
        while start < units.count {
            let row = readRow(units, from: start, end: units.count)
            rows.append(row)
            start = row.next
        }
        return rows
    }

    /// The first row of `text`, or a row of one empty field for empty text.
    public func firstRow(in text: String) -> Row {
        let units = Array(text.utf16)
        return readRow(units, from: 0, end: units.count)
    }

    /// Reads the row starting at `start`, looking no further than `end`.
    func readRow(_ u: [UInt16], from start: Int, end: Int) -> Row {
        var fields: [Field] = []
        var problems: [Diagnostic] = []
        var i = start
        while true {
            if i < end, u[i] == Self.quote {
                let open = i
                var value: [UInt16] = []
                var j = i + 1
                var breaks = 0
                var closed = false
                while j < end, j - open <= Self.quotedLengthLimit {
                    let unit = u[j]
                    if unit == Self.quote {
                        if j + 1 < end, u[j + 1] == Self.quote {
                            value.append(Self.quote)
                            j += 2
                            continue
                        }
                        closed = true
                        j += 1
                        break
                    }
                    if unit == Self.lf || unit == Self.cr {
                        breaks += 1
                        if breaks > Self.quotedLineLimit { break }
                        if unit == Self.cr, j + 1 < end, u[j + 1] == Self.lf {
                            value.append(Self.cr)
                            value.append(Self.lf)
                            j += 2
                            continue
                        }
                    }
                    value.append(unit)
                    j += 1
                }
                guard closed else {
                    problems.append(Diagnostic(range: NSRange(location: open, length: 1), message: Self.unclosedQuote))
                    let lineEnd = Self.lineBreak(in: u, after: open, end: end)
                    fields.append(Field(value: String(decoding: u[(open + 1)..<lineEnd], as: UTF16.self),
                                        range: NSRange(location: open, length: lineEnd - open), isQuoted: true))
                    return Row(fields: fields, range: NSRange(location: start, length: lineEnd - start),
                               problems: problems, next: Self.pastLineBreak(in: u, at: lineEnd, end: end))
                }
                var k = j
                while k < end, u[k] != separatorUnit, u[k] != Self.lf, u[k] != Self.cr { k += 1 }
                if k > j {
                    problems.append(Diagnostic(range: NSRange(location: j, length: k - j), severity: .warning,
                                               message: Self.textAfterQuote))
                    value.append(contentsOf: u[j..<k])
                }
                fields.append(Field(value: String(decoding: value, as: UTF16.self),
                                    range: NSRange(location: open, length: k - open), isQuoted: true))
                i = k
            } else {
                var k = i
                var stray: Int?
                while k < end, u[k] != separatorUnit, u[k] != Self.lf, u[k] != Self.cr {
                    if u[k] == Self.quote, stray == nil { stray = k }
                    k += 1
                }
                if let stray {
                    problems.append(Diagnostic(range: NSRange(location: stray, length: 1), severity: .warning,
                                               message: Self.strayQuote))
                }
                fields.append(Field(value: String(decoding: u[i..<k], as: UTF16.self),
                                    range: NSRange(location: i, length: k - i), isQuoted: false))
                i = k
            }
            if i < end, u[i] == separatorUnit {
                i += 1
                continue
            }
            return Row(fields: fields, range: NSRange(location: start, length: i - start), problems: problems,
                       next: Self.pastLineBreak(in: u, at: i, end: end))
        }
    }

    /// Where the row after the one starting at `start` starts, by the same rules as `readRow`, without reading values.
    func nextRowStart(_ u: [UInt16], from start: Int, end: Int) -> Int {
        var i = start
        while true {
            if i < end, u[i] == Self.quote {
                let open = i
                var j = i + 1
                var breaks = 0
                var closed = false
                while j < end, j - open <= Self.quotedLengthLimit {
                    let unit = u[j]
                    if unit == Self.quote {
                        if j + 1 < end, u[j + 1] == Self.quote {
                            j += 2
                            continue
                        }
                        closed = true
                        j += 1
                        break
                    }
                    if unit == Self.lf || unit == Self.cr {
                        breaks += 1
                        if breaks > Self.quotedLineLimit { break }
                        if unit == Self.cr, j + 1 < end, u[j + 1] == Self.lf {
                            j += 2
                            continue
                        }
                    }
                    j += 1
                }
                guard closed else {
                    return Self.pastLineBreak(in: u, at: Self.lineBreak(in: u, after: open, end: end), end: end)
                }
                i = j
            }
            while i < end, u[i] != separatorUnit, u[i] != Self.lf, u[i] != Self.cr { i += 1 }
            if i < end, u[i] == separatorUnit {
                i += 1
                continue
            }
            return Self.pastLineBreak(in: u, at: i, end: end)
        }
    }

    public func recordStarts(in text: NSString, range: NSRange, limit: Int) -> [Int] {
        var units = [UInt16](repeating: 0, count: range.length)
        units.withUnsafeMutableBufferPointer { buffer in
            if let base = buffer.baseAddress { text.getCharacters(base, range: range) }
        }
        var starts: [Int] = []
        var i = 0
        repeat {
            starts.append(range.location + i)
            if starts.count >= limit { break }
            i = nextRowStart(units, from: i, end: units.count)
        } while i < units.count
        return starts
    }

    /// The first line break after `index`, or `end`.
    static func lineBreak(in u: [UInt16], after index: Int, end: Int) -> Int {
        var i = index + 1
        while i < end, u[i] != lf, u[i] != cr { i += 1 }
        return i
    }

    /// Past the line break at `index`, which may be `\r\n`, or `index` itself at `end`.
    static func pastLineBreak(in u: [UInt16], at index: Int, end: Int) -> Int {
        guard index < end else { return index }
        return u[index] == cr && index + 1 < end && u[index + 1] == lf ? index + 2 : index + 1
    }

    // MARK: Writing

    /// A value as written in a row: in quotes, with any quote inside doubled, when it holds the separator, a quote or
    /// a line break, or starts or ends with a space or a tab.
    public func written(_ value: String) -> String {
        let units = value.utf16
        let needsQuotes = units.contains { $0 == separatorUnit || $0 == Self.quote || $0 == Self.lf || $0 == Self.cr }
            || units.first == 0x20 || units.first == 0x09 || units.last == 0x20 || units.last == 0x09
        guard needsQuotes else { return value }
        return "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }

    /// A row from its values. A field of `original` with the same value keeps its text as written there.
    public func line(values: [String], original: String?) -> String {
        let originalText = original.map { $0 as NSString }
        let fields = original.map { firstRow(in: $0).fields } ?? []
        return values.enumerated().map { index, value in
            if index < fields.count, fields[index].value == value, let originalText {
                return originalText.substring(with: fields[index].range)
            }
            return written(value)
        }.joined(separator: String(separator))
    }

    // MARK: Guessing

    /// The separator a CSV file's first row suggests: a semicolon or a pipe when the row has one of those and no comma
    /// outside quotes, whichever it has more of, a semicolon when equal. Nil means a comma.
    public static func guessSeparator(in text: String) -> Character? {
        var commas = 0, semicolons = 0, pipes = 0
        var inQuotes = false
        for unit in text.utf16.prefix(65_536) {
            if unit == quote {
                inQuotes.toggle()
                continue
            }
            guard !inQuotes else { continue }
            if unit == lf || unit == cr { break }
            switch unit {
            case 0x2C: commas += 1
            case 0x3B: semicolons += 1
            case 0x7C: pipes += 1
            default: break
            }
        }
        guard commas == 0, semicolons + pipes > 0 else { return nil }
        return pipes > semicolons ? "|" : ";"
    }
}
```

- [ ] **Step 5: Run the tests**

Run: `swift test --filter CSVParserTests`
Expected: all 13 pass. If `rowStartsAgreeWithReadingRowsOnAnyText` fails, the message shows the text: make `nextRowStart` follow exactly the same rules as `readRow`.

- [ ] **Step 6: Commit**

```bash
git add Package.swift Sources/CSVBundle Tests/CSVBundleTests
git commit -m "feat: CSV parser

Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>"
```

---

### Task 3: Expanding a row into `label: value` lines

**Files:**
- Create: `Sources/CSVBundle/CSVRecordExpander.swift`
- Test: `Tests/CSVBundleTests/CSVRecordExpanderTests.swift`

- [ ] **Step 1: Write the failing tests**

Create `Tests/CSVBundleTests/CSVRecordExpanderTests.swift`:

```swift
import Foundation
import Testing
import PlainviewKit
@testable import CSVBundle

private let expander = CSVRecordExpander(parser: CSVParser(separator: ","), firstRowIsHeader: true)
private let options = FormatOptions(tabWidth: 4)

private func context(_ header: String, _ original: String) -> RecordContext {
    var context = expander.context(forHeader: header)
    context.original = original
    return context
}

@Suite struct CSVRecordExpanderTests {
    @Test func expandsWithValuesLinedUp() throws {
        let row = "42,Ada Lovelace,\"London, UK\",ada@example.com"
        let expanded = try expander.expand(row, context: context("id,name,city,email", row), options: options)
        #expect(expanded == "id:    42\nname:  Ada Lovelace\ncity:  London, UK\nemail: ada@example.com")
    }

    @Test func labelsComeFromTheHeaderOrNumbers() {
        #expect(expander.context(forHeader: "a,\"b c\",") == RecordContext(labels: ["a", "b c", ""]))
        let noHeader = CSVRecordExpander(parser: CSVParser(separator: ","), firstRowIsHeader: false)
        #expect(noHeader.context(forHeader: "a,b") == .none)
        #expect(CSVRecordExpander.label(0, in: nil) == "1")
        #expect(CSVRecordExpander.label(2, in: ["a", "b", ""]) == "3")
        #expect(CSVRecordExpander.label(5, in: ["a"]) == "6")
        #expect(CSVRecordExpander.label(0, in: ["two\nlines"]) == "two lines")
    }

    @Test func extraFieldsAreNumberedAndMissingOnesLeftOut() throws {
        #expect(try expander.expand("1,2,3", context: context("a,b", "1,2,3"), options: options) == "a: 1\nb: 2\n3: 3")
        #expect(try expander.expand("1", context: context("a,b", "1"), options: options) == "a: 1")
    }

    @Test func longLabelsDoNotPushTheColumn() throws {
        let long = String(repeating: "x", count: 30)
        let expanded = try expander.expand("1,2", context: context("id,\(long)", "1,2"), options: options)
        #expect(expanded == "id:" + String(repeating: " ", count: 23) + "1\n\(long): 2")
    }

    @Test func valuesWithLineBreaksContinueIndented() throws {
        let row = "1,\"two\nlines\""
        let expanded = try expander.expand(row, context: context("id,note", row), options: options)
        #expect(expanded == "id:   1\nnote: two\n      lines")
        #expect(try expander.collapse(expanded, context: context("id,note", row)) == row)
    }

    @Test func valuesWithSpacesAtTheEdgesShowInQuotes() throws {
        let row = "\" padded \",\"\"\"quoted\"\"\",x"
        let expanded = try expander.expand(row, context: context("a,b,c", row), options: options)
        #expect(expanded == "a: \" padded \"\nb: \"\"\"quoted\"\"\"\nc: x")
    }

    @Test func emptyValuesShowNothingAfterTheLabel() throws {
        let expanded = try expander.expand("1,,3", context: context("a,b,c", "1,,3"), options: options)
        #expect(expanded == "a: 1\nb:\nc: 3")
        #expect(try expander.collapse(expanded, context: context("a,b,c", "1,,3")) == "1,,3")
    }

    @Test func anUnclosedQuoteCannotExpand() {
        #expect(throws: Diagnostic.self) { try expander.expand("1,\"open", context: .none, options: options) }
    }

    @Test func collapsingKeepsUnchangedFieldsAsWritten() throws {
        let row = "\"1\",\"Ada\",x"
        let ctx = context("a,b,c", row)
        let expanded = try expander.expand(row, context: ctx, options: options)
        let edited = expanded.replacingOccurrences(of: "b: Ada", with: "b: Ada, Countess")
        #expect(try expander.collapse(edited, context: ctx) == "\"1\",\"Ada, Countess\",x")
    }

    @Test func typedQuotesAndSpacesAreRead() throws {
        let ctx = context("a,b", "1,2")
        #expect(try expander.collapse("a: \" x \"\nb: 2", context: ctx) == "\" x \",2")
        #expect(try expander.collapse("a:1\nb: 2", context: ctx) == "1,2")
        #expect(try expander.collapse("a: 1\nb: 2\n   more", context: ctx) == "1,\"2\nmore\"")
    }

    @Test func labelsCannotBeChanged() {
        let ctx = context("id,name", "1,Ada")
        do {
            _ = try expander.collapse("id: 1\nnom: Ada", context: ctx)
            Issue.record("Expected a problem")
        } catch let problem as Diagnostic {
            #expect(problem.message == "This line should start with \"name:\".")
            #expect(problem.range == NSRange(location: 6, length: 8))
        } catch {
            Issue.record("Unexpected \(error)")
        }
    }

    @Test func fieldsCannotBeAddedOrRemoved() {
        let ctx = context("id,name", "1,Ada")
        #expect(throws: Diagnostic(range: NSRange(location: 5, length: 0), message: "The field \"name\" is missing.")) {
            try expander.collapse("id: 1", context: ctx)
        }
        #expect(throws: Diagnostic(range: NSRange(location: 16, length: 4), message: "This row has only 2 fields.")) {
            try expander.collapse("id: 1\nname: Ada\n3: x", context: ctx)
        }
    }

    @Test func aValueStartingWithAQuoteMustEndWithOne() {
        let ctx = context("a", "1")
        #expect(throws: Diagnostic(range: NSRange(location: 3, length: 1), message: "This value starts with a quote, so it must end with one.")) {
            try expander.collapse("a: \"open", context: ctx)
        }
    }

    @Test func withoutTheOriginalNumberedFieldsAreRead() throws {
        #expect(try expander.collapse("1: a\n2: b", context: .none) == "a,b")
        #expect(try expander.expand("a,b", options: options) == "1: a\n2: b")
        #expect(try expander.collapse("1: a\n2: b") == "a,b")
    }

    @Test func validatingAnExpandedRowReportsWhatCollapsingWould() {
        let ctx = context("id,name", "1,Ada")
        #expect(expander.validate("id: 1\nname: Ada", context: ctx).isEmpty)
        #expect(expander.validate("id: 1\nnom: Ada", context: ctx).first?.message == "This line should start with \"name:\".")
        #expect(expander.validate("a,\"b").first?.message == CSVParser.unclosedQuote)
        #expect(expander.blankLineWarning == "Blank row.")
    }
}
```

- [ ] **Step 2: Run them to see them fail**

Run: `swift test --filter CSVRecordExpanderTests`
Expected: build error `cannot find 'CSVRecordExpander' in scope`.

- [ ] **Step 3: Write the expander**

Create `Sources/CSVBundle/CSVRecordExpander.swift`:

```swift
import Foundation
import PlainviewKit

/// Shows a row as one line per field, `label: value`, with the values lined up, and turns it back into a row.
/// Labels come from the record's context, or are the fields' numbers. A value with a line break continues on the next
/// lines, indented to the values; one that starts or ends with a space or a tab, or starts with a quote, is shown in
/// quotes with any quote inside doubled.
struct CSVRecordExpander: RecordExpander {
    /// Labels longer than this don't move where the values start.
    static let longLabel = 24
    static let blankRowMessage = "Blank row."

    let parser: CSVParser
    let firstRowIsHeader: Bool

    var blankLineWarning: String? { Self.blankRowMessage }

    func context(forHeader header: String) -> RecordContext {
        guard firstRowIsHeader else { return .none }
        return RecordContext(labels: parser.firstRow(in: header).fields.map(\.value))
    }

    func expand(_ line: String, options: FormatOptions) throws -> String {
        try expand(line, context: .none, options: options)
    }

    func collapse(_ text: String) throws -> String { try collapse(text, context: .none) }

    /// Problems in a row as written in the file.
    func validate(_ text: String) -> [Diagnostic] { parser.firstRow(in: text).problems }

    func validate(_ text: String, context: RecordContext) -> [Diagnostic] {
        do {
            _ = try collapse(text, context: context)
            return []
        } catch let problem as Diagnostic {
            return [problem]
        } catch {
            return []
        }
    }

    // MARK: Layout

    /// The label of field `index`: its name in `labels` with line breaks as spaces, or its number when it has none.
    static func label(_ index: Int, in labels: [String]?) -> String {
        guard let labels, index < labels.count else { return "\(index + 1)" }
        let name = labels[index].replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ").replacingOccurrences(of: "\n", with: " ")
        return name.isEmpty ? "\(index + 1)" : name
    }

    /// Where values start: after the longest label, up to `longLabel` characters, its colon and one space.
    static func valueColumn(_ labels: [String]) -> Int { min(labels.map(\.count).max() ?? 0, longLabel) + 2 }

    /// A value as shown: in quotes when spaces at its edges or a quote at its start would otherwise be lost.
    static func shown(_ value: String) -> String {
        let units = value.utf16
        let needsQuotes = units.first == 0x22 || units.first == 0x20 || units.first == 0x09
            || units.last == 0x20 || units.last == 0x09
        return needsQuotes ? "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : value
    }

    /// The lines of a value, split at `\r\n`, `\r` and `\n`.
    static func lines(of value: String) -> [String] {
        value.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n")
    }

    func expand(_ record: String, context: RecordContext, options: FormatOptions) throws -> String {
        let row = parser.firstRow(in: record)
        if let problem = row.problems.first(where: { $0.severity == .error }) { throw problem }
        let labels = row.fields.indices.map { Self.label($0, in: context.labels) }
        let column = Self.valueColumn(labels)
        let indent = String(repeating: " ", count: column)
        return zip(labels, row.fields).map { label, field in
            let prefix = label + ":"
            let shown = Self.shown(field.value)
            guard !shown.isEmpty else { return prefix }
            let pad = String(repeating: " ", count: max(1, column - prefix.count))
            return prefix + pad + Self.lines(of: shown).joined(separator: "\n" + indent)
        }.joined(separator: "\n")
    }

    // MARK: Collapsing

    func collapse(_ text: String, context: RecordContext) throws -> String {
        let lines = text.components(separatedBy: "\n").map { $0.hasSuffix("\r") ? String($0.dropLast()) : $0 }
        let count = context.original.map { parser.firstRow(in: $0).fields.count }
            ?? context.labels?.count
            ?? Self.numberedFieldCount(lines)
        let labels = (0..<count).map { Self.label($0, in: context.labels) }
        let column = Self.valueColumn(labels)
        let indent = String(repeating: " ", count: column)

        var values: [(lines: [String], location: Int)] = []
        var offset = 0
        for line in lines {
            let length = line.utf16.count
            defer { offset += length + 1 }
            let next = values.count
            if next < labels.count, line.hasPrefix(labels[next] + ":") {
                let prefix = labels[next] + ":"
                var rest = Substring(line.dropFirst(prefix.count))
                var spaces = max(1, column - prefix.count)
                while spaces > 0, rest.first == " " {
                    rest = rest.dropFirst()
                    spaces -= 1
                }
                values.append(([String(rest)], offset + (line.utf16.count - rest.utf16.count)))
            } else if !values.isEmpty, line.hasPrefix(indent) {
                values[values.count - 1].lines.append(String(line.dropFirst(column)))
            } else if !values.isEmpty, line.allSatisfy({ $0 == " " }) {
                values[values.count - 1].lines.append("")
            } else {
                let message = next < labels.count ? "This line should start with \"\(labels[next]):\"."
                    : "This row has only \(labels.count) field\(labels.count == 1 ? "" : "s")."
                throw Diagnostic(range: NSRange(location: offset, length: length), message: message)
            }
        }
        if values.count < labels.count {
            throw Diagnostic(range: NSRange(location: text.utf16.count, length: 0),
                             message: "The field \"\(labels[values.count])\" is missing.")
        }
        let read = try values.map { value in try Self.unquoted(value.lines.joined(separator: "\n"), at: value.location) }
        return parser.line(values: read, original: context.original)
    }

    /// How many fields lines labeled `1:`, `2:` and so on give, for a record without labels or its original.
    static func numberedFieldCount(_ lines: [String]) -> Int {
        var count = 0
        for line in lines where line.hasPrefix("\(count + 1):") { count += 1 }
        return count
    }

    /// A value as typed: one in quotes loses them, with doubled quotes made single.
    static func unquoted(_ value: String, at location: Int) throws -> String {
        guard value.hasPrefix("\"") else { return value }
        guard value.count >= 2, value.hasSuffix("\"") else {
            throw Diagnostic(range: NSRange(location: location, length: 1),
                             message: "This value starts with a quote, so it must end with one.")
        }
        return String(value.dropFirst().dropLast()).replacingOccurrences(of: "\"\"", with: "\"")
    }
}
```

- [ ] **Step 4: Run the tests**

Run: `swift test --filter CSVRecordExpanderTests`
Expected: all 15 pass.

- [ ] **Step 5: Commit**

```bash
git add Sources/CSVBundle/CSVRecordExpander.swift Tests/CSVBundleTests/CSVRecordExpanderTests.swift
git commit -m "feat: expand CSV rows into label: value lines

Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>"
```

---

### Task 4: The CSV and TSV bundles

**Files:**
- Create: `Sources/CSVBundle/CSVLanguage.swift`, `Sources/CSVBundle/CSVTokenizer.swift`
- Modify: `Package.swift` (`PlainviewApp` depends on `CSVBundle`), `Sources/PlainviewApp/BuiltInBundles.swift`
- Test: `Tests/CSVBundleTests/CSVLanguageTests.swift`, `Tests/PlainviewAppTests/LanguageTests.swift`

- [ ] **Step 1: Write the failing tests**

Create `Tests/CSVBundleTests/CSVLanguageTests.swift`:

```swift
import Foundation
import Testing
import PlainviewKit
@testable import CSVBundle

private func problems(_ text: String, _ bundle: CSVLanguage = .csv) -> [String] {
    (bundle.validator?.validate(text) ?? []).map(\.message)
}

private func format(_ text: String) throws -> String {
    try #require(CSVLanguage.csv.formatter).format(text, options: FormatOptions())
}

@Suite struct CSVLanguageTests {
    @Test func csvAndTSVFiles() {
        #expect(CSVLanguage.csv.info.id == "csv")
        #expect(CSVLanguage.csv.info.fileExtensions == ["csv"])
        #expect(CSVLanguage.csv.separator == ",")
        #expect(CSVLanguage.tsv.info.id == "tsv")
        #expect(CSVLanguage.tsv.info.fileExtensions == ["tsv", "tab"])
        #expect(CSVLanguage.tsv.separator == "\t")
        #expect(CSVLanguage.csv.grammar == nil)
        #expect(CSVLanguage.csv.recordExpander != nil)
        #expect(CSVLanguage.csv.recordFinder != nil)
        #expect(CSVLanguage.csv.tokenizer != nil)
        #expect(CSVLanguage.csv.separatorChoice != nil)
        #expect(!CSVLanguage.csv.canUseRecordList)
    }

    @Test func onlyCSVGuessesItsSeparator() {
        #expect(CSVLanguage.csv.guessedSeparator(in: "a;b\n") == ";")
        #expect(CSVLanguage.tsv.guessedSeparator(in: "a;b\n") == nil)
    }

    @Test func configuringChangesTheSeparatorAndHeaderOnly() throws {
        let bundle = CSVLanguage.csv.configured(separator: ";", firstRowIsHeader: false)
        let choice = try #require(bundle.separatorChoice)
        #expect(bundle.info.id == "csv")
        #expect(choice.separator == ";")
        #expect(!choice.firstRowIsHeader)
        #expect(choice.defaultSeparator == ",")
        #expect(bundle.validator?.validate("a;b\n1\n").isEmpty == true)
    }

    @Test func validFilesHaveNoProblems() {
        #expect(problems("a,b\n1,2\n").isEmpty)
        #expect(problems("a,b\n1,\"x\ny\"\n").isEmpty)
        #expect(problems("").isEmpty)
        #expect(problems("a\n1\n\n").isEmpty)
    }

    @Test func problemsNameTheirLine() {
        #expect(problems("a,b\n1,\"open\n2,3\n") == ["Line 2: This quote is never closed."])
        #expect(problems("a,b\n1,2,3\n4\n") == ["Line 2: Row has 3 fields; the header has 2.",
                                                "Line 3: Row has 1 field; the header has 2."])
        #expect(problems("a\n\nb\n") == ["Line 2: Blank row."])
        #expect(problems("a\nb\"c\n") == ["Line 2: \(CSVParser.strayQuote)"])
    }

    @Test func withoutAHeaderFieldCountsDontMatter() {
        let bundle = CSVLanguage.csv.configured(separator: ",", firstRowIsHeader: false)
        #expect(bundle.validator?.validate("a,b\n1\n").isEmpty == true)
    }

    @Test func formatQuotesOnlyWhatNeedsItAndDropsBlankRows() throws {
        #expect(try format("\"a\",\"b c\"\n\n\"1\",\"x,y\"\n") == "a,b c\n1,\"x,y\"\n")
        #expect(try format("a,b") == "a,b")
        #expect(throws: Diagnostic(range: NSRange(location: 4, length: 1), message: "Line 2: This quote is never closed.")) {
            try format("a,b\n\"x\n")
        }
    }

    @Test func convertingTheSeparatorRequotesAndKeepsBlankRows() throws {
        let choice = try #require(CSVLanguage.csv.separatorChoice)
        #expect(try choice.converting("a,\"b;c\"\n\n\"1,2\",3\n", to: ";") == "a;\"b;c\"\n\n1,2;3\n")
        #expect(throws: Diagnostic.self) { try choice.converting("\"open\n", to: ";") }
    }

    @Test func tokensColorTheHeaderNumbersSeparatorsAndQuotes() throws {
        let tokenizer = try #require(CSVLanguage.csv.tokenizer)
        let tokens = tokenizer.tokens(in: "id,name\n42,\"Ada\"\n", expanded: [])
        #expect(tokens == [
            Token(range: NSRange(location: 0, length: 2), kind: .key),
            Token(range: NSRange(location: 2, length: 1), kind: .comment),
            Token(range: NSRange(location: 3, length: 4), kind: .key),
            Token(range: NSRange(location: 8, length: 2), kind: .number),
            Token(range: NSRange(location: 10, length: 1), kind: .comment),
            Token(range: NSRange(location: 11, length: 1), kind: .comment),
            Token(range: NSRange(location: 15, length: 1), kind: .comment),
        ])
    }

    @Test func tokensColorExpandedRowsAsLabelsAndValues() throws {
        let tokenizer = try #require(CSVLanguage.csv.tokenizer)
        let text = "id,n\nid: 7\nn:  two\n    more\n1,2\n"
        let expanded = NSRange(location: 5, length: ("id: 7\nn:  two\n    more" as NSString).length)
        let tokens = tokenizer.tokens(in: text, expanded: [expanded])
        #expect(tokens.contains(Token(range: NSRange(location: 5, length: 3), kind: .key)))
        #expect(tokens.contains(Token(range: NSRange(location: 9, length: 1), kind: .number)))
        #expect(tokens.contains(Token(range: NSRange(location: 11, length: 2), kind: .key)))
        #expect(!tokens.contains { $0.range.location >= 19 && $0.range.location < 27 })
        #expect(tokens.contains(Token(range: NSRange(location: 28, length: 1), kind: .number)))
        #expect(tokens.contains(Token(range: NSRange(location: 30, length: 1), kind: .number)))
    }

    @Test func numbersAreRecognized() {
        for number in ["0", "-12", "3.5", "+1e10", "2E-3"] { #expect(CSVTokenizer.isNumber(number), "\(number)") }
        for text in ["", "-", "1.", ".5", "1e", "12a", "1,000"] { #expect(!CSVTokenizer.isNumber(text), "\(text)") }
    }
}
```

In `Tests/PlainviewAppTests/LanguageTests.swift`, after `jsonlFilesOpenAsJSONL`, add:

```swift
        @Test func csvAndTSVFilesOpenWithTheirTypes() throws {
            #expect(try open("a,b\n", name: "a.csv").1.status.typeID == "csv")
            #expect(try open("a\tb\n", name: "b.tsv").1.status.typeID == "tsv")
            #expect(try open("a\tb\n", name: "c.tab").1.status.typeID == "tsv")
        }
```

- [ ] **Step 2: Run them to see them fail**

Run: `swift test --filter CSVLanguageTests`
Expected: build error `type 'CSVLanguage' has no member 'csv'` / `cannot find 'CSVLanguage' in scope`.

- [ ] **Step 3: Write the bundles**

Create `Sources/CSVBundle/CSVLanguage.swift`:

```swift
import Foundation
import PlainviewKit

/// CSV and TSV: rows of fields split by a separator the user can choose, the first row usually naming them.
public struct CSVLanguage: LanguageBundle, SeparatorChoice {
    /// CSV, separated by commas unless the file suggests otherwise.
    public static let csv = CSVLanguage(info: BundleInfo(id: "csv", name: "CSV", fileExtensions: ["csv"]),
                                        defaultSeparator: ",")
    /// TSV, separated by tabs.
    public static let tsv = CSVLanguage(info: BundleInfo(id: "tsv", name: "TSV", fileExtensions: ["tsv", "tab"]),
                                        defaultSeparator: "\t")

    public let info: BundleInfo
    public let defaultSeparator: Character
    public let separator: Character
    public let firstRowIsHeader: Bool
    let parser: CSVParser

    init(info: BundleInfo, defaultSeparator: Character, separator: Character? = nil, firstRowIsHeader: Bool = true) {
        self.info = info
        self.defaultSeparator = defaultSeparator
        self.separator = separator ?? defaultSeparator
        self.firstRowIsHeader = firstRowIsHeader
        parser = CSVParser(separator: self.separator)
    }

    public var grammar: Grammar? { nil }
    public var formatter: (any TextFormatter)? { CSVFormatter(parser: parser) }
    public var validator: (any TextValidator)? { CSVValidator(parser: parser, firstRowIsHeader: firstRowIsHeader) }
    public var commands: [BundleCommand] { [] }
    public var recordExpander: (any RecordExpander)? {
        CSVRecordExpander(parser: parser, firstRowIsHeader: firstRowIsHeader)
    }
    public var recordFinder: (any RecordFinder)? { parser }
    public var tokenizer: (any Tokenizer)? { CSVTokenizer(parser: parser, firstRowIsHeader: firstRowIsHeader) }
    public var separatorChoice: (any SeparatorChoice)? { self }

    public func guessedSeparator(in text: String) -> Character? {
        defaultSeparator == "," ? CSVParser.guessSeparator(in: text) : nil
    }

    public func configured(separator: Character, firstRowIsHeader: Bool) -> any LanguageBundle {
        CSVLanguage(info: info, defaultSeparator: defaultSeparator, separator: separator, firstRowIsHeader: firstRowIsHeader)
    }

    public func converting(_ text: String, to separator: Character) throws -> String {
        try CSVRewriter.rewrite(text, reading: parser, writing: CSVParser(separator: separator), keepsBlankRows: true)
    }
}

/// Problems in every row: unclosed quotes, stray quotes, rows whose field count isn't the header's, blank rows before
/// another row. At most `maxDiagnostics` errors and as many warnings, each naming its line.
struct CSVValidator: TextValidator {
    static let maxDiagnostics = 1000

    let parser: CSVParser
    let firstRowIsHeader: Bool

    func validate(_ text: String) -> [Diagnostic] {
        let rows = parser.rows(in: text)
        let lineIndex = LineIndex(text)
        let lastRecord = rows.lastIndex { !$0.isBlank }
        let headerCount = firstRowIsHeader ? rows.first.map(\.fields.count) : nil
        var found: [Diagnostic] = []
        var errors = 0, warnings = 0
        func add(_ problem: Diagnostic) {
            if problem.severity == .error {
                guard errors < Self.maxDiagnostics else { return }
                errors += 1
            } else {
                guard warnings < Self.maxDiagnostics else { return }
                warnings += 1
            }
            let line = lineIndex.line(at: problem.range.location) + 1
            found.append(Diagnostic(range: problem.range, severity: problem.severity, message: "Line \(line): \(problem.message)"))
        }
        for (index, row) in rows.enumerated() {
            if errors >= Self.maxDiagnostics { break }
            if row.isBlank {
                if let lastRecord, index < lastRecord {
                    add(Diagnostic(range: NSRange(location: row.range.location, length: row.next - row.range.location),
                                   severity: .warning, message: CSVRecordExpander.blankRowMessage))
                }
                continue
            }
            row.problems.forEach(add)
            if let headerCount, index > 0, row.fields.count != headerCount {
                let count = row.fields.count
                add(Diagnostic(range: row.range, severity: .warning,
                               message: "Row has \(count) field\(count == 1 ? "" : "s"); the header has \(headerCount)."))
            }
        }
        return found
    }
}

/// Writes every row with quotes only where needed, without blank rows. Throws the first unclosed quote.
struct CSVFormatter: TextFormatter {
    let parser: CSVParser

    func format(_ text: String, options: FormatOptions) throws -> String {
        try CSVRewriter.rewrite(text, reading: parser, writing: parser, keepsBlankRows: false)
    }
}

enum CSVRewriter {
    /// Every row of `text` read with `reading` and written with `writing`, quoting only what needs it. A final line
    /// break stays. Throws the first unclosed quote, naming its line.
    static func rewrite(_ text: String, reading: CSVParser, writing: CSVParser, keepsBlankRows: Bool) throws -> String {
        let rows = reading.rows(in: text)
        let lineIndex = LineIndex(text)
        var output: [String] = []
        for row in rows {
            if let problem = row.problems.first(where: { $0.severity == .error }) {
                throw Diagnostic(range: problem.range,
                                 message: "Line \(lineIndex.line(at: problem.range.location) + 1): \(problem.message)")
            }
            if row.isBlank {
                if keepsBlankRows { output.append("") }
                continue
            }
            output.append(row.fields.map { writing.written($0.value) }.joined(separator: String(writing.separator)))
        }
        let ending = text.hasSuffix("\n") || text.hasSuffix("\r") ? "\n" : ""
        return output.joined(separator: "\n") + ending
    }
}
```

Create `Sources/CSVBundle/CSVTokenizer.swift`:

```swift
import Foundation
import PlainviewKit

/// Colors CSV: header names as keys, separators and quotes dimmed, numbers as numbers. Expanded rows show labels as keys
/// and numeric values as numbers.
struct CSVTokenizer: Tokenizer {
    let parser: CSVParser
    let firstRowIsHeader: Bool

    func tokens(in text: String, expanded: [NSRange]) -> [Token] {
        let units = Array(text.utf16)
        var tokens: [Token] = []
        var start = 0
        var nextExpanded = 0
        while start < units.count {
            if nextExpanded < expanded.count, start >= expanded[nextExpanded].location {
                let range = expanded[nextExpanded]
                tokens += layoutTokens(units, in: range)
                start = CSVParser.pastLineBreak(in: units, at: NSMaxRange(range), end: units.count)
                nextExpanded += 1
                continue
            }
            let end = nextExpanded < expanded.count ? expanded[nextExpanded].location : units.count
            let row = parser.readRow(units, from: start, end: end)
            tokens += rowTokens(row, units, isHeader: firstRowIsHeader && start == 0)
            start = max(row.next, start + 1)
        }
        return tokens
    }

    private func rowTokens(_ row: CSVParser.Row, _ units: [UInt16], isHeader: Bool) -> [Token] {
        guard !row.isBlank else { return [] }
        var tokens: [Token] = []
        for (index, field) in row.fields.enumerated() {
            if isHeader {
                if field.range.length > 0 { tokens.append(Token(range: field.range, kind: .key)) }
            } else if field.isQuoted {
                tokens.append(Token(range: NSRange(location: field.range.location, length: 1), kind: .comment))
                let closing = NSMaxRange(field.range) - 1
                let isClosed = field.range.length >= 2 && units[closing] == CSVParser.quote
                if isClosed, Self.isNumber(field.value) {
                    tokens.append(Token(range: NSRange(location: field.range.location + 1, length: field.range.length - 2),
                                        kind: .number))
                }
                if isClosed { tokens.append(Token(range: NSRange(location: closing, length: 1), kind: .comment)) }
            } else if Self.isNumber(field.value) {
                tokens.append(Token(range: field.range, kind: .number))
            }
            if index < row.fields.count - 1 {
                tokens.append(Token(range: NSRange(location: NSMaxRange(field.range), length: 1), kind: .comment))
            }
        }
        return tokens
    }

    /// An expanded row: each line not starting with a space is `label: value`; lines starting with one continue a value.
    private func layoutTokens(_ units: [UInt16], in range: NSRange) -> [Token] {
        var tokens: [Token] = []
        var lineStart = range.location
        let end = NSMaxRange(range)
        while lineStart < end {
            var lineEnd = lineStart
            while lineEnd < end, units[lineEnd] != CSVParser.lf, units[lineEnd] != CSVParser.cr { lineEnd += 1 }
            if lineStart < lineEnd, units[lineStart] != 0x20,
               let colon = units[lineStart..<lineEnd].firstIndex(of: 0x3A) {
                tokens.append(Token(range: NSRange(location: lineStart, length: colon + 1 - lineStart), kind: .key))
                var valueStart = colon + 1
                while valueStart < lineEnd, units[valueStart] == 0x20 { valueStart += 1 }
                if valueStart < lineEnd, Self.isNumber(String(decoding: units[valueStart..<lineEnd], as: UTF16.self)) {
                    tokens.append(Token(range: NSRange(location: valueStart, length: lineEnd - valueStart), kind: .number))
                }
            }
            lineStart = CSVParser.pastLineBreak(in: units, at: lineEnd, end: end)
        }
        return tokens
    }

    /// An optional sign, digits, an optional fraction with digits, and an optional exponent with digits.
    static func isNumber(_ text: String) -> Bool {
        var units = Substring(text).utf8[...]
        func digits() -> Int {
            var count = 0
            while let unit = units.first, (0x30...0x39).contains(unit) {
                units = units.dropFirst()
                count += 1
            }
            return count
        }
        if let sign = units.first, sign == 0x2B || sign == 0x2D { units = units.dropFirst() }
        guard digits() > 0 else { return false }
        if units.first == 0x2E {
            units = units.dropFirst()
            guard digits() > 0 else { return false }
        }
        if let e = units.first, e == 0x65 || e == 0x45 {
            units = units.dropFirst()
            if let sign = units.first, sign == 0x2B || sign == 0x2D { units = units.dropFirst() }
            guard digits() > 0 else { return false }
        }
        return units.isEmpty
    }
}
```

- [ ] **Step 4: Register the bundles in the app**

In `Package.swift`, change the `PlainviewApp` target's dependencies to:

```swift
        .target(name: "PlainviewApp", dependencies: ["PlainviewEditor", "PlainviewKit", "JSONBundle", "YAMLBundle", "CSVBundle"]),
```

Replace `Sources/PlainviewApp/BuiltInBundles.swift` with:

```swift
import CSVBundle
import JSONBundle
import PlainviewKit
import YAMLBundle

extension BundleRegistry {
    /// Every bundle compiled into the app.
    public static let builtIn = BundleRegistry([JSONLanguage(), JSONLLanguage(), YAMLLanguage(), CSVLanguage.csv, CSVLanguage.tsv])
}
```

- [ ] **Step 5: Run the tests**

Run: `swift test --filter "CSVLanguageTests|CSVParserTests|CSVRecordExpanderTests"` → all pass.
Run: `swift test --filter "LanguageTests|SettingsTests|MenuTests"` → all pass, including `csvAndTSVFilesOpenWithTheirTypes`. If a settings or menu test lists the built-in types and now fails only because CSV and TSV were added, add them to its expected list.

- [ ] **Step 6: Commit**

```bash
git add Package.swift Sources/CSVBundle Sources/PlainviewApp/BuiltInBundles.swift Tests/CSVBundleTests Tests/PlainviewAppTests
git commit -m "feat: CSV and TSV bundles with error checking, Format and colors

Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>"
```

---

### Task 5: Records that span lines in the editor, and each record's context

**Files:**
- Modify: `Sources/PlainviewKit/ExpandedRecords.swift`
- Modify: `Sources/PlainviewEditor/RecordEditor.swift`
- Modify: `Package.swift` (`PlainviewEditorTests` depends on `CSVBundle`)
- Test: `Tests/PlainviewKitTests/ExpandedRecordsTests.swift`, `Tests/PlainviewEditorTests/CSVRecordEditorTests.swift`

- [ ] **Step 1: Write the failing tests**

Append inside the suite in `Tests/PlainviewKitTests/ExpandedRecordsTests.swift`:

```swift
    @Test func aRecordSavedOnTwoLinesCountsBothFileLines() {
        var records = ExpandedRecords()
        let text = "a\nx: 1\ny: 2\n   z\nb\n"
        records.add(range: NSRange(location: 2, length: ("x: 1\ny: 2\n   z" as NSString).length), original: "1,\"2\nz\"")
        let lines = LineIndex(text)
        let mapped = (0..<5).map { records.fileLine(ofEditorLine: $0, lines: lines, savedLineBreaks: { _ in 1 }) }
        #expect(mapped.map(\.line) == [0, 1, 1, 1, 3])
        #expect(mapped.map(\.isFirst) == [true, true, false, false, true])
    }

    @Test func recordsKeepTheContextTheyWereExpandedWith() {
        var records = ExpandedRecords()
        let context = RecordContext(labels: ["x"], original: "1")
        records.add(range: NSRange(location: 0, length: 4), original: "1", context: context)
        #expect(records.records.first?.context == context)
        // An edit inside the record changes it, so saving collapses it, with its context.
        records.applyEdit(editedRange: NSRange(location: 3, length: 1), delta: 0, in: "x: 2\n" as NSString)
        var seen: [RecordContext] = []
        let file = records.fileText(of: "x: 2\n") { text, context in
            seen.append(context)
            return "2"
        }
        #expect(seen == [context])
        #expect(file.text == "2\n")
    }
```

In `Package.swift`, change the `PlainviewEditorTests` target to:

```swift
        .testTarget(name: "PlainviewEditorTests", dependencies: ["PlainviewEditor", "PlainviewKit", "JSONBundle", "CSVBundle"]),
```

Create `Tests/PlainviewEditorTests/CSVRecordEditorTests.swift`:

```swift
import AppKit
import Testing
import CSVBundle
import PlainviewKit
@testable import PlainviewEditor

private let sample = "id,name\n1,\"a\nb\"\n2,c\n"
private let expandedSample = "id,name\nid:   1\nname: a\n      b\n2,c\n"

@MainActor
private final class CSVFixture {
    let editor: EditorView
    let window: NSWindow
    let records: RecordEditor
    var problems: [Diagnostic] = []
    var textView: NSTextView { editor.textView }

    init(_ text: String = sample) {
        editor = EditorView(text: text)
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: 500),
                          styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = editor.scrollView
        window.makeFirstResponder(editor.textView)
        editor.textView.writingToolsBehavior = .none
        records = RecordEditor(controller: editor.controller)
        records.expander = CSVLanguage.csv.recordExpander
        records.finder = CSVLanguage.csv.recordFinder
        records.onProblem = { [unowned self] in problems.append($0) }
    }

    func offset(of string: String) -> Int { (textView.string as NSString).range(of: string).location }

    func replace(_ string: String, with new: String) {
        textView.insertText(new, replacementRange: (textView.string as NSString).range(of: string))
    }
}

@MainActor @Suite(.serialized) struct CSVRecordEditorTests {
    @Test func onlyTheFirstLineOfARowCanExpand() {
        let fixture = CSVFixture()
        #expect((0..<5).map { fixture.records.mark(onLine: $0) } == [.collapsed, .collapsed, nil, .collapsed, nil])
    }

    @Test func aRowThatSpansLinesExpandsWhole() {
        let fixture = CSVFixture()
        fixture.records.toggle(line: 1)
        #expect(fixture.textView.string == expandedSample)
        #expect(fixture.records.savedText == sample)
        let records = fixture.records
        #expect((0..<6).map { records.mark(onLine: $0) } == [.collapsed, .expanded, nil, nil, .collapsed, nil])
        #expect((0..<6).map { records.label(ofLine: $0) } == [1, 2, nil, nil, 4, 5])
        #expect(records.fileLine(ofEditorLine: 4) == 4)
    }

    @Test func theCaretOnAContinuationLineExpandsItsRow() {
        let fixture = CSVFixture()
        fixture.records.expandRecord(at: fixture.offset(of: "b\""))
        #expect(fixture.textView.string == expandedSample)
    }

    @Test func anEditedRowSavesWithQuotesOnlyWhereNeeded() {
        let fixture = CSVFixture()
        fixture.records.toggle(line: 1)
        fixture.replace("name: a", with: "name: x")
        #expect(fixture.records.savedText == "id,name\n1,\"x\nb\"\n2,c\n")
        fixture.records.toggle(line: 1)
        #expect(fixture.textView.string == "id,name\n1,\"x\nb\"\n2,c\n")
        #expect(fixture.records.records.isEmpty)
    }

    @Test func theHeaderRowExpandsWithNumbers() {
        let fixture = CSVFixture("id,name\n1,2\n")
        fixture.records.toggle(line: 0)
        #expect(fixture.textView.string == "1: id\n2: name\n1,2\n")
    }

    @Test func anEditedLabelKeepsTheRowExpanded() {
        let fixture = CSVFixture()
        fixture.records.toggle(line: 1)
        fixture.replace("name:", with: "nome:")
        fixture.records.toggle(line: 1)
        #expect(fixture.records.records.count == 1)
        #expect(fixture.problems.last?.message == "Line 2: This line should start with \"name:\".")
    }

    @Test func rowsKeepTheLabelsTheyWereExpandedWith() {
        let fixture = CSVFixture("id,name\n1,2\n3,4\n")
        fixture.records.toggle(line: 2)
        fixture.records.toggle(line: 0)
        fixture.replace("2: name", with: "2: label")
        #expect(fixture.records.savedText == "id,label\n1,2\n3,4\n")
        #expect(fixture.records.collapseAll())
        #expect(fixture.textView.string == "id,label\n1,2\n3,4\n")
    }
}
```

- [ ] **Step 2: Run them to see them fail**

Run: `swift test --filter "ExpandedRecordsTests|CSVRecordEditorTests"`
Expected: build errors `extra argument 'savedLineBreaks' in call`, `extra argument 'context' in call`, `value of type 'RecordEditor' has no member 'finder'`.

- [ ] **Step 3: Teach `ExpandedRecords` contexts and records saved on several lines**

In `Sources/PlainviewKit/ExpandedRecords.swift`:

In `struct Record`, after `expanded`, add:

```swift
        /// What the record was expanded with, such as CSV's header labels, used again to collapse it.
        public internal(set) var context: RecordContext
```

Replace `add(range:original:expanded:)` with:

```swift
    /// Adds a record for text that was just put in place of `original`.
    /// False when the limit is reached or the range touches or overlaps another record.
    @discardableResult
    public mutating func add(range: NSRange, original: String, expanded: String? = nil, context: RecordContext = .none) -> Bool {
        guard !isFull, !records.contains(where: {
            $0.range.location <= NSMaxRange(range) && range.location <= NSMaxRange($0.range)
        }) else { return false }
        records.append(Record(range: range, original: original, isChanged: false, expanded: expanded, context: context))
        records.sort { $0.range.location < $1.range.location }
        return true
    }
```

Replace `fileLine(ofEditorLine:lines:)` with:

```swift
    /// The zero-based file line of an editor line, and whether it is the first line of its record.
    /// Lines outside records count as first lines. `lines` must match the editor text. `savedLineBreaks` says how many
    /// line breaks a record keeps when saved, such as a CSV row with a line break in a quoted field; JSONL records keep none.
    /// Relies on every record being whole lines; see `applyEdit(editedRange:delta:in:)`.
    public func fileLine(ofEditorLine line: Int, lines: LineIndex,
                         savedLineBreaks: (Record) -> Int = { _ in 0 }) -> (line: Int, isFirst: Bool) {
        var removed = 0
        for record in records {
            let first = lines.line(at: record.range.location)
            let last = lines.line(at: NSMaxRange(record.range))
            if line < first { break }
            if line <= last { return (first - removed, line == first) }
            removed += last - first - savedLineBreaks(record)
        }
        return (line - removed, true)
    }
```

Replace `fileText(of:collapse:)`, `filePrefix(of:length:collapse:)` and `build(_:upTo:collapse:)` with these, which pass each record's context and keep the old one-argument forms:

```swift
    /// The text to save. An unchanged record gives back its original line, a valid one is collapsed with its context,
    /// and an invalid one has its lines joined, so nothing typed is lost.
    public func fileText(of text: String, collapse: (String, RecordContext) throws -> String) -> FileText {
        guard !records.isEmpty else { return FileText(text: text, pieces: []) }
        let (output, pieces) = build(text as NSString, upTo: nil, collapse: collapse)
        return FileText(text: output as String, pieces: pieces)
    }

    public func fileText(of text: String, collapse: (String) throws -> String) -> FileText {
        fileText(of: text) { body, _ in try collapse(body) }
    }

    /// The first `length` UTF-16 units of the file text, or all of it if shorter, without splitting a character.
    /// Only collapses the records it needs, so it stays fast however long the text is.
    public func filePrefix(of text: String, length: Int, collapse: (String, RecordContext) throws -> String) -> String {
        let string = text as NSString
        let output = records.first.map { $0.range.location < length } == true
            ? build(string, upTo: length, collapse: collapse).text : string
        guard output.length > length else { return output as String }
        let cut = output.rangeOfComposedCharacterSequence(at: length).location
        return output.substring(to: cut)
    }

    public func filePrefix(of text: String, length: Int, collapse: (String) throws -> String) -> String {
        filePrefix(of: text, length: length) { body, _ in try collapse(body) }
    }

    /// Builds the file text, stopping once it is at least `limit` long. Appending to an `NSMutableString` keeps
    /// the text in UTF-16, which is much faster than appending to a `String` when the text isn't ASCII.
    private func build(_ string: NSString, upTo limit: Int?,
                       collapse: (String, RecordContext) throws -> String) -> (text: NSMutableString, pieces: [FileText.Piece]) {
        let output = NSMutableString(capacity: string.length)
        var pieces: [FileText.Piece] = []
        var cursor = 0
        for record in records {
            if let limit, output.length >= limit { return (output, pieces) }
            output.append(string.substring(with: NSRange(location: cursor, length: record.range.location - cursor)))
            let body = string.substring(with: record.range)
            let line = Self.savedLine(text: body, original: record.original, isChanged: isChanged(record, in: string)) {
                try collapse($0, record.context)
            }
            pieces.append(FileText.Piece(editor: record.range, file: NSRange(location: output.length, length: line.utf16.count)))
            output.append(line)
            cursor = NSMaxRange(record.range)
        }
        let rest = string.length - cursor
        // A little past the limit, so the caller can cut it without splitting a character.
        let wanted = limit.map { min(rest, max(0, $0 - output.length) + 16) } ?? rest
        output.append(string.substring(with: NSRange(location: cursor, length: wanted)))
        return (output, pieces)
    }
```

- [ ] **Step 4: Teach `RecordEditor` the finder, the header and contexts**

In `Sources/PlainviewEditor/RecordEditor.swift`:

1. After `private var cached: FileText?` add:

```swift
    /// Where records start, outside expanded ones, worked out from `finder` when first needed after a change.
    private var starts: [Int]?
```

2. After the `expander` property add:

```swift
    /// Finds where records start when they can span lines, such as CSV rows with line breaks in quoted fields.
    /// Nil: every line is a record. Set it together with `expander`.
    public var finder: (any RecordFinder)? {
        didSet {
            invalidate()
            controller.onChange?()
        }
    }
```

3. Replace every `cached = nil` in the file (in `init`'s `onEdit`, in `expander`'s `didSet`, `reset()`, `replace(...)` and `registerUndo(restoring:)`, where it is `editor.cached = nil`) with `invalidate()` (`editor.invalidate()` in `registerUndo`), and add next to `collapseText`:

```swift
    /// Forgets what was worked out from the text: the file text and where records start.
    private func invalidate() {
        cached = nil
        starts = nil
    }
```

4. Replace `collapseText(_:)` with:

```swift
    private func collapseText(_ text: String, context: RecordContext) throws -> String {
        guard let expander else { return ExpandedRecords.joined(text) }
        return try expander.collapse(text, context: context)
    }
```

and change the two places that pass it: `records.fileText(of: textView.string, collapse: collapseText)` stays as written (Swift picks the two-argument overload), and so does `records.filePrefix(of: textView.string, length: length, collapse: collapseText)`.

5. In `editorDiagnostics(_:in:)`, change

```swift
                result += expander.validate(string.substring(with: record.range))
```

to

```swift
                result += expander.validate(string.substring(with: record.range), context: record.context)
```

6. Replace `mark(onLine:)`, `label(ofLine:)` and `fileLine(ofEditorLine:)` with:

```swift
    /// ▾ on the first line of an expanded record, even without an expander, and ▸ on a line where a record starts
    /// that can expand.
    func mark(onLine line: Int) -> RecordMark? {
        guard line >= 0, line < controller.lines.count else { return nil }
        let start = controller.lines.starts[line]
        if let record = records.record(containing: start) {
            return controller.lines.line(at: record.range.location) == line ? .expanded : nil
        }
        guard expander != nil else { return nil }
        if finder != nil, recordStart(containing: start) != start { return nil }
        // Blank means only whitespace, as for `Character.isWhitespace`, found without copying the line.
        let visible = (textView.string as NSString).rangeOfCharacter(
            from: CharacterSet.whitespacesAndNewlines.inverted, options: [], range: contentRange(ofLine: line))
        return visible.location == NSNotFound ? nil : .collapsed
    }

    /// The one-based file line to show, or nil inside an expanded record.
    func label(ofLine line: Int) -> Int? {
        guard !records.isEmpty else { return line + 1 }
        let mapped = records.fileLine(ofEditorLine: line, lines: controller.lines, savedLineBreaks: savedLineBreaks)
        return mapped.isFirst ? mapped.line + 1 : nil
    }

    /// The one-based file line of an editor line. Lines inside a record give the record's line.
    public func fileLine(ofEditorLine line: Int) -> Int {
        records.fileLine(ofEditorLine: line, lines: controller.lines, savedLineBreaks: savedLineBreaks).line + 1
    }

    /// How many line breaks an expanded record keeps when saved: none for JSONL, and those in quoted fields for CSV.
    private func savedLineBreaks(_ record: ExpandedRecords.Record) -> Int {
        guard finder != nil else { return 0 }
        let file = fileText
        guard let piece = file.pieces.first(where: { $0.editor == record.range }) else { return 0 }
        return (file.text as NSString).substring(with: piece.file).utf16.count { $0 == 0x0A }
    }

    // MARK: Where records are

    /// Sorted offsets where records start: those `finder` finds between expanded records, and each expanded record's start.
    private func recordStarts() -> [Int] {
        if let starts { return starts }
        guard let finder else { return [] }
        let string = textView.string as NSString
        var found: [Int] = []
        var cursor = 0
        for record in records.records {
            if record.range.location > cursor {
                found += finder.recordStarts(in: string, range: NSRange(location: cursor, length: record.range.location - cursor),
                                             limit: .max)
            }
            found.append(record.range.location)
            cursor = Self.pastLineBreak(NSMaxRange(record.range), in: string)
        }
        if cursor < string.length {
            found += finder.recordStarts(in: string, range: NSRange(location: cursor, length: string.length - cursor), limit: .max)
        }
        starts = found
        return found
    }

    /// The start of the record containing `offset`.
    private func recordStart(containing offset: Int) -> Int? {
        let starts = recordStarts()
        var low = 0, high = starts.count
        while low < high {
            let middle = (low + high) / 2
            if starts[middle] <= offset { low = middle + 1 } else { high = middle }
        }
        return low > 0 ? starts[low - 1] : nil
    }

    /// The text of the record containing the start of `line`, without its final line break, or nil for none.
    private func recordContent(ofLine line: Int) -> NSRange? {
        guard finder != nil else { return contentRange(ofLine: line) }
        guard let start = recordStart(containing: controller.lines.starts[line]) else { return nil }
        let starts = recordStarts()
        let string = textView.string as NSString
        var end = starts.first(where: { $0 > start }) ?? string.length
        if end > start, string.character(at: end - 1) == 0x0A { end -= 1 }
        if end > start, string.character(at: end - 1) == 0x0D { end -= 1 }
        return NSRange(location: start, length: end - start)
    }

    /// Past the line break at `offset`, which may be `\r\n`, or `offset` itself at the end or without one.
    private static func pastLineBreak(_ offset: Int, in string: NSString) -> Int {
        guard offset < string.length else { return offset }
        let unit = string.character(at: offset)
        if unit == 0x0D, offset + 1 < string.length, string.character(at: offset + 1) == 0x0A { return offset + 2 }
        return unit == 0x0A || unit == 0x0D ? offset + 1 : offset
    }

    /// The first record as it will be saved, which gives a CSV file's labels.
    private func headerText() -> String {
        let file = savedText as NSString
        guard file.length > 0 else { return "" }
        if let finder {
            let starts = finder.recordStarts(in: file, range: NSRange(location: 0, length: file.length), limit: 2)
            var end = starts.count > 1 ? starts[1] : file.length
            if end > 0, file.character(at: end - 1) == 0x0A { end -= 1 }
            if end > 0, file.character(at: end - 1) == 0x0D { end -= 1 }
            return file.substring(to: end)
        }
        var contentsEnd = 0
        file.getLineStart(nil, end: nil, contentsEnd: &contentsEnd, for: NSRange(location: 0, length: 0))
        return file.substring(to: contentsEnd)
    }
```

7. Replace `expand(line:)` with:

```swift
    public func expand(line: Int) {
        guard let expander, line >= 0, line < controller.lines.count, let range = recordContent(ofLine: line) else { return }
        guard records.record(containing: range.location) == nil else { return }
        let original = (textView.string as NSString).substring(with: range)
        guard !original.allSatisfy(\.isWhitespace) else { return }
        guard !records.isFull else {
            onNotice?(Self.limitNotice)
            return
        }
        // The first record is the header of a format with one, such as CSV: it and every record of other formats
        // expand without labels.
        var context = range.location == 0 ? RecordContext.none : expander.context(forHeader: headerText())
        context.original = original
        let expanded: String
        do {
            expanded = try expander.expand(original, context: context, options: options())
        } catch let problem as Diagnostic {
            onProblem?(named(problem.offset(by: range.location)))
            return
        } catch {
            return
        }
        replace(range, with: expanded, actionName: "Expand Record") {
            let added = $0.add(range: NSRange(location: range.location, length: expanded.utf16.count), original: original,
                               expanded: expanded, context: context)
            // An expansion that isn't tracked would be saved as several lines.
            assert(added, "The expanded record could not be added.")
        }
    }
```

8. In `collapsed(_:)`, change `return .success(try expander.collapse(text))` to:

```swift
            return .success(try expander.collapse(text, context: record.context))
```

- [ ] **Step 5: Run the tests**

Run: `swift test --filter "ExpandedRecordsTests|CSVRecordEditorTests|RecordEditorTests|ExpandedRecordTests"`
Expected: all pass. JSONL's `RecordEditorTests` must pass unchanged.

- [ ] **Step 6: Commit**

```bash
git add Package.swift Sources/PlainviewKit/ExpandedRecords.swift Sources/PlainviewEditor/RecordEditor.swift Tests/PlainviewKitTests/ExpandedRecordsTests.swift Tests/PlainviewEditorTests/CSVRecordEditorTests.swift
git commit -m "feat: expand records that span lines, each with its own context

Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>"
```

---

### Task 6: Colors from a tokenizer

**Files:**
- Modify: `Sources/PlainviewEditor/FoldingController.swift`
- Test: `Tests/PlainviewEditorTests/SyntaxTests.swift`

- [ ] **Step 1: Write the failing tests**

In `Tests/PlainviewEditorTests/SyntaxTests.swift`, add `import CSVBundle` to the imports and these tests to the suite:

```swift
    @Test func aTokenizerColorsTextWithoutAGrammar() {
        let editor = EditorView(text: "name,age\nAda,36\n")
        editor.controller.tokenizer = CSVLanguage.csv.tokenizer
        #expect(shown(.foregroundColor, "name", editor) as? NSColor == TokenColors.color(for: .key))
        #expect(shown(.foregroundColor, ",", editor) as? NSColor == TokenColors.color(for: .comment))
        #expect(shown(.foregroundColor, "36", editor) as? NSColor == TokenColors.color(for: .number))
        #expect(shown(.foregroundColor, "Ada", editor) == nil)
    }

    @Test func tokenizerColorsFollowEdits() {
        let editor = EditorView(text: "name,age\nAda,36\n")
        editor.controller.tokenizer = CSVLanguage.csv.tokenizer
        editor.textView.insertText("x", replacementRange: NSRange(location: ("name,age\nAda,36" as NSString).length, length: 0))
        #expect(shown(.foregroundColor, "36x", editor) == nil)
        editor.controller.tokenizer = nil
        #expect(shown(.foregroundColor, "name", editor) == nil)
    }

    @Test func expandedRangesAreColoredAsExpandedRows() {
        let editor = EditorView(text: "id\nid: 7\n")
        editor.controller.expandedRanges = { [NSRange(location: 3, length: 5)] }
        editor.controller.tokenizer = CSVLanguage.csv.tokenizer
        #expect(shown(.foregroundColor, "id:", editor) as? NSColor == TokenColors.color(for: .key))
        #expect(shown(.foregroundColor, "7", editor) as? NSColor == TokenColors.color(for: .number))
    }

    @Test func longTextsTokenizeInTheBackground() async {
        let editor = EditorView(text: "")
        editor.controller.immediateParseLimit = 10
        editor.textView.string = "name,age\nAda,36\n"
        editor.controller.tokenizer = CSVLanguage.csv.tokenizer
        #expect(await waitUntil { shown(.foregroundColor, "36", editor) as? NSColor == TokenColors.color(for: .number) })
    }
```

- [ ] **Step 2: Run them to see them fail**

Run: `swift test --filter SyntaxTests`
Expected: build error `value of type 'FoldingController' has no member 'tokenizer'`.

- [ ] **Step 3: Color with the tokenizer**

In `Sources/PlainviewEditor/FoldingController.swift`:

1. After the `grammar` property, add:

```swift
    /// Colors a type without a grammar, such as CSV. Ignored while `grammar` is set.
    public var tokenizer: (any Tokenizer)? {
        didSet {
            plainTokens = []
            parse(text: textView.string, afterEdit: false)
        }
    }

    /// The ranges of expanded records, which `tokenizer` colors as such. Read each time it runs.
    public var expandedRanges: () -> [NSRange] = { [] }

    /// The tokenizer's tokens for the whole text, sorted. Moved by edits until it runs again.
    private var plainTokens: [Token] = []
```

2. In `parse(text:afterEdit:)`, replace

```swift
        guard let grammar else {
            if !afterEdit { refresh(NSRange(location: 0, length: lines.length)) }
            return
        }
```

with

```swift
        guard let grammar else {
            if let tokenizer {
                tokenize(with: tokenizer, afterEdit: afterEdit)
            } else if !afterEdit {
                refresh(NSRange(location: 0, length: lines.length))
            }
            return
        }
```

3. After `install(_:folds:)`, add:

```swift
    private func tokenize(with tokenizer: any Tokenizer, afterEdit: Bool) {
        if lines.length <= immediateParseLimit {
            installTokens(tokenizer.tokens(in: textView.string, expanded: expandedRanges()))
            return
        }
        parseTask = Task { [weak self] in
            // Waits for a pause in typing.
            if afterEdit { try? await Task.sleep(for: .milliseconds(50)) }
            guard !Task.isCancelled, let self else { return }
            let (text, expanded, count) = (self.textView.string, self.expandedRanges(), self.editCount)
            let found = await Task.detached(priority: .userInitiated) { tokenizer.tokens(in: text, expanded: expanded) }.value
            guard !Task.isCancelled, count == self.editCount else { return }
            self.installTokens(found)
        }
    }

    private func installTokens(_ new: [Token]) {
        let changed = Self.changedRange(from: plainTokens, to: new)
        plainTokens = new
        if let changed { refresh(changed) }
        textView.needsDisplay = true
    }

    /// The text covered by tokens that differ between `old` and `new`, or nil when none do.
    static func changedRange(from old: [Token], to new: [Token]) -> NSRange? {
        var start = 0
        while start < old.count, start < new.count, old[start] == new[start] { start += 1 }
        var oldEnd = old.count, newEnd = new.count
        while oldEnd > start, newEnd > start, old[oldEnd - 1] == new[newEnd - 1] {
            oldEnd -= 1
            newEnd -= 1
        }
        let changed = old[start..<oldEnd] + new[start..<newEnd]
        guard let first = changed.map(\.range.location).min(), let last = changed.map({ NSMaxRange($0.range) }).max()
        else { return nil }
        return NSRange(location: first, length: last - first)
    }

    /// The tokenizer's tokens that overlap `range`.
    private func plainTokens(in range: NSRange) -> [Token] {
        var low = 0, high = plainTokens.count
        while low < high {
            let middle = (low + high) / 2
            if NSMaxRange(plainTokens[middle].range) <= range.location { low = middle + 1 } else { high = middle }
        }
        var found: [Token] = []
        while low < plainTokens.count, plainTokens[low].range.location < NSMaxRange(range) {
            found.append(plainTokens[low])
            low += 1
        }
        return found
    }
```

4. In `textContentStorage(_:textParagraphWith:)`, change

```swift
        let tokens = tree?.tokens(in: range) ?? []
```

to

```swift
        let tokens = tree?.tokens(in: range) ?? plainTokens(in: range)
```

5. In `textStorage(_:willProcessEditing:range:changeInLength:)`, after `tree = tree?.edited(editedRange, delta: delta)`, add

```swift
        plainTokens = plainTokens.compactMap { $0.moved(by: editedRange, delta: delta) }
```

and change `if grammar != nil {` to `if grammar != nil || tokenizer != nil {`.

6. After the `extension Diagnostic { … moved … }` at the bottom, add:

```swift
extension Token {
    /// Follows an edit. Nil when the edit touched the token itself.
    func moved(by editedRange: NSRange, delta: Int) -> Token? {
        if editedRange.location >= NSMaxRange(range) { return self }
        guard NSMaxRange(editedRange) - delta <= range.location else { return nil }
        return Token(range: NSRange(location: range.location + delta, length: range.length), kind: kind)
    }
}
```

- [ ] **Step 4: Run the tests**

Run: `swift test --filter "SyntaxTests|FoldingControllerTests"`
Expected: all pass.

- [ ] **Step 5: Commit**

```bash
git add Sources/PlainviewEditor/FoldingController.swift Tests/PlainviewEditorTests/SyntaxTests.swift
git commit -m "feat: color text with a tokenizer when there is no grammar

Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>"
```

---

### Task 7: The separator and header settings in the app

**Files:**
- Modify: `Sources/PlainviewApp/Document.swift`
- Modify: `Sources/PlainviewApp/DocumentWindowController.swift`, `Sources/PlainviewApp/DocumentWindowController+LineWork.swift`
- Create: `Sources/PlainviewApp/DocumentWindowController+Separator.swift`, `Sources/PlainviewApp/SeparatorSheet.swift`
- Modify: `Sources/PlainviewApp/StatusViews.swift`, `Sources/PlainviewApp/MainMenu.swift`
- Test: `Tests/PlainviewAppTests/LanguageTests.swift`

- [ ] **Step 1: Write the failing tests**

Add to `LanguageTests` in `Tests/PlainviewAppTests/LanguageTests.swift`:

```swift
        @Test func aSemicolonCSVIsReadWithSemicolons() throws {
            let (document, window) = try open("a;b\n1;2\n", name: "semi.csv")
            #expect(window.status.separator == ";")
            #expect(document.bundle?.separatorChoice?.separator == ";")
            #expect(window.status.diagnostics?.isEmpty != false)
        }

        @Test func theChosenSeparatorIsRememberedWithTheFile() throws {
            let (document, window) = try open("a,b\n1,2\n", name: "pipe.csv")
            window.setSeparator("|")
            #expect(window.status.separator == "|")
            let url = try #require(document.fileURL)
            #expect(Document.readSeparatorSettings(from: url)?.separator == "|")
            let reopened = try Document(contentsOf: url, ofType: "public.data")
            #expect(reopened.bundle?.separatorChoice?.separator == "|")
        }

        @Test func turningOffTheHeaderIsRememberedAndUndone() throws {
            let (document, window) = try open("a,b\n1,2\n", name: "header.csv")
            window.toggleFirstRowIsHeader(nil)
            #expect(document.bundle?.separatorChoice?.firstRowIsHeader == false)
            #expect(Document.readSeparatorSettings(from: try #require(document.fileURL))?.firstRowIsHeader == false)
            window.surface.textView.undoManager?.undo()
            #expect(document.bundle?.separatorChoice?.firstRowIsHeader == true)
        }

        @Test func changingTheSeparatorCollapsesExpandedRowsFirst() throws {
            let (_, window) = try open("a,b\n1,2\n", name: "collapse.csv")
            window.recordEditor?.toggle(line: 1)
            #expect(window.surface.textView.string == "a,b\na: 1\nb: 2\n")
            window.setSeparator(";")
            #expect(window.surface.textView.string == "a,b\n1,2\n")
            #expect(window.recordEditor?.records.isEmpty == true)
        }

        @Test func expandedRowsSaveAsRows() throws {
            let (document, window) = try open("id,name\n1,\"Ada\"\n", name: "save.csv")
            window.recordEditor?.toggle(line: 1)
            #expect(window.surface.textView.string == "id,name\nid:   1\nname: Ada\n")
            #expect(document.textSource?() == "id,name\n1,\"Ada\"\n")
        }

        @Test func convertingTheSeparatorIsOneUndoStep() async throws {
            let (_, window) = try open("a,\"b;c\"\n1,2\n", name: "convert.csv")
            await window.convertSeparator(to: ";")
            #expect(window.surface.textView.string == "a;\"b;c\"\n1;2\n")
            #expect(window.status.separator == ";")
            window.surface.textView.undoManager?.undo()
            #expect(window.surface.textView.string == "a,\"b;c\"\n1,2\n")
            #expect(window.status.separator == ",")
        }

        @Test func formatRewritesCSV() async throws {
            let (_, window) = try open("\"a\",\"b\"\n\n1,2\n", name: "format.csv")
            await window.format()
            #expect(window.surface.textView.string == "a,b\n1,2\n")
        }

        @Test func largeCSVFilesKeepTheSimplifiedViewForNow() throws {
            let row = String(repeating: "x", count: 99) + "\n"
            let (_, window) = try open("h\n" + String(repeating: row, count: 52_000), name: "large.csv")
            #expect(window.status.isLarge)
            #expect(window.status.separator == nil)
        }
```

`document.textSource` is the closure the window sets for saving (see `connectSurface()`); if it is private, make it `var textSource: (() -> String)?` internal (it is already used across files by the window controller).

- [ ] **Step 2: Run them to see them fail**

Run: `swift test --filter LanguageTests`
Expected: build errors such as `value of type 'WindowStatus' has no member 'separator'`, `value of type 'DocumentWindowController' has no member 'setSeparator'`.

- [ ] **Step 3: Keep the settings with the document**

In `Sources/PlainviewApp/Document.swift`, after `var chosenTypeID: String? { chosenType }`, add:

```swift
    // MARK: Separator

    /// How a file of a type with a separator, such as CSV, is read. `separator` nil means the guess or the default.
    struct SeparatorSettings: Codable, Equatable, Sendable {
        var separator: String?
        var firstRowIsHeader = true
    }

    /// The extended attribute that keeps the settings with the file, so they follow it when it moves.
    static let separatorAttribute = "app.plainview.csv"

    /// Behind a lock: saves, which write the settings to the file, may run away from the main thread.
    private nonisolated let separatorSettings = Mutex(SeparatorSettings())
    /// The separator the file's text suggests, worked out once each time the file is read, for one type.
    private var guessedSeparator: (version: Int, typeID: String, value: Character?)?

    var separatorSettingsValue: SeparatorSettings { separatorSettings.withLock { $0 } }

    /// Chooses how fields are separated. Remembered with the file.
    func setSeparator(_ separator: Character) { changeSeparatorSettings { $0.separator = String(separator) } }

    /// Chooses whether the first row names the fields. Remembered with the file.
    func setFirstRowIsHeader(_ isHeader: Bool) { changeSeparatorSettings { $0.firstRowIsHeader = isHeader } }

    /// Puts back earlier settings, such as for undo.
    func restoreSeparatorSettings(_ settings: SeparatorSettings) { changeSeparatorSettings { $0 = settings } }

    private func changeSeparatorSettings(_ change: (inout SeparatorSettings) -> Void) {
        let settings = separatorSettings.withLock { settings in
            change(&settings)
            return settings
        }
        if let fileURL { Self.writeSeparatorSettings(settings, to: fileURL) }
        onTypeChange?()
    }

    /// The bundle's separator for this file: chosen, guessed from the text as read, or the type's default.
    private func configured(_ bundle: any LanguageBundle) -> any LanguageBundle {
        guard let choice = bundle.separatorChoice else { return bundle }
        let settings = separatorSettingsValue
        let guessed: Character?
        if let cached = guessedSeparator, cached.version == contentVersion, cached.typeID == bundle.info.id {
            guessed = cached.value
        } else {
            guessed = choice.guessedSeparator(in: String(loadedText.prefix(65_536)))
            guessedSeparator = (contentVersion, bundle.info.id, guessed)
        }
        return choice.configured(separator: settings.separator?.first ?? guessed ?? choice.defaultSeparator,
                                 firstRowIsHeader: settings.firstRowIsHeader)
    }

    nonisolated static func readSeparatorSettings(from url: URL) -> SeparatorSettings? {
        let size = getxattr(url.path, separatorAttribute, nil, 0, 0, 0)
        guard size > 0 else { return nil }
        var data = Data(count: size)
        let read = data.withUnsafeMutableBytes { getxattr(url.path, separatorAttribute, $0.baseAddress, size, 0, 0) }
        guard read == size else { return nil }
        return try? JSONDecoder().decode(SeparatorSettings.self, from: data)
    }

    /// Writes the settings to the file, or removes them when they are the defaults. A file that can't keep them, such
    /// as on some network disks, keeps them only while it is open.
    nonisolated static func writeSeparatorSettings(_ settings: SeparatorSettings, to url: URL) {
        guard settings != SeparatorSettings() else {
            removexattr(url.path, separatorAttribute, 0)
            return
        }
        guard let data = try? JSONEncoder().encode(settings) else { return }
        _ = data.withUnsafeBytes { setxattr(url.path, separatorAttribute, $0.baseAddress, data.count, 0, 0) }
    }
```

Change the `bundle` property to apply them:

```swift
    /// The bundle for this document, or nil for plain text. A type with a separator reads with this file's settings.
    public var bundle: (any LanguageBundle)? {
        let registry = BundleRegistry.builtIn
        let found = if let chosenType { registry.bundle(id: chosenType) } else {
            registry.bundle(forExtension: fileURL?.pathExtension ?? "")
        }
        return found.flatMap { AppSettings.shared.disabledBundles.contains($0.info.id) ? nil : configured($0) }
    }
```

At the start of `read(from url: URL, ofType typeName: String)`, before `let size = Self.fileSize(of: url)`, add:

```swift
        let saved = Self.readSeparatorSettings(from: url) ?? SeparatorSettings()
        separatorSettings.withLock { $0 = saved }
```

In `writeSafely(to:ofType:for:)`, after the `try LineSaveWriting.$snapshot.withValue(snapshot) { … }` block, add:

```swift
        // A save replaces the file, and with it the settings kept on it.
        let settings = separatorSettings.withLock { $0 }
        if settings != SeparatorSettings() { Self.writeSeparatorSettings(settings, to: url) }
```

- [ ] **Step 4: Let `transform` say whether it changed the text**

In `Sources/PlainviewApp/DocumentWindowController+LineWork.swift`, replace `transform(actionName:selectionOnly:keepsCharacters:_:)` with:

```swift
    /// Runs `work` in the background, then applies the result as one undo step. True when the text was replaced.
    /// An invalid document stays as it is, and the problem is shown instead.
    @discardableResult
    func transform(
        actionName: String, selectionOnly: Bool = false, keepsCharacters: Bool = false,
        _ work: @escaping @Sendable (String, FormatOptions) throws -> BundleCommand.Result
    ) async -> Bool {
        // The record list's text can't be changed yet; its menus and buttons are off.
        guard !(surface is RecordListView) else { return false }
        let textView = surface.textView
        let file = expandedFileText
        if file != nil, let problem = recordEditor?.firstProblem {
            NSSound.beep()
            show([problem])
            go(to: problem)
            return false
        }
        let all = NSRange(location: 0, length: textView.string.utf16.count)
        let selected = textView.selectedRange()
        let target = file == nil && selectionOnly && selected.length > 0 ? selected : all
        let text = file?.text ?? (textView.string as NSString).substring(with: target)
        let options = FormatOptions(tabWidth: settings.tabWidth)
        let count = editCount
        let result = await Task.detached(priority: .userInitiated) { Result { try work(text, options) } }.value
        guard count == editCount else { return false } // The text changed meanwhile.

        switch result {
        case .success(.replace(let new)):
            let fileCaret = file?.fileOffset(ofEditorOffset: selected.location) ?? selected.location
            let caret = keepsCharacters ? Self.matchingCaret(fileCaret, in: text, new) : fileCaret
            if file != nil, let recordEditor {
                recordEditor.replaceAll(with: new, actionName: actionName)
            } else {
                guard new != text, textView.shouldChangeText(in: target, replacementString: new) else { return false }
                textView.textStorage?.replaceCharacters(in: target, with: new)
                textView.didChangeText()
                textView.undoManager?.setActionName(actionName)
            }
            textView.setSelectedRange(NSRange(location: min(caret, textView.string.utf16.count), length: 0))
            textView.scrollRangeToVisible(textView.selectedRange())
            return true
        case .success(.newDraft(let new, let bundleID, let notice)):
            guard let controller = NSDocumentController.shared as? DocumentController else { return false }
            do {
                let draft = try controller.openDraft(text: new, type: bundleID, display: window?.isVisible == true)
                if let notice { draft.show(notice: notice) }
            } catch { controller.presentError(error) }
        case .failure(let problem as Diagnostic):
            NSSound.beep()
            let location = file?.editorOffset(ofFileOffset: problem.range.location) ?? problem.range.location + target.location
            let moved = Diagnostic(range: NSRange(location: location, length: problem.range.length),
                                   severity: problem.severity, message: problem.message)
            show([moved])
            go(to: moved)
        case .failure(let error):
            NSDocumentController.shared.presentError(error)
        }
        return false
    }
```

- [ ] **Step 5: The window's separator actions**

Create `Sources/PlainviewApp/DocumentWindowController+Separator.swift`:

```swift
import AppKit
import PlainviewKit

extension DocumentWindowController {
    /// The separator choice of the type in use: in the editor only, as large CSV files use the simplified view for now.
    var separatorChoice: (any SeparatorChoice)? { bundle?.separatorChoice }

    @objc func chooseSeparator(_ sender: Any?) {
        guard let value = (sender as? NSMenuItem)?.representedObject as? String, let separator = value.first else { return }
        setSeparator(separator)
    }

    @objc func chooseOtherSeparator(_ sender: Any?) {
        guard let window, window.attachedSheet == nil, separatorChoice != nil else { return }
        SeparatorSheet(title: "Other Separator", button: "Use").begin(for: window) { [weak self] in self?.setSeparator($0) }
    }

    @objc func toggleFirstRowIsHeader(_ sender: Any?) {
        guard let choice = separatorChoice else { return }
        changeSeparatorSettings(actionName: "First Row Is Header") { $0.setFirstRowIsHeader(!choice.firstRowIsHeader) }
    }

    @objc func convertSeparator(_ sender: Any?) {
        guard let window, window.attachedSheet == nil, separatorChoice != nil else { return }
        SeparatorSheet(title: "Convert Separator To", button: "Convert", offersChoices: true).begin(for: window) { [weak self] separator in
            Task { await self?.convertSeparator(to: separator) }
        }
    }

    /// Reads fields split by `separator`, after collapsing expanded rows, which were laid out with the old one.
    /// One undo step, with the collapsing.
    func setSeparator(_ separator: Character) {
        guard let choice = separatorChoice, separator != choice.separator else { return }
        changeSeparatorSettings(actionName: "Change Separator") { $0.setSeparator(separator) }
    }

    /// Rewrites every row with `separator`, then reads fields split by it, as one undo step that also puts the old
    /// separator back.
    func convertSeparator(to separator: Character) async {
        guard let choice = separatorChoice, separator != choice.separator else { return }
        let before = source.separatorSettingsValue
        guard await transform(actionName: "Convert Separator", { text, _ in
            .replace(try choice.converting(text, to: separator))
        }) else { return }
        source.setSeparator(separator)
        registerSeparatorUndo(restoring: before, actionName: "Convert Separator")
    }

    /// Collapses every expanded row, then changes the settings, as one undo step. Nothing changes when a row is invalid.
    private func changeSeparatorSettings(actionName: String, _ change: (Document) -> Void) {
        guard recordEditor?.collapseAll() != false else { return }
        let before = source.separatorSettingsValue
        change(source)
        registerSeparatorUndo(restoring: before, actionName: actionName)
    }

    /// Registers undo that puts back `settings`, and redo that puts back the settings as they are now.
    private func registerSeparatorUndo(restoring settings: Document.SeparatorSettings, actionName: String) {
        let undo = surface.textView.undoManager
        let current = source.separatorSettingsValue
        undo?.registerUndo(withTarget: self) { controller in
            MainActor.assumeIsolated {
                controller.source.restoreSeparatorSettings(settings)
                controller.registerSeparatorUndo(restoring: current, actionName: actionName)
            }
        }
        undo?.setActionName(actionName)
    }
}
```

Create `Sources/PlainviewApp/SeparatorSheet.swift`:

```swift
import AppKit

/// Asks for a separator: one of the common ones from a menu, or any single character except a quote or a line break.
@MainActor
final class SeparatorSheet: NSObject {
    let alert = NSAlert()
    let popUp = NSPopUpButton(frame: NSRect(x: 0, y: 30, width: 220, height: 26), pullsDown: false)
    let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 220, height: 24))
    private let offersChoices: Bool

    init(title: String, button: String, offersChoices: Bool = false) {
        self.offersChoices = offersChoices
        super.init()
        alert.messageText = title
        field.placeholderString = "One character"
        if offersChoices {
            popUp.addItems(withTitles: WindowStatus.separatorChoices.map(WindowStatus.name(of:)) + ["Other"])
            popUp.target = self
            popUp.action = #selector(choiceChanged(_:))
            field.isEnabled = false
            let accessory = NSView(frame: NSRect(x: 0, y: 0, width: 220, height: 56))
            accessory.addSubview(popUp)
            accessory.addSubview(field)
            alert.accessoryView = accessory
        } else {
            alert.accessoryView = field
        }
        // The button checks the separator first, and ends the sheet itself only once it can use it.
        let confirm = alert.addButton(withTitle: button)
        confirm.target = self
        confirm.action = #selector(confirm(_:))
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = offersChoices ? popUp : field
    }

    /// Shows the sheet on `window`, and calls `onChoose` with the separator once one is chosen.
    /// The sheet keeps itself until it ends.
    func begin(for window: NSWindow, onChoose: @escaping (Character) -> Void) {
        alert.beginSheetModal(for: window) { [self] response in
            guard response == .alertFirstButtonReturn, let separator = chosen else { return }
            onChoose(separator)
        }
    }

    /// The separator chosen, or nil when the field doesn't hold one usable character.
    var chosen: Character? {
        if offersChoices, popUp.indexOfSelectedItem < WindowStatus.separatorChoices.count {
            return WindowStatus.separatorChoices[popUp.indexOfSelectedItem]
        }
        return Self.separator(from: field.stringValue)
    }

    /// One character, one UTF-16 unit, that isn't a quote or a line break. Nil for anything else.
    static func separator(from text: String) -> Character? {
        guard text.count == 1, let character = text.first, character.utf16.count == 1,
              character != "\"", !character.isNewline else { return nil }
        return character
    }

    @objc private func choiceChanged(_ sender: Any?) {
        field.isEnabled = popUp.indexOfSelectedItem == WindowStatus.separatorChoices.count
        if field.isEnabled { alert.window.makeFirstResponder(field) }
    }

    @objc private func confirm(_ sender: Any?) {
        guard chosen != nil else {
            NSSound.beep()
            field.selectText(nil)
            return
        }
        alert.window.sheetParent?.endSheet(alert.window, returnCode: .alertFirstButtonReturn)
    }
}
```

Add a test for `SeparatorSheet.separator(from:)` to `LanguageTests`:

```swift
        @Test func otherSeparatorsAreOneCharacter() {
            #expect(SeparatorSheet.separator(from: "#") == "#")
            #expect(SeparatorSheet.separator(from: "") == nil)
            #expect(SeparatorSheet.separator(from: "ab") == nil)
            #expect(SeparatorSheet.separator(from: "\"") == nil)
            #expect(SeparatorSheet.separator(from: "😀") == nil)
        }
```

- [ ] **Step 6: Apply the settings when the type is applied**

In `Sources/PlainviewApp/DocumentWindowController.swift`:

1. Next to the other stored properties (for example after `private(set) var recordEditor: RecordEditor?`), add:

```swift
    /// The type and separator settings the editor's expanded records were made with, to know when they no longer fit.
    private var appliedRecordKey: String?
```

2. In `applyType()`, after `status.onlyListTypes = currentKind != .editor`, add:

```swift
        status.separator = bundle?.separatorChoice?.separator
```

3. In `applyType()`, replace

```swift
        // A type without records would save the expanded text as it is, so collapse it first.
        if let recordEditor, !recordEditor.records.isEmpty, bundle?.recordExpander == nil {
            recordEditor.replaceAll(with: recordEditor.fileText.text, actionName: "Change File Type")
        }
        recordEditor?.expander = bundle?.recordExpander
        editor.controller.grammar = bundle?.grammar
```

with

```swift
        // A type without records would save the expanded text as it is, and another type or separator would read it
        // with the wrong rules, so collapse it first.
        let recordKey = Self.recordKey(bundle)
        if let recordEditor, !recordEditor.records.isEmpty, bundle?.recordExpander == nil || recordKey != appliedRecordKey {
            recordEditor.replaceAll(with: recordEditor.fileText.text, actionName: "Change File Type")
        }
        appliedRecordKey = recordKey
        recordEditor?.expander = bundle?.recordExpander
        recordEditor?.finder = bundle?.recordFinder
        editor.controller.grammar = bundle?.grammar
        editor.controller.tokenizer = bundle?.tokenizer
```

4. Add next to `typeDidChange`:

```swift
    /// What decides how expanded records read: the type, and its separator and header setting if it has them.
    static func recordKey(_ bundle: (any LanguageBundle)?) -> String? {
        guard let bundle else { return nil }
        guard let choice = bundle.separatorChoice else { return bundle.info.id }
        return "\(bundle.info.id) \(choice.separator) \(choice.firstRowIsHeader)"
    }
```

5. In `connectSurface()`, inside `if let editor = surface as? EditorView {`, after `recordEditor = records`, add:

```swift
            editor.controller.expandedRanges = { [weak records] in records?.records.records.map(\.range) ?? [] }
```

6. In `isAvailable(_:)`, in the editor `switch`, before `default: return true`, add:

```swift
        case #selector(chooseSeparator(_:)), #selector(chooseOtherSeparator(_:)), #selector(toggleFirstRowIsHeader(_:)):
            return separatorChoice != nil && window?.attachedSheet == nil
        case #selector(convertSeparator(_:)): return separatorChoice != nil && window?.attachedSheet == nil
```

and in `isAvailable(_:in:)` (the list), before `default: return true`, add:

```swift
        case #selector(chooseSeparator(_:)), #selector(chooseOtherSeparator(_:)), #selector(toggleFirstRowIsHeader(_:)),
             #selector(convertSeparator(_:)):
            return false
```

7. In `validateMenuItem(_:)` (the `NSMenuItemValidation` extension at the bottom), before `return isAvailable(item.action)`, add:

```swift
        if item.action == #selector(chooseSeparator(_:)) {
            item.state = (item.representedObject as? String)?.first == separatorChoice?.separator ? .on : .off
        }
        if item.action == #selector(chooseOtherSeparator(_:)) {
            let separator = separatorChoice?.separator
            item.state = separator.map { !WindowStatus.separatorChoices.contains($0) } == true ? .on : .off
        }
        if item.action == #selector(toggleFirstRowIsHeader(_:)) {
            item.state = separatorChoice?.firstRowIsHeader == true ? .on : .off
        }
```

8. In `init(document:settings:)`, change the status bar to pass the separator menu's action:

```swift
        statusBar = NSHostingView(rootView: StatusBar(
            status: status, chooseType: { document.chooseType($0) }, showFirstProblem: { actions.showFirstProblem?() },
            stopWork: { actions.stopWork?() }, chooseSeparator: { actions.chooseSeparator?($0) }))
```

and after `actions.stopWork = { [weak self] in self?.stopLineWork(nil) }`, add:

```swift
        actions.chooseSeparator = { [weak self] separator in
            guard let self else { return }
            if let separator { setSeparator(separator) } else { chooseOtherSeparator(nil) }
        }
```

In `final class StatusActions`, add `var chooseSeparator: ((Character?) -> Void)?`.

- [ ] **Step 7: The status bar and the View menu**

In `Sources/PlainviewApp/StatusViews.swift`, in `WindowStatus` after `var typeID = Document.plainTextID`, add:

```swift
    /// How fields are separated, for a type with a separator. Nil hides the separator menu.
    var separator: Character?

    /// The separators offered in menus, before Other.
    static let separatorChoices: [Character] = [",", ";", "\t", "|"]

    /// A separator's name, such as Comma, or the character in quotes.
    static func name(of separator: Character) -> String {
        switch separator {
        case ",": "Comma"
        case ";": "Semicolon"
        case "\t": "Tab"
        case "|": "Pipe"
        default: "“\(separator)”"
        }
    }
```

In `struct StatusBar`, add the property `let chooseSeparator: (Character?) -> Void` after `let stopWork: () -> Void`, and after the file type `Picker` block (after its `.fixedSize()` and the closing brace of the `else`), add:

```swift
            if let separator = status.separator {
                Menu(WindowStatus.name(of: separator)) {
                    ForEach(WindowStatus.separatorChoices, id: \.self) { choice in
                        Button(WindowStatus.name(of: choice)) { chooseSeparator(choice) }
                    }
                    Divider()
                    Button("Other…") { chooseSeparator(nil) }
                }
                .menuStyle(.borderlessButton)
                .controlSize(.small)
                .fixedSize()
                .help("How fields are separated")
                .accessibilityLabel("Separator")
            }
```

If another place constructs `StatusBar` (search with `grep -rn "StatusBar(" Sources Tests`), pass `chooseSeparator: { _ in }` there.

In `Sources/PlainviewApp/MainMenu.swift`, in `viewMenu()`, after the line adding "Add Record Below", add:

```swift
        menu.addItem(.separator())
        let separators = NSMenu(title: "Separator")
        for (title, value) in [("Comma", ","), ("Semicolon", ";"), ("Tab", "\t"), ("Pipe", "|")] {
            item(separators, title, #selector(DocumentWindowController.chooseSeparator(_:))).representedObject = value
        }
        separators.addItem(.separator())
        item(separators, "Other…", #selector(DocumentWindowController.chooseOtherSeparator(_:)))
        submenu(menu, separators)
        item(menu, "First Row Is Header", #selector(DocumentWindowController.toggleFirstRowIsHeader(_:)))
        item(menu, "Convert Separator To…", #selector(DocumentWindowController.convertSeparator(_:)))
```

- [ ] **Step 8: Run the tests**

Run: `swift test --filter "LanguageTests|MenuTests|DocumentTests|WindowTests"`
Expected: all pass. If a `MenuTests` test lists every View menu item and fails only because of the new items, add them to its expected list.

Then run the whole suite: `swift test 2>&1 | grep -E "✘|Test run with|error:"` → every suite passes.

- [ ] **Step 9: Commit**

```bash
git add Sources/PlainviewApp Tests/PlainviewAppTests
git commit -m "feat: choose CSV separators and the header row, and convert separators

Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>"
```

---

### Task 8: README, checks by hand and the write-up

**Files:**
- Modify: `README.md`
- Create: `docs/superpowers/results/csv-stage1.md`

- [ ] **Step 1: Describe CSV in the README**

In `README.md`, after the "**JSON, JSONL and YAML.**" bullet, add:

```markdown
- **CSV and TSV.** Colors, error checking and Format, which quotes only what needs it. Expand up to 10 rows at a time to read and edit them with each value next to its column's name; they're saved as rows again. Plainview notices semicolon and pipe files, and you can choose any separator in the status bar or under View > Separator, turn off View > First Row Is Header, or rewrite the file with another separator using View > Convert Separator To…. Plainview remembers these settings for each file. CSV and TSV files over 5 MB open in the simplified view for now.
```

- [ ] **Step 2: Build the app and check it by hand**

Run: `scripts/build-app.sh`

Make two files in the scratchpad: a CSV with a header, a row with a quoted comma, a row with a line break in a quoted field, a row with too few fields and a blank row; and a semicolon CSV. Open each with `build/Plainview.app/Contents/MacOS/Plainview <file>` and check, in light and dark mode:

1. Colors: purple header names, dimmed commas and quotes, blue numbers.
2. The problems in the status bar name the right lines.
3. ▸ on each row's first line only; expanding the two-line row shows `label: value` lines, continued indented; line numbers after it skip one.
4. Editing a value and waiting a second: the file on disk has the row with quotes only where needed.
5. Format, then one Undo.
6. The semicolon file shows "Semicolon" in the status bar; choosing Comma, then Undo.
7. View > First Row Is Header off and on; reopening the file keeps the choice.
8. Convert Separator To… Semicolon, then Undo.

- [ ] **Step 3: Write up the results**

Create `docs/superpowers/results/csv-stage1.md` with: what was built, the full-suite result, each check by hand with pass or fail, and anything left for stage 2.

- [ ] **Step 4: Commit**

```bash
git add README.md docs/superpowers/results/csv-stage1.md
git commit -m "docs: CSV and TSV in the README, stage 1 results

Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>"
```

Stop here and ask before merging `csv-small` into `main`.

---

## Notes and decisions made while planning

- **No Info.plist change.** The app already opens any file (`public.data`).
- **Unclosed quotes** end their field at the end of the quote's line, so the rest of the file still reads as rows. The spec was updated to say so.
- **The header is the first row at offset 0.** It and every row of a file without a header expand with numbered labels.
- **Each expanded row keeps the labels and original row it was expanded with** (`RecordContext`), so editing the header row while other rows are expanded can't make them collapse with the wrong labels, and unchanged fields keep their quotes.
- **Changing the separator or the header setting collapses expanded rows first, as one undo step with the change**, so undo puts back both the rows and the settings they were laid out with.
- **Guessing reads the file as last read from disk**, once per read, so the guess doesn't change while you type.
- **Large CSV files keep the simplified view** (`canUseRecordList`), with no separator menu, until stage 2.
```
