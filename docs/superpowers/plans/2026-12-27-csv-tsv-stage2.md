# CSV and TSV, stage 2 (large files) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** CSV and TSV files over 5 MB open in the record list, one list row per CSV row, with line numbers that match the file, ↵ for line breaks inside fields, colors, error checking, Find, Go to Line, expanding and editing rows, deleting and adding rows, and Format and Convert Separator in the background.

**Architecture:** The record list already works on rows of a mapped file (`LineList`), read through a list of changes (`LineEdits`), and saved by copying unchanged bytes (`LineFileWriter`). Today a row is a line. This plan lets a bundle give a *row scanner* that finds where rows end in the file's bytes, following quotes, so that a row can hold line breaks. Every part that works per row (changes, saving, Find, deleting, adding, expanding) then works for CSV unchanged. What does change is everything that names a *line*: the numbers in the gutter, "Line N" in problems, and Go to Line, which now go through a sorted list of the rows that span more than one line.

**Tech Stack:** Swift 6, SwiftPM, Swift Testing, AppKit (NSTableView record list).

**Design:** `docs/superpowers/specs/2026-12-26-csv-tsv-design.md`, sections 1–4 (large files: section 4). Stage 1 results: `docs/superpowers/results/csv-stage1.md`.

---

## Background every task needs

- **Run tests:** `swift test --filter <Suite>`; the whole suite: `swift test 2>&1 | grep -E "✘|Test run with|error:"` (about 3 minutes). `LargeJSONLTests.closingWhileFormatRunsDropsItAndItsFile` counts temporary files machine-wide and can fail when other test processes run; rerun it alone before treating a failure as real.
- **Commits:** on the `csv-large` branch, messages end with `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`. Stage only the files you changed (`git add <paths>`). Don't merge, push or change git config.
- **JSONL must not change.** Every existing test passes unchanged. Where this plan generalizes code JSONL uses (`LineList.byteRange`, `LineChecker`, `LineTransform`, `LineFileWriter`), the JSONL path (no row scanner) must give exactly today's results.
- **Words:** a *row* is what the list shows on one table row: a JSONL line, or a CSV row, which may span several *file lines*. Code keeps the existing names (`line:` parameters in `LineList`, `LineEdits`, `RecordListView` mean rows); new API says `row` or `fileLine` explicitly.
- **What a file line is, for CSV in the list:** lines end at `\n`, `\r\n` or a lone `\r`. (The small-file editor also breaks lines at U+2028, U+2029 and U+0085; the list doesn't, as for JSONL today. Write that down in the results.)
- **The CSV rules** are in `Sources/CSVBundle/CSVParser.swift`: a quote opens a quoted field only at the start of a field (start of a row or right after the separator); `""` inside a quoted field is a literal quote; a row ends at a line break outside quotes; a quoted field that runs past `quotedLineLimit` (1,000) line breaks or `quotedLengthLimit` (1,000,000) UTF-16 units, or to the end of the text, is *unclosed*: its row ends at the first line break after the opening quote. `nextRowStart(_:from:end:unclosed:unclosedReachedEnd:)` is the reference implementation; the byte scanner in Task 2 must agree with it exactly.

## File structure

| File | Change |
|---|---|
| `Sources/PlainviewKit/RowScanner.swift` | **New.** `RowScanner` protocol, `RowScan`, `RowSpan`, and `LineBreakCount` (counting file lines in text). |
| `Sources/PlainviewKit/LanguageBundle.swift` | `RecordFinder.rowScanner` (default nil); `RecordExpander.checkRow(_:context:)`, `isBlankRow(_:)`, `emptyRecord(context:)`; `RecordContext.lineBreak`; `canUseRecordList` allows bundles with a row scanner. |
| `Sources/PlainviewKit/LineFile.swift` | `LineList` row mode: an optional scanner, spans of multi-line rows, `fileLine(ofRow:)`, `row(containingFileLine:)`, scanning through the scanner, row endings that may be a lone CR; `LineEndings.cr`. |
| `Sources/PlainviewKit/LineDocument.swift` | `fileLine(ofLine:)` and `line(containingFileLine:)` through changes. |
| `Sources/PlainviewKit/LineFileWriter.swift` | Output carries the new file's spans in row mode. |
| `Sources/PlainviewKit/LineTransform.swift` | Row mode: rows may hold line feeds, keep their own endings, the bundle decides what's blank, output carries spans. |
| `Sources/PlainviewKit/LineChecker.swift` | Checks rows with `checkRow(_:context:)`, names file lines, and asks the expander what's blank. |
| `Sources/CSVBundle/CSVRowScanner.swift` | **New.** The quote-aware byte scanner. |
| `Sources/CSVBundle/CSVParser.swift`, `CSVRecordExpander.swift`, `CSVLanguage.swift` | `rowScanner`, `checkRow`, `isBlankRow`, `emptyRecord`, line breaks in changed fields. |
| `Sources/PlainviewEditor/RowText.swift` | Colors from a tokenizer; ↵ for line breaks. |
| `Sources/PlainviewEditor/RecordListView.swift`, `RecordListView+Records.swift` | Scanning through the scanner, file line numbers in the gutter and accessibility labels, Go to Line by file line, context for expanded rows, the header row. |
| `Sources/PlainviewApp/Document.swift`, `DocumentWindowController*.swift` | CSV in the list: choosing the list, guessing the separator from the file, building lists with the scanner, saving and reloading, separator and header changes, Format and Convert, Add Record Below. |
| `README.md`, `docs/superpowers/results/csv-stage2.md` | Docs and results. |

---

### Task 1: Row scanner types and `LineList` row mode

**Files:**
- Create: `Sources/PlainviewKit/RowScanner.swift`
- Modify: `Sources/PlainviewKit/LineFile.swift`, `Sources/PlainviewKit/LanguageBundle.swift` (only `RecordFinder.rowScanner` here)
- Test: `Tests/PlainviewKitTests/RowModeTests.swift` (new)

- [ ] **Step 1: Write the failing tests**

The tests use a tiny fake scanner so `LineList` can be tested without CSV: rows end at `\n` except when the `\n` comes right after a `\` (an escaped line break stays in the row).

```swift
import Foundation
import Testing
@testable import PlainviewKit

/// Rows end at line breaks, except one right after a backslash, which stays in its row.
struct BackslashScanner: RowScanner {
    func scanRows(in bytes: UnsafeRawBufferPointer, from start: Int, until stop: Int) -> RowScan {
        var scan = RowScan(end: start)
        var row = 0
        var extra = 0
        var i = start
        while i < bytes.count {
            let byte = bytes[i]
            if byte == 0x0A || byte == 0x0D {
                let width = byte == 0x0D && i + 1 < bytes.count && bytes[i + 1] == 0x0A ? 2 : 1
                if i > start, bytes[i - 1] == 0x5C {   // escaped: a file line inside the row
                    extra += 1
                    i += width
                    continue
                }
                scan.endings.insert(width == 2 ? .crlf : byte == 0x0D ? .cr : .lf)
                if extra > 0 { scan.spans.append(RowSpan(row: row, extraLines: extra)) }
                i += width
                scan.starts.append(UInt32(i))
                scan.end = i
                row += 1
                extra = 0
                if i >= stop { return scan }
                continue
            }
            i += 1
        }
        // The last row, without a line break.
        if extra > 0 { scan.spans.append(RowSpan(row: row, extraLines: extra)) }
        scan.end = bytes.count
        return scan
    }
}

@Suite struct RowModeTests {
    func list(_ text: String, chunk: Int = LineFile.chunkSize) throws -> LineList {
        var list = LineList(file: try LineFile(data: Data(text.utf8)), scanner: BackslashScanner())
        while list.scan(next: chunk) {}
        return list
    }

    @Test func rowsCanHoldLineBreaks() throws {
        let list = try list("a\nb\\\nc\nd\n")
        #expect(list.count == 3)
        #expect(list.text(ofLine: 0) == "a")
        #expect(list.text(ofLine: 1) == "b\\\nc")
        #expect(list.text(ofLine: 2) == "d")
        #expect(list.endsWithBreak)
    }

    @Test func fileLinesCountTheLinesInsideRows() throws {
        let list = try list("a\nb\\\nc\\\nd\ne\nf")
        #expect((0..<4).map { list.fileLine(ofRow: $0) } == [0, 1, 4, 5])
        #expect((0..<6).map { list.row(containingFileLine: $0) } == [0, 1, 1, 1, 2, 3])
        #expect(list.spans == [RowSpan(row: 1, extraLines: 2)])
    }

    @Test func aLastRowWithoutABreakIsCountedOnceComplete() throws {
        let list = try list("a\nb\\\nc")
        #expect(list.count == 2)
        #expect(list.text(ofLine: 1) == "b\\\nc")
        #expect(!list.endsWithBreak)
        #expect(list.fileLine(ofRow: 1) == 1)
        #expect(list.row(containingFileLine: 2) == 1)
    }

    @Test func scanningInSmallChunksFindsTheSameRows() throws {
        let text = (0..<200).map { $0 % 7 == 0 ? "r\($0)\\\nmore" : "r\($0)" }.joined(separator: "\n") + "\n"
        let whole = try list(text)
        for chunk in [1, 2, 3, 5, 64] {
            let chunked = try list(text, chunk: chunk)
            #expect(chunked.starts == whole.starts)
            #expect(chunked.spans == whole.spans)
        }
    }

    @Test func rowEndingsMayBeALoneCarriageReturn() throws {
        let list = try list("a\rb\r\nc\n")
        #expect((0..<3).map { list.text(ofLine: $0) } == ["a", "b", "c"])
        #expect(list.ending(ofLine: 0) == Data("\r".utf8))
        #expect(list.ending(ofLine: 1) == Data("\r\n".utf8))
        #expect(list.endings == [.cr, .crlf, .lf])
    }

    @Test func aListMadeFromStartsKeepsItsSpans() throws {
        let scanned = try list("a\nb\\\nc\nd\n")
        let made = LineList(file: scanned.file, starts: scanned.starts, endings: scanned.endings,
                            spans: scanned.spans, scanner: BackslashScanner())
        #expect(made.isComplete)
        #expect(made.fileLine(ofRow: 2) == 3)
        #expect(made.scanner != nil)
    }

    @Test func listsWithoutAScannerAreAsBefore() throws {
        var plain = LineList(file: try LineFile(data: Data("a\nb\\\nc\n".utf8)))
        plain.scanAll()
        #expect(plain.count == 3)
        #expect(plain.spans.isEmpty)
        #expect(plain.fileLine(ofRow: 2) == 2)
        #expect(plain.row(containingFileLine: 2) == 2)
    }

    @Test func lineBreaksAreCountedAsTheListCountsThem() {
        #expect(LineBreakCount.in("a\nb\r\nc\rd") == 3)
        #expect(LineBreakCount.in("\r\n") == 1)
        #expect(LineBreakCount.in("") == 0)
        #expect(LineBreakCount.before(4, in: "a\r\nb\nc") == 1)   // UTF-16 offset 4 is "\n" after b
    }
}
```

- [ ] **Step 2: Run them and see them fail**

Run: `swift test --filter RowModeTests` — expected: build errors (`RowScanner`, `RowScan`, `RowSpan`, `LineBreakCount` and the new `LineList` API don't exist).

- [ ] **Step 3: Add the types**

`Sources/PlainviewKit/RowScanner.swift`:

```swift
import Foundation

/// Finds where rows end in a file's bytes, for formats whose rows can hold line breaks, such as CSV with quoted
/// fields. Rows are restarting points: scanning always starts at a row's start, so a scanner keeps no state.
public protocol RowScanner: Sendable {
    /// Scans rows starting at `start`, which is a row's start, while rows start before `stop`, reading as far into
    /// `bytes` (the whole file) as each row needs, past `stop` if a row goes on. Rows are numbered from 0 at `start`
    /// in the result's spans.
    func scanRows(in bytes: UnsafeRawBufferPointer, from start: Int, until stop: Int) -> RowScan
}

/// What a scan found.
public struct RowScan: Sendable, Equatable {
    /// The start of each row after the first, in order: the offset just past the line break that ended the row before.
    /// A line break at the very end of the file gives a start equal to the file's size, as `LineList` keeps for
    /// JSONL.
    public var starts: [UInt32] = []
    /// The kinds of line break that ended rows.
    public var endings: LineEndings = []
    /// Rows, numbered from 0 at the scan's start, that hold line breaks, and how many.
    public var spans: [RowSpan] = []
    /// Where the scan stopped: the last start found, or the file's size when the last row ran to the end of the file.
    public var end: Int

    public init(end: Int) { self.end = end }
}

/// A row that spans more than one file line.
public struct RowSpan: Sendable, Equatable, Hashable {
    public var row: Int
    /// The line breaks inside the row.
    public var extraLines: Int

    public init(row: Int, extraLines: Int) {
        self.row = row
        self.extraLines = extraLines
    }
}

/// File lines in text as the record list counts them: lines end at `\n`, `\r\n` or a lone `\r`.
public enum LineBreakCount {
    public static func `in`(_ text: String) -> Int { before(text.utf16.count, in: text) }

    /// Line breaks that end before UTF-16 offset `offset`: a `\r\n` counts once, at its `\r`.
    public static func before(_ offset: Int, in text: String) -> Int {
        var count = 0
        var previousWasCR = false
        for (index, unit) in text.utf16.enumerated() {
            if index >= offset { break }
            if unit == 0x0D { count += 1 }
            else if unit == 0x0A, !previousWasCR { count += 1 }
            previousWasCR = unit == 0x0D
        }
        return count
    }
}
```

In `LanguageBundle.swift`, add to `RecordFinder` a requirement with a default:

```swift
    /// Finds rows in a file's bytes for the record list, or nil when the list can't show this format.
    var rowScanner: (any RowScanner)? { get }
```
```swift
extension RecordFinder {
    public var rowScanner: (any RowScanner)? { nil }
}
```
(Keep the existing extension's `scanRecordStarts` default; add `rowScanner` to it.)

In `LineFile.swift`:

1. `LineEndings` gets `public static let cr = LineEndings(rawValue: 4)`, and `init(of ending: Data)` returns `.crlf` for 2 bytes, `.cr` for a lone `0x0D`, `.lf` otherwise. `hasOneLineEnding`: `endings != [.lf, .crlf]` becomes "exactly one kind" (`endings.rawValue.nonzeroBitCount <= 1`); in the fallback that reads the file, treat a row start not preceded by `\n` as a lone CR kind.
2. `LineList` gets:

```swift
    /// Finds rows in row mode, such as for CSV; nil for JSONL, whose rows are lines.
    public let scanner: (any RowScanner)?
    /// Rows that hold line breaks, sorted by row, in row mode.
    public private(set) var spans: [RowSpan] = []
    /// `spanLines[i]`: the line breaks inside `spans[0..<i]`. One longer than `spans`.
    private var spanLines: [Int] = [0]
```

   - `init(file:)` stays and sets `scanner = nil`. Add `init(file: LineFile, scanner: (any RowScanner)?)`.
   - `init(file:starts:endings:)` gains `spans: [RowSpan] = []` and `scanner: (any RowScanner)? = nil` parameters, and builds `spanLines`.
   - `scan(next:)`: with a scanner, `let scan = file.data.withUnsafeBytes { scanner.scanRows(in: $0, from: scanned, until: min(scanned + length, file.data.count)) }` then `add(scan)`; without, as today.
   - `public mutating func add(_ scan: RowScan)`: appends `scan.starts` (same preconditions as `add(_:endings:through:)`), forms the union of endings, appends spans with `row + (starts.count - 1)` taken *before* appending the starts, extends `spanLines`, and sets `scanned = scan.end`.
   - `byteRange(ofLine:)`: when the next start isn't preceded by `\n`, the row ends in a lone `\r`:

```swift
    public func byteRange(ofLine line: Int) -> Range<Int> {
        let start = Int(starts[line])
        guard line + 1 < starts.count else { return start..<file.data.count }
        var end = Int(starts[line + 1])
        if end > start, file.data[end - 1] == 0x0A {
            end -= 1
            if end > start, file.data[end - 1] == 0x0D { end -= 1 }
        } else if end > start, file.data[end - 1] == 0x0D {
            end -= 1
        }
        return start..<end
    }
```

   (Without a scanner every next start follows a `\n`, so JSONL is unchanged.) `keepsCarriageReturn(ofLine:)`: an ending of 1 byte that is `\r` doesn't keep a carriage return either; leave the formula, it already returns false for 1.
   - `fileLine(ofRow:)` and `row(containingFileLine:)`:

```swift
    /// The file line, from 0, where a row starts.
    public func fileLine(ofRow row: Int) -> Int {
        var low = 0, high = spans.count   // spans before `row`
        while low < high {
            let mid = (low + high) / 2
            if spans[mid].row < row { low = mid + 1 } else { high = mid }
        }
        return row + spanLines[low]
    }

    /// The row holding a file line, from 0. Past the last row, the row it would be.
    public func row(containingFileLine line: Int) -> Int {
        var low = 0, high = spans.count   // spans that start at or before `line`
        while low < high {
            let mid = (low + high) / 2
            if spans[mid].row + spanLines[mid] <= line { low = mid + 1 } else { high = mid }
        }
        guard low > 0 else { return line }
        let span = spans[low - 1]
        let first = span.row + spanLines[low - 1]
        if line <= first + span.extraLines { return span.row }
        return line - spanLines[low]
    }

    /// The line breaks inside rows `range`.
    public func extraLines(inRows range: Range<Int>) -> Int {
        fileLine(ofRow: range.upperBound) - range.upperBound - (fileLine(ofRow: range.lowerBound) - range.lowerBound)
    }
```

   - `Equatable` stays as it is (file id, starts count, scanned).

- [ ] **Step 4: Run the tests**

Run: `swift test --filter "RowModeTests|LineFileTests|LineListTests"` (whichever suites test `LineFile.swift` today; find them with `grep -l "LineList(" Tests/PlainviewKitTests`). Expected: all pass.

- [ ] **Step 5: Commit**

```bash
git add Sources/PlainviewKit/RowScanner.swift Sources/PlainviewKit/LineFile.swift Sources/PlainviewKit/LanguageBundle.swift Tests/PlainviewKitTests/RowModeTests.swift
git commit -m "feat(list): rows that hold line breaks, found by a bundle's row scanner

Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>"
```

---

### Task 2: The CSV row scanner

**Files:**
- Create: `Sources/CSVBundle/CSVRowScanner.swift`
- Modify: `Sources/CSVBundle/CSVParser.swift` (`rowScanner`)
- Test: `Tests/CSVBundleTests/CSVRowScannerTests.swift` (new)

The scanner works on UTF-8 bytes. The quote (`0x22`), CR and LF are single bytes. The separator is one UTF-16 unit (`CSVParser.isUsableSeparator`), which is 1–3 bytes in UTF-8: match its whole byte sequence. The quoted-field limits count UTF-16 units: a byte that isn't a continuation byte (`0x80…0xBF`) is one unit, and a 4-byte lead byte (`0xF0…0xF4`) is two.

- [ ] **Step 1: Write the failing tests**

```swift
import Foundation
import Testing
@testable import CSVBundle
@testable import PlainviewKit

@Suite struct CSVRowScannerTests {
    /// Row starts as UTF-16 offsets, from the bytes scanner, for comparing with `CSVParser.recordStarts`.
    func byteStarts(_ text: String, separator: Character = ",", chunk: Int = 1 << 20) throws -> [Int] {
        let file = try LineFile(data: Data(text.utf8))
        var list = LineList(file: file, scanner: CSVParser(separator: separator).rowScanner)
        while list.scan(next: chunk) {}
        let utf8 = Array(text.utf8)
        func utf16Offset(_ byte: Int) -> Int { String(decoding: utf8[0..<byte], as: UTF8.self).utf16.count }
        return (0..<list.count).map { utf16Offset(Int(list.starts[$0])) }
    }

    func parserStarts(_ text: String, separator: Character = ",") -> [Int] {
        let ns = text as NSString
        guard ns.length > 0 else { return [] }
        var starts = CSVParser(separator: separator).recordStarts(in: ns, range: NSRange(location: 0, length: ns.length),
                                                                   limit: .max)
        // `recordStarts` gives the start of the empty text after a final line break only as `count` hides it.
        if let last = starts.last, last == ns.length { starts.removeLast() }
        return starts
    }

    @Test func quotedLineBreaksStayInTheirRow() throws {
        let text = "a,b\n1,\"x\ny\"\n2,z\n"
        #expect(try byteStarts(text) == [0, 4, 12])
        var list = LineList(file: try LineFile(data: Data(text.utf8)), scanner: CSVParser(separator: ",").rowScanner)
        list.scanAll()
        #expect(list.spans == [RowSpan(row: 1, extraLines: 1)])
        #expect(list.fileLine(ofRow: 2) == 3)
    }

    @Test func aQuoteOpensAFieldOnlyAtItsStart() throws {
        #expect(try byteStarts("a,b\"c\nd\n") == [0, 6])
    }

    @Test func doubledQuotesStayInTheField() throws {
        #expect(try byteStarts("\"a\"\"\nb\",c\nd\n") == [0, 11])
    }

    @Test func anUnclosedQuoteEndsItsRowAtTheFirstLineBreakAfterIt() throws {
        #expect(try byteStarts("a\n\"b\nc\nd") == parserStarts("a\n\"b\nc\nd"))
        #expect(try byteStarts("a\n\"b\nc\nd") == [0, 2, 5, 7])
    }

    @Test func aQuotedFieldPastAThousandLineBreaksIsUnclosed() throws {
        let text = "x\n\"" + String(repeating: "l\n", count: 1001) + "end\"\ny\n"
        #expect(try byteStarts(text) == parserStarts(text))
    }

    @Test func aQuotedFieldPastAMillionUnitsIsUnclosed() throws {
        let text = "x\n\"" + String(repeating: "é", count: 1_000_001) + "\"\ny\n"   // é: 1 unit, 2 bytes
        #expect(try byteStarts(text) == parserStarts(text))
        let emoji = "x\n\"" + String(repeating: "😀", count: 500_001) + "\"\ny\n"   // 2 units, 4 bytes
        #expect(try byteStarts(emoji) == parserStarts(emoji))
    }

    @Test func multiByteSeparatorsWork() throws {
        let text = "a§\"b\nc\"§d\ne§f\n"
        #expect(try byteStarts(text, separator: "§") == parserStarts(text, separator: "§"))
    }

    @Test func crlfAndLoneCRBothEndRows() throws {
        #expect(try byteStarts("a\r\nb\rc\n\"d\re\"\n") == [0, 3, 5, 7])
    }

    @Test func randomTextsAgreeWithTheParser() throws {
        var generator = SeededGenerator(seed: 42)
        let pieces = ["a", "1", ",", ";", "\"", "\"\"", "\n", "\r\n", "\r", " ", "é", "😀", "§"]
        for _ in 0..<2_000 {
            let text = (0..<Int.random(in: 0...40, using: &generator))
                .map { _ in pieces.randomElement(using: &generator)! }.joined()
            for separator: Character in [",", ";", "§"] {
                for chunk in [1, 3, 1 << 20] {
                    #expect(try byteStarts(text, separator: separator, chunk: chunk) == parserStarts(text, separator: separator),
                            "\(text.debugDescription) with \(separator) in chunks of \(chunk)")
                }
            }
        }
    }

    @Test func spansCountTheLineBreaksInsideRows() throws {
        var generator = SeededGenerator(seed: 7)
        let pieces = ["a", ",", "\"", "\n", "\r\n", "\r"]
        for _ in 0..<1_000 {
            let text = (0..<Int.random(in: 0...30, using: &generator)).map { _ in pieces.randomElement(using: &generator)! }.joined()
            var list = LineList(file: try LineFile(data: Data(text.utf8)), scanner: CSVParser(separator: ",").rowScanner)
            list.scanAll()
            for row in 0..<list.count {
                let before = String(decoding: Array(text.utf8)[0..<Int(list.starts[row])], as: UTF8.self)
                #expect(list.fileLine(ofRow: row) == LineBreakCount.in(before), "\(text.debugDescription) row \(row)")
            }
        }
    }

    @Test func scanningIsFast() throws {
        let row = "12345,\"some text, quoted\",more text here,\"a\nb\",3.14159\n"
        let text = String(repeating: row, count: 2_000_000)   // about 110 MB
        let file = try LineFile(data: Data(text.utf8))
        var list = LineList(file: file, scanner: CSVParser(separator: ",").rowScanner)
        let start = ContinuousClock.now
        list.scanAll()
        let elapsed = ContinuousClock.now - start
        #expect(list.count == 2_000_000)
        #expect(elapsed < .seconds(3), "\(elapsed)")   // the design asks for about 2 s per GB in release
    }
}
```

`SeededGenerator` already exists in the test targets (`grep -rn "struct SeededGenerator" Tests`); if CSVBundleTests has none, copy it into this file.

- [ ] **Step 2: Run them and see them fail**

Run: `swift test --filter CSVRowScannerTests` — expected: build error (`rowScanner` doesn't exist on `CSVParser`).

- [ ] **Step 3: Write the scanner**

`Sources/CSVBundle/CSVRowScanner.swift`:

```swift
import Foundation
import PlainviewKit

/// Finds CSV rows in UTF-8 bytes by the same rules as `CSVParser.nextRowStart(_:from:end:unclosed:unclosedReachedEnd:)`.
struct CSVRowScanner: RowScanner {
    /// The separator's UTF-8 bytes: 1 to 3 of them.
    let separator: [UInt8]

    init(separator: Character) {
        self.separator = Array(String(separator).utf8)
    }

    func scanRows(in bytes: UnsafeRawBufferPointer, from start: Int, until stop: Int) -> RowScan {
        var scan = RowScan(end: start)
        let end = bytes.count
        var rowStart = start
        var row = 0
        while rowStart < end {
            let (next, extra, ending) = nextRow(bytes, from: rowStart, end: end)
            if extra > 0 { scan.spans.append(RowSpan(row: row, extraLines: extra)) }
            guard let ending else {   // the last row, without a line break
                scan.end = end
                return scan
            }
            scan.endings.insert(ending)
            scan.starts.append(UInt32(next))
            scan.end = next
            rowStart = next
            row += 1
            if next >= stop { break }
        }
        return scan
    }

    /// Where the row starting at `start` ends: the next row's start, the line breaks inside the row, and the kind of
    /// line break that ended it, or nil when it ran to `end`.
    private func nextRow(_ b: UnsafeRawBufferPointer, from start: Int, end: Int) -> (Int, Int, LineEndings?) {
        var i = start
        var extra = 0
        while true {
            if i < end, b[i] == 0x22 {
                let open = i
                var j = i + 1
                var breaks = 0
                var units = 0   // UTF-16 units after the opening quote, as `j - open - 1` counts them in the parser
                var closed = false
                while j < end, units + 1 <= CSVParser.quotedLengthLimit {
                    let byte = b[j]
                    if byte == 0x22 {
                        if j + 1 < end, b[j + 1] == 0x22 { j += 2; units += 2; continue }
                        closed = true
                        j += 1
                        break
                    }
                    if byte == 0x0A || byte == 0x0D {
                        breaks += 1
                        if breaks > CSVParser.quotedLineLimit { break }
                        if byte == 0x0D, j + 1 < end, b[j + 1] == 0x0A { j += 2; units += 2; continue }
                    }
                    if byte & 0xC0 != 0x80 { units += byte >= 0xF0 ? 2 : 1 }
                    j += 1
                }
                guard closed else {
                    // Unclosed: the row ends at the first line break after the quote. Line breaks between the quote
                    // and that one don't exist: it is the first.
                    var k = open + 1
                    while k < end, b[k] != 0x0A, b[k] != 0x0D { k += 1 }
                    return finish(b, at: k, end: end, extra: extra)
                }
                extra += breaks
                i = j
            }
            while i < end, b[i] != 0x0A, b[i] != 0x0D, !isSeparator(b, at: i, end: end) { i += 1 }
            if i < end, isSeparator(b, at: i, end: end) {
                i += separator.count
                continue
            }
            return finish(b, at: i, end: end, extra: extra)
        }
    }

    private func finish(_ b: UnsafeRawBufferPointer, at index: Int, end: Int, extra: Int) -> (Int, Int, LineEndings?) {
        guard index < end else { return (end, extra, nil) }
        if b[index] == 0x0D {
            if index + 1 < end, b[index + 1] == 0x0A { return (index + 2, extra, .crlf) }
            return (index + 1, extra, .cr)
        }
        return (index + 1, extra, .lf)
    }

    private func isSeparator(_ b: UnsafeRawBufferPointer, at index: Int, end: Int) -> Bool {
        guard b[index] == separator[0] else { return false }
        guard separator.count > 1 else { return true }
        guard index + separator.count <= end else { return false }
        for k in 1..<separator.count where b[index + k] != separator[k] { return false }
        return true
    }
}
```

**Check the limit arithmetic against the parser before trusting it.** The parser's loop condition is `j - open <= quotedLengthLimit` over UTF-16 indices, so it reads units at positions `open+1 … open+limit` before giving up. The byte loop above must stop at exactly the same unit; the random tests and the million-unit tests decide. If they disagree, fix the byte loop, never the parser (small files already ship with it). Also note how the parser counts the units of `""` and `\r\n` (two each) — mirrored above.

In `CSVParser.swift`, give `CSVParser` (which is the bundle's `RecordFinder`) the scanner:

```swift
    public var rowScanner: (any RowScanner)? { CSVRowScanner(separator: separator) }
```

(Use the parser's stored separator `Character`; check its property name.)

- [ ] **Step 4: Run the tests**

Run: `swift test --filter CSVRowScannerTests` — expected: pass. If `scanningIsFast` fails in a debug build only, measure in release (`swift test -c release --filter scanningIsFast` may not build the test target; then time a small release benchmark as earlier reviews did) and report the numbers rather than loosening the test silently.

- [ ] **Step 5: Commit**

```bash
git add Sources/CSVBundle/CSVRowScanner.swift Sources/CSVBundle/CSVParser.swift Tests/CSVBundleTests/CSVRowScannerTests.swift
git commit -m "feat(csv): find rows in a file's bytes, following quotes

Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>"
```

---

### Task 3: File lines through changes, saving and Format in row mode

**Files:**
- Modify: `Sources/PlainviewKit/LineDocument.swift`, `Sources/PlainviewKit/LineFileWriter.swift`, `Sources/PlainviewKit/LineTransform.swift`
- Test: `Tests/PlainviewKitTests/RowModeTests.swift` (add), and the existing writer and transform tests must pass unchanged

- [ ] **Step 1: Write the failing tests** (in `RowModeTests`, using `BackslashScanner`)

```swift
    @Test func fileLinesFollowChanges() throws {
        let list = try list("a\nb\\\nc\nd\ne\n")   // rows: a | b\ c | d | e; file lines 0, 1, 3, 4
        var edits = LineEdits()
        edits.replace(line: 0, with: "x\\\ny\\\nz", original: "a")   // row 0 now holds 2 line breaks
        edits.delete(2..<3)                                           // d goes
        let document = LineDocument(lines: list, edits: edits)
        #expect((0..<3).map { document.fileLine(ofLine: $0) } == [0, 3, 5])
        #expect((0..<7).map { document.line(containingFileLine: $0) } == [0, 0, 0, 1, 1, 2, 3])
    }

    @Test func savingWritesRowsAndTheirSpans() throws {
        let list = try list("a\nb\\\nc\nd\n")
        var edits = LineEdits()
        edits.replace(line: 2, with: "p\\\nq", original: "d")
        edits.insert(["new"], at: 0)
        let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let output = try LineFileWriter.write(list, edits: edits, to: url)
        #expect(try String(contentsOf: url, encoding: .utf8) == "new\na\nb\\\nc\np\\\nq\n")
        let saved = LineList(file: try LineFile(data: Data(contentsOf: url)), starts: output.starts,
                             endings: output.endings, spans: output.spans ?? [], scanner: BackslashScanner())
        var rescanned = LineList(file: saved.file, scanner: BackslashScanner())
        rescanned.scanAll()
        #expect(saved.starts == rescanned.starts)
        #expect(saved.spans == rescanned.spans)
    }

    @Test func formatInRowModeKeepsRowsWithLineBreaksAndTheirEndings() throws {
        let list = try list("a\r\nb\\\nc\n\nd\n")
        let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let output = try LineTransform.write(LineDocument(lines: list), to: url, isBlank: { $0.isEmpty }) { $0.uppercased() }
        #expect(try String(contentsOf: url, encoding: .utf8) == "A\r\nB\\\nC\nD\n")
        #expect(output.spans == [RowSpan(row: 1, extraLines: 1)])
    }
```

- [ ] **Step 2: Run them and see them fail** — build errors for the new API.

- [ ] **Step 3: Implement**

1. `LineDocument`:

```swift
    /// The file line, from 0, where a row starts in the document as it would be saved.
    public func fileLine(ofLine line: Int) -> Int {
        var rows = 0
        var extra = 0
        for segment in edits.segments(in: lines) {
            switch segment {
            case .lines(let list, let range):
                if line < rows + range.count {
                    return line + extra + list.extraLines(inRows: range.lowerBound..<range.lowerBound + (line - rows))
                }
                extra += list.extraLines(inRows: range)
                rows += range.count
            case .text(let text, _):
                if line == rows { return line + extra }
                extra += LineBreakCount.in(text)
                rows += 1
            }
        }
        return line + extra
    }

    /// The row holding a file line, from 0; past the end, the row it would be.
    public func line(containingFileLine fileLine: Int) -> Int {
        var rows = 0
        var lineAtRows = 0   // the file line where row `rows` starts
        for segment in edits.segments(in: lines) {
            switch segment {
            case .lines(let list, let range):
                let first = list.fileLine(ofRow: range.lowerBound)
                let after = list.fileLine(ofRow: range.upperBound)   // where the next segment starts, relative
                if fileLine < lineAtRows + (after - first) {
                    return rows + list.row(containingFileLine: first + (fileLine - lineAtRows)) - range.lowerBound
                }
                lineAtRows += after - first
                rows += range.count
            case .text(let text, _):
                let lines = LineBreakCount.in(text) + 1
                if fileLine < lineAtRows + lines { return rows }
                lineAtRows += lines
                rows += 1
            }
        }
        return rows + (fileLine - lineAtRows)
    }
```

   Check what `.text`'s second value is (`Segment` in `LineEdits.swift:48`) and whether a `.lines` segment's `list` is the base list or an old file kept by a step (it can be either: use `list`, not `lines`). Without a scanner, spans are empty and both functions are the identity, as JSONL needs.

2. `LineFileWriter.Output` gains `public let spans: [RowSpan]?` (nil when `lines.scanner == nil`; add an init parameter with default nil). In `write`, when the list has a scanner: for a run of rows copied from `list` (the existing loop at lines ~104–116), append `list.spans` that fall in the run, renumbered to the new row index; for a text row, append `RowSpan(row: newIndex, extraLines: LineBreakCount.in(text))` when non-zero. Keep the spans sorted (they are, as rows are written in order).

3. `LineTransform.write` gains `isBlank: (String) -> Bool = LineChecker.isBlank` (defaulted, so JSONL calls don't change). In row mode (`document.lines.scanner != nil`):
   - don't throw for a result holding a line feed (the doc comment's "or returns with a line feed" rule applies to line mode only);
   - end each row with *its own* ending when it is read from the file (`list.ending(ofLine:)` for the row's place), and with `defaultEnding` for text rows and when the own ending is empty but more rows follow; the last row ends as today (`endsWithBreak`);
   - return spans in the output, counted with `LineBreakCount.in` on each written row.
   Read the existing `State`/`endLine()` code first and change it as little as possible.

- [ ] **Step 4: Run** `swift test --filter "RowModeTests|LineFileWriterTests|LineTransformTests|LineDocumentTests"` (check the real suite names) — all pass, and the JSONL ones unchanged.

- [ ] **Step 5: Commit**

```bash
git add Sources/PlainviewKit/LineDocument.swift Sources/PlainviewKit/LineFileWriter.swift Sources/PlainviewKit/LineTransform.swift Tests/PlainviewKitTests/RowModeTests.swift
git commit -m "feat(list): file lines through changes; save and transform rows that hold line breaks

Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>"
```

---

### Task 4: Checking rows, blank rows, empty records and line breaks in changed fields

**Files:**
- Modify: `Sources/PlainviewKit/LanguageBundle.swift`, `Sources/PlainviewKit/LineChecker.swift`, `Sources/CSVBundle/CSVRecordExpander.swift`, `Sources/CSVBundle/CSVLanguage.swift`
- Test: `Tests/PlainviewKitTests/LineCheckerTests.swift` (add), `Tests/CSVBundleTests/CSVRecordExpanderTests.swift` (add)

- [ ] **Step 1: Write the failing tests**

```swift
// LineCheckerTests (PlainviewKitTests): CSV-free, with a fake expander whose rows must hold an even number of "x".
struct EvenXExpander: RecordExpander {
    func expand(_ line: String, options: FormatOptions) throws -> String { line }
    func collapse(_ text: String) throws -> String { text }
    func validate(_ text: String) -> [Diagnostic] { [] }
    func checkRow(_ row: String, context: RecordContext) -> [Diagnostic] {
        let count = row.filter { $0 == "x" }.count
        guard count % 2 == 1, let at = row.utf16.lastIndex(of: 0x78) else { return [] }
        let offset = row.utf16.distance(from: row.utf16.startIndex, to: at)
        return [Diagnostic(range: NSRange(location: offset, length: 1), severity: .error,
                           message: "Odd x (\(context.labels?.count ?? 0) labels).")]
    }
    func isBlankRow(_ text: String) -> Bool { text.isEmpty }
    var blankLineWarning: String? { "Blank row." }
    func context(forHeader header: String) -> RecordContext { RecordContext(labels: header.components(separatedBy: "|")) }
}

@Test func problemsNameTheFileLineTheyAreOn() throws {
    var list = LineList(file: try LineFile(data: Data("h|i\na\\\nbx\n\n  \nx\n".utf8)), scanner: BackslashScanner())
    list.scanAll()
    let result = LineChecker(expander: EvenXExpander()).check(list, header: { _ in RecordContext(labels: ["h", "i"]) })
    #expect(result.problems.map(\.diagnostic.message) == [
        "Line 3: Odd x (2 labels).",   // row 1 starts on line 2; its x is on line 3
        "Line 4: Blank row.",          // the empty row; "  " is a record for this expander
        "Line 6: Odd x (2 labels).",
    ])
    #expect(result.problems.map(\.line) == [1, 2, 4])
}
```

`BackslashScanner` lives in `RowModeTests.swift`; make it `internal` at file level so both suites can use it.

```swift
// CSVRecordExpanderTests
@Test func changedFieldsGetTheFilesLineBreak() throws {
    let expander = CSVLanguage.csv.recordExpander!
    let context = RecordContext(labels: ["a", "b"], original: "1,2", lineBreak: "\r\n")
    #expect(try expander.collapse("a: x\n   y\nb: 2", context: context) == "\"x\r\ny\",2")
    let kept = RecordContext(labels: ["a", "b"], original: "\"p\nq\",2", lineBreak: "\r\n")
    #expect(try expander.collapse("a: p\n   q\nb: 3", context: kept) == "\"p\nq\",3")   // unchanged field keeps LF
}

@Test func rowsAreCheckedAgainstTheHeader() {
    let expander = CSVLanguage.csv.recordExpander!
    let context = RecordContext(labels: ["a", "b", "c"])
    #expect(expander.checkRow("1,2", context: context).map(\.message) == ["Row has 2 fields; the header has 3."])
    #expect(expander.checkRow("1,2,3", context: context).isEmpty)
    #expect(expander.checkRow("1,\"2", context: .none).map(\.message) == ["This quote is never closed."])
    #expect(expander.isBlankRow(""))
    #expect(!expander.isBlankRow("  "))
}

@Test func anEmptyRecordHasAFieldForEveryLabel() {
    let expander = CSVLanguage.csv.recordExpander!
    #expect(expander.emptyRecord(context: RecordContext(labels: ["a", "b", "c"])) == ",,")
    #expect(expander.emptyRecord(context: .none) == "")
}
```

(Check the exact pad in the expanded text the CSV expander expects for labels `a`/`b` — it is `min(longest, 24) + 2`, so `a: x` with one space; continuation lines are indented to the value column, 3 spaces here. Adjust the test text to the real layout by calling `expand` first if unsure.)

- [ ] **Step 2: Run them and see them fail.**

- [ ] **Step 3: Implement**

1. `RecordContext` gains `public var lineBreak: String` (default `"\n"`, added to the init as the last parameter with a default). It is not part of `Equatable`'s meaning for anything else; keep the synthesized conformance.
2. `RecordExpander` gains, with defaults in the extension:

```swift
    /// Problems in one collapsed row, as the record list checks it, with the header's context (`.none` for the header
    /// itself, or when there is no header). Ranges are in `row`.
    func checkRow(_ row: String, context: RecordContext) -> [Diagnostic]
    /// Whether a row holds no record: it isn't checked, has no ▸, and Format drops it.
    func isBlankRow(_ text: String) -> Bool
    /// The text of a row added to type a record in, such as CSV's empty fields under each label.
    func emptyRecord(context: RecordContext) -> String
```
```swift
    public func checkRow(_ row: String, context: RecordContext) -> [Diagnostic] { validate(row) }
    public func isBlankRow(_ text: String) -> Bool { LineChecker.isBlank(text) }
    public func emptyRecord(context: RecordContext) -> String { "" }
```

3. `LineChecker.check` gains `header: (LineDocument) -> RecordContext = { _ in .none }` — called once at the start (the context for every row after row 0). Rows use `expander.isBlankRow` instead of `LineChecker.isBlank`; row 0 is checked with `.none`, later rows with the header's context. The message's line number is the file line of the problem: `document.fileLine(ofLine: line) + LineBreakCount.before(problem.range.location, in: text)` plus 1. Blank-row problems name the blank row's file line. JSONL passes no header and has no scanner, so its messages are unchanged.
4. CSV (`CSVRecordExpander`, which holds the parser and `firstRowIsHeader` — check):
   - `checkRow`: `parser.firstRow(in: row).problems`, plus the field-count warning (`Row has N field(s); the header has M.`, range: the whole row, severity warning) when `context.labels` is non-nil and the counts differ. Share the message with `CSVValidator` (move the string into a static so both use it).
   - `isBlankRow`: `text.isEmpty`.
   - `emptyRecord`: `String(repeating: separator, count: max(0, labels.count - 1))` when there are labels, `""` otherwise.
   - `collapse(_:context:)`: line breaks inside a *changed* field are written as `context.lineBreak`; unchanged fields keep their original text as today.

- [ ] **Step 4: Run** `swift test --filter "LineChecker|CSVRecordExpander|CSVLanguage"` and the full suite — all pass.

- [ ] **Step 5: Commit**

```bash
git add Sources/PlainviewKit/LanguageBundle.swift Sources/PlainviewKit/LineChecker.swift Sources/CSVBundle Tests/PlainviewKitTests Tests/CSVBundleTests
git commit -m "feat(csv): check rows against the header, by file line; empty records and the file's line breaks

Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>"
```

---

### Task 5: The record list shows CSV rows

**Files:**
- Modify: `Sources/PlainviewEditor/RowText.swift`, `Sources/PlainviewEditor/RecordListView.swift`, `Sources/PlainviewEditor/RecordListView+Records.swift`
- Test: `Tests/PlainviewEditorTests/RecordListViewTests.swift` (add a CSV section), `Tests/PlainviewEditorTests/RowTextTests.swift` (if it exists; otherwise add the tests to `RecordListViewTests`)

Read `RecordListView.swift` in full first. The list today gets `lines`, `edits`, `grammar`, `expander`; rows show `line + 1`.

- [ ] **Step 1: Write the failing tests**

Build a list the way existing `RecordListViewTests` do (find their helper), with a CSV file mapped from a temporary file and `LineList(file:scanner:)`, and `tokenizer` set from `CSVLanguage.csv.tokenizer`. Test:

```swift
@Test func csvRowsShowTheFileLineTheyStartOn() async throws {
    // "a,b\n1,\"x\ny\"\n2,z\n": rows start on lines 1, 2 and 4
    let list = try await csvList("a,b\n1,\"x\ny\"\n2,z\n")
    #expect(list.lineNumberForTesting(row: 0) == "1")
    #expect(list.lineNumberForTesting(row: 1) == "2")
    #expect(list.lineNumberForTesting(row: 2) == "4")
}

@Test func lineBreaksInsideARowShowAsReturnArrows() async throws {
    let list = try await csvList("a,b\n1,\"x\r\ny\"\n")
    let shown = list.rowTextForTesting(1)
    #expect(shown.utf16.count == "1,\"x\r\ny\"".utf16.count)   // same length, so ranges still line up
    #expect(shown.contains("↵"))
    #expect(!shown.contains("\n") && !shown.contains("\r"))
}

@Test func goToLineFindsTheRowHoldingIt() async throws {
    let list = try await csvList("a,b\n1,\"x\ny\"\n2,z\n")
    list.select(fileLine: 2)   // line 3 (from 0: 2) is inside row 1
    #expect(list.selectedLine == 1)
    list.select(fileLine: 3)
    #expect(list.selectedLine == 2)
}

@Test func csvRowsAreColoredByTheTokenizer() async throws {
    let list = try await csvList("name,age\nAda,36\n")
    #expect(list.colorForTesting(row: 0, at: 0) == TokenColors.color(for: .key))
    #expect(list.colorForTesting(row: 1, at: 4) == TokenColors.color(for: .number))
}

@Test func expandedCSVRowsAreLabeledByTheHeader() async throws {
    let list = try await csvList("name,age\nAda,36\n")
    list.expand(line: 1)
    #expect(list.expandedRecord(ofLine: 1)?.editor.textView.string == "name: Ada\nage:  36")
}

@Test func editingTheHeaderRelabelsRowsExpandedAfterIt() async throws { /* expand row 0, change "age" to "years",
    collapse, expand row 1: labels are name / years */ }
```

Add `lineNumberForTesting(row:)` and `colorForTesting(row:at:)` (and `select(fileLine:)`, which is real API, used by Go to Line in Task 6) only if no equivalent test hooks exist; follow the existing `rowTextForTesting` pattern (`RecordListView.swift:560`).

- [ ] **Step 2: Run them and see them fail.**

- [ ] **Step 3: Implement**

1. `RowText.attributed` gains `tokenizer: (any Tokenizer)? = nil`. With a tokenizer and no grammar, color with `tokenizer.tokens(in: line, expanded: [])` (clip tokens to the shown length). Then, for display only, replace each `\n` with `↵` and each `\r` with `↵`, except a `\r` right before `\n`, which becomes U+200B (zero-width space) so that `\r\n` shows one arrow and the text keeps its UTF-16 length (Find's highlight ranges and token ranges stay valid). Color the arrows `TokenColors.color(for: .comment)` (dimmed). JSONL rows never hold line breaks, so they are unchanged.
2. `RecordListView`:
   - new `public var tokenizer: (any Tokenizer)?` (refresh rows when set, as `grammar` does) passed to `RowText.attributed`;
   - the background scan (`startScan`, line ~193): when `lines.scanner` is set, each chunk calls `scanner.scanRows(in:from:until:)` on the file's bytes (in a detached task, as today) from `lines.scanned` until `lines.scanned + LineFile.chunkSize`, then `lines.add(scan)`; the loop continues from `lines.scanned` (which is `scan.end`). Without a scanner, as today;
   - the gutter number and the accessibility label (`RecordListView.swift:953–967`) use `document.fileLine(ofLine: line) + 1` where `document` is `LineDocument(lines: lines, edits: edits)`. Cache the result per `edits`/`lines` version if `fileLine(ofLine:)` shows up in a profile (it is O(changes) per row);
   - the gutter's width is worked out from the largest *file line* number, not the row count (`RecordRow.gutter(forRowCount:)` → pass the last row's file line + 1);
   - `public func select(fileLine: Int)`: selects `document.line(containingFileLine: fileLine)`, waiting for the scan as `select(line:)` does when the row isn't found yet (the file line may be past what's scanned: wait until the scan passes it or is complete);
   - expanded records: the list gets `public var recordContext: ((Int) -> RecordContext)?` — the app sets it (Task 6). `RecordListView+Records.swift` uses `expander.expand(_:context:options:)`, `collapse(_:context:)` and `validate(_:context:)` with `recordContext(line)` plus `original` (the row's text before expanding) and `lineBreak` (`lines.defaultEnding` as a `String`). Find every `expander.expand(`, `expander.collapse(` and `expander.validate(` in the list and switch them. A blank row (`expander.isBlankRow`) has no ▸, as today with `LineChecker.isBlank`;
   - `public var onHeaderChanged: (() -> Void)?`, called when row 0's text changes: after row 0 collapses changed, is deleted, or lines are replaced (save, Format). The app re-reads the header there (Task 6).
3. `RecordListView+Records.swift`: an expanded record's saved text (what goes into `LineEdits` and the save) is `collapse(text, context:)` with the context above, so changed fields get the file's line break and unchanged fields keep theirs.

- [ ] **Step 4: Run** `swift test --filter "RecordListViewTests|RowText"` and the full suite. JSONL list tests must pass unchanged.

- [ ] **Step 5: Commit**

```bash
git add Sources/PlainviewEditor Tests/PlainviewEditorTests
git commit -m "feat(list): show CSV rows with file line numbers, colors and return arrows; expand them with their header

Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>"
```

---

### Task 6: CSV and TSV open in the list

**Files:**
- Modify: `Sources/PlainviewKit/LanguageBundle.swift` (`canUseRecordList`), `Sources/PlainviewApp/Document.swift`, `Sources/PlainviewApp/DocumentWindowController.swift`, `DocumentWindowController+LineWork.swift`, `DocumentWindowController+LineChanges.swift`, `DocumentWindowController+Separator.swift`, `GoToLineSheet.swift` (if it calls `select(line:)`)
- Test: `Tests/PlainviewAppTests/LargeCSVTests.swift` (new), modelled on `LargeJSONLTests.swift`

Read `LargeJSONLTests.swift` for how tests make a large file cheaply (the threshold is `DocumentWindowController.largeFileLimit`; tests may lower it — check), open it in a window, wait for the scan and the check, and save.

- [ ] **Step 1: Write the failing tests** — each opens a generated CSV over the limit:

1. `largeCSVAndTSVFilesOpenAsTheList`: `.csv` and `.tsv` open with `surface is RecordListView`; a large `.csv` in UTF-16 stays in the simplified view; the status bar shows CSV and the separator menu.
2. `aSemicolonFileIsGuessedFromItsStart`: a large file whose header uses `;` reads as Semicolon.
3. `rowsWithLineBreaksAreOneRowAndProblemsNameFileLines`: a quoted field with a line break in row 3; a short row after it: the problem says `Line N: Row has 1 field; the header has 2.` with N the file line.
4. `expandEditAndSaveWritesOnlyThatRow`: expand a row, change a value to one with a line break, collapse, save: the file on disk differs only in that row, and in a CRLF file the new line break is CRLF while an unchanged quoted LF elsewhere stays LF.
5. `deleteAndAddRecordBelow`: delete a row (one undo step, undo restores it, the file matches after saving); Add Record Below inserts `,` repeated for the header's fields, expanded with every label and empty values.
6. `formatAndConvertRunInTheBackground`: Format removes blank rows and quotes only what needs it, keeps each row's line ending, one undo; Convert Separator To Semicolon rewrites the file, and its undo puts back both the text and the separator.
7. `changingTheSeparatorRescansTheFile`: choose Semicolon on a comma file in the list: rows are found again with the new separator; undo puts the comma back and rows come back as they were. With an unsaved change, the change is saved first.
8. `turningOffTheHeaderRechecksAndRelabels`: no field-count warnings; an expanded row is labeled 1, 2, 3.
9. `goToLineGoesToTheRowHoldingTheLine`.
10. `aLargeJSONLFileIsUnchanged`: one smoke test that the JSONL list still opens, saves and formats as before (the existing `LargeJSONLTests` cover the rest).

- [ ] **Step 2: Run them and see them fail.**

- [ ] **Step 3: Implement**

1. `canUseRecordList`: `recordExpander != nil && (recordFinder == nil || recordFinder?.rowScanner != nil)`.
2. `Document`:
   - every `LineList(file:)` and `LineList(file:starts:endings:)` for a document gets `scanner: bundle?.recordFinder?.rowScanner` and, for the made-from-starts ones, `spans: output.spans ?? []` (`Document.swift:391, 449, 703, 706` and `DocumentWindowController+LineWork.swift:72`; grep again, there may be more);
   - the separator guess in line mode reads the first 64 KB of the mapped file (decode as UTF-8 up to the last complete character) instead of `loadedText`;
   - the row validation in `Document.swift` ~line 520 that strips carriage returns (`while text.utf8.last == 0x0D`) is for the row's end only; rows may now hold `\r` inside — leave inner ones alone;
   - when the separator changes while in line mode (status bar, View menu, undo/redo of a separator change, a reload that reads a different attribute): rows depend on the separator, so the lines must be found again. If there are unsaved changes or expanded records, save first (as choosing JSONL does today: find that code by searching `isSavingToLeaveList` / "saves the file first"), then make a new `LineList(file:scanner:)` for the same mapped file and let the window replace the list's lines (`replaceLines(_:edits:)` with empty edits). Undo of the separator change does the same in reverse.
3. `DocumentWindowController`:
   - set `list.tokenizer = bundle.tokenizer`, `list.recordContext` (labels from the header row when First Row Is Header is on: `expander.context(forHeader: document text of row 0)` for rows after 0, `.none` for row 0 and when the header is off), `list.onHeaderChanged` (re-read the header context and recheck problems);
   - the checker call passes `header:` the same context;
   - Go to Line (`GoToLineSheet` / its caller) calls `list.select(fileLine: n - 1)` in the list;
   - Format in the list calls `LineTransform.write` with `isBlank: expander.isBlankRow` and a change that rewrites a row with minimal quoting (`CSVParser.line(values:original: nil)` — expose a bundle-level `rowFormatter` if needed: the cleanest is a `RecordExpander.formatRow(_:)` default that throws "unsupported", implemented by CSV; JSONL keeps its own path);
   - Convert Separator in the list: `LineTransform.write` with a change that reads a row with the old separator and writes it with the new one (blank rows kept), then the document's separator changes and the new list is made from the output with the *new* scanner. One undo step that restores the old file (as Format's undo does) and the old separator;
   - Add Record Below inserts `expander.emptyRecord(context:)` instead of `""`.
4. Header toggle in the list: re-read the context, recheck, relabel (collapse expanded rows first, as in small files).

- [ ] **Step 4: Run** `swift test --filter "LargeCSVTests|LargeJSONLTests|LanguageTests"`, then the full suite, then `scripts/build-app.sh`.

- [ ] **Step 5: Commit**

```bash
git add Sources Tests/PlainviewAppTests/LargeCSVTests.swift
git commit -m "feat(csv): large CSV and TSV files open in the record list

Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>"
```

---

### Task 7: README, checks by hand and results

**Files:**
- Modify: `README.md`
- Create: `docs/superpowers/results/csv-stage2.md`

- [ ] **Step 1: README.** In the CSV and TSV bullet, replace "CSV and TSV files over 5 MB open in the simplified view for now." with: "CSV and TSV files over 5 MB open as a list with one row per CSV row, like large JSONL files: a line break inside a quoted field shows as ↵, and line numbers match the file."
- [ ] **Step 2: Checks by hand.** Build with `scripts/build-app.sh`. Generate in the scratchpad a 20 MB CSV (header, quoted commas, every 50th row with a line break in a quoted field, a short row near the end, a blank row) and a 10 MB semicolon CSV with CRLF endings. Check in dark mode (and light mode if the user agrees to switch the Mac's appearance):
  1. It opens as the list, fast; scrolling to the end, the middle and back is immediate.
  2. Colors, ↵ in multi-line rows, line numbers that skip after them.
  3. Problems name the right file lines; clicking the status bar goes to the first.
  4. Find counts rows and jumps; Go to Line to a line inside a multi-line row selects that row.
  5. Expand a multi-line row: labels, indented continuation; edit a value; the file on disk changes only in that row; CRLF file keeps CRLF.
  6. Delete a row, undo; Add Record Below shows every label with empty values.
  7. Format with Stop available; undo. Convert Separator to Comma on the semicolon file; undo.
  8. Change the separator, then back: rows are found again.
  9. First Row Is Header off and on.
  10. "Edited" shows only while there's something to save.
- [ ] **Step 3: Write up the results** in `docs/superpowers/results/csv-stage2.md`: what was built, test totals, each check with pass or fail, speed (scan of a 500 MB file, Format of 100 MB), and known limitations (U+2028 isn't a line break in the list; anything else found).
- [ ] **Step 4: Commit**

```bash
git add README.md docs/superpowers/results/csv-stage2.md
git commit -m "docs: large CSV and TSV in the README, stage 2 results

Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>"
```

Stop here and ask before merging `csv-large` into `main`.

---

## Decisions made while planning

- **Row scanning is stateless, from row starts.** A row start is a safe place to restart, so the list scans whole rows and a chunk boundary never cuts a row; a row that runs past the chunk is read to its end. No state crosses chunks, and `LineList` stays a value type.
- **Line numbers come from spans of multi-line rows.** Rows on one line cost nothing; the spans list is as long as the number of multi-line rows. Through changes, `LineDocument` adds the line breaks in changed rows, in O(changes) per lookup.
- **Changing the separator in a large file finds rows again.** Rows depend on the separator, so a separator change saves pending changes first and rescans the same mapped file. Convert Separator doesn't need a rescan: the new file's rows are known from what it wrote.
- **The list's file lines end at `\n`, `\r\n` and lone `\r` only.** Unicode line separators inside a value aren't line breaks in the list, as for JSONL; small files count them. Recorded as a known difference.
- **A whitespace-only CSV row is a record,** as in small files; only an empty row is blank (`isBlankRow`).
