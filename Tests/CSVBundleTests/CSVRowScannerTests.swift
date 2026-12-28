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
        #expect(try byteStarts("\"a\"\"\nb\",c\nd\n") == [0, 10])
        #expect(try byteStarts("\"a\"\"\nb\",c\nd\n") == parserStarts("\"a\"\"\nb\",c\nd\n"))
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

    @Test func theLimitsEndAtTheSameUnitAsTheParser() throws {
        let limit = CSVParser.quotedLengthLimit
        // Quoted values of about the limit's length, ending in something two units long that can straddle it.
        for length in (limit - 3)...(limit + 1) {
            for tail in ["", "😀", "\"\"", "\r\n", "é"] {
                let text = "x\n\"" + String(repeating: "a", count: length - tail.utf16.count) + tail + "\"\ny\n"
                #expect(try byteStarts(text) == parserStarts(text), "\(length) units ending in \(tail.debugDescription)")
            }
        }
        for breaks in (CSVParser.quotedLineLimit - 1)...(CSVParser.quotedLineLimit + 1) {
            for lineBreak in ["\n", "\r\n", "\r"] {
                let text = "x\n\"" + String(repeating: "l" + lineBreak, count: breaks) + "\"\ny\n"
                #expect(try byteStarts(text) == parserStarts(text), "\(breaks) of \(lineBreak.debugDescription)")
            }
        }
    }

    @Test func multiByteSeparatorsWork() throws {
        let text = "a§\"b\nc\"§d\ne§f\n"
        #expect(try byteStarts(text, separator: "§") == parserStarts(text, separator: "§"))
    }

    @Test func crlfAndLoneCRBothEndRows() throws {
        let text = "a\r\nb\rc\n\"d\re\"\n"
        #expect(try byteStarts(text) == [0, 3, 5, 7])
        var list = LineList(file: try LineFile(data: Data(text.utf8)), scanner: CSVParser(separator: ",").rowScanner)
        list.scanAll()
        #expect((0..<list.count).map { list.ending(ofLine: $0) } == ["\r\n", "\r", "\n", "\n"].map { Data($0.utf8) })
        #expect(list.endings == [.crlf, .cr, .lf])
        #expect(list.text(ofLine: 3) == "\"d\re\"")
    }

    @Test func aScanStartsWhereItWasAsked() throws {
        let data = Data("a\n\"b\nc\"\nd\n".utf8)
        let scan = data.withUnsafeBytes { CSVParser(separator: ",").rowScanner!.scanRows(in: $0, from: 2, until: 3) }
        #expect(scan.start == 2)
        #expect(scan.starts == [8])
        #expect(scan.spans == [RowSpan(row: 0, extraLines: 1)])
        let empty = data.withUnsafeBytes { CSVParser(separator: ",").rowScanner!.scanRows(in: $0, from: 10, until: 11) }
        #expect(empty.start == 10 && empty.end == 10 && empty.starts.isEmpty)
    }

    @Test func allLoneCREndingsAreOneEndingThatNewRowsGet() throws {
        let data = Data("a\rb\r\"c\nd\"\r".utf8)
        var list = LineList(file: try LineFile(data: data), scanner: CSVParser(separator: ",").rowScanner)
        list.scanAll()
        #expect(list.count == 3)
        #expect(list.endings == [.cr])
        #expect(list.hasOneLineEnding)
        #expect(list.defaultEnding == Data("\r".utf8))
        let made = LineList(file: try LineFile(data: data), starts: list.starts, endings: nil, spans: list.spans,
                            scanner: list.scanner)
        #expect(made.hasOneLineEnding)
        var mixed = LineList(file: try LineFile(data: Data("a\rb\nc\r\n".utf8)), scanner: CSVParser(separator: ",").rowScanner)
        mixed.scanAll()
        #expect(!mixed.hasOneLineEnding)
        #expect(!LineList(file: mixed.file, starts: mixed.starts, endings: nil, scanner: mixed.scanner).hasOneLineEnding)
    }

    @Test func manySpansMapFileLinesAndRows() throws {
        // 10,000 rows, every third spanning 1 to 3 extra lines.
        var text = ""
        var lineToRow: [Int] = []
        var firstLines: [Int] = []
        var extras: [Int] = []
        for row in 0..<10_000 {
            let extra = row % 3 == 0 ? (row % 7) % 3 + 1 : 0
            extras.append(extra)
            text += "\(row),\"" + String(repeating: "x\n", count: extra) + "\"\n"
            firstLines.append(lineToRow.count)
            lineToRow += Array(repeating: row, count: extra + 1)
        }
        var list = LineList(file: try LineFile(data: Data(text.utf8)), scanner: CSVParser(separator: ",").rowScanner)
        while list.scan(next: 1000) {}
        #expect(list.count == 10_000)
        let lines = lineToRow.count
        let rowsPastTheEnd = (0..<lines + 5).map { $0 < lines ? lineToRow[$0] : 10_000 + $0 - lines }
        #expect((0..<lines + 5).map(list.row(containingFileLine:)) == rowsPastTheEnd)
        #expect((0..<10_005).map(list.fileLine(ofRow:)) == firstLines + (0..<5).map { lines + $0 })
        var generator = SeededGenerator(seed: 11)
        for _ in 0..<500 {
            let lower = Int.random(in: 0...10_010, using: &generator)
            let upper = Int.random(in: lower...10_010, using: &generator)
            let inside = extras[min(lower, 10_000)..<min(upper, 10_000)].reduce(0, +)
            #expect(list.extraLines(inRows: lower..<upper) == inside, "\(lower)..<\(upper)")
        }
        let made = LineList(file: list.file, starts: list.starts, endings: list.endings, spans: list.spans,
                            scanner: list.scanner)
        #expect((0..<lines + 5).map(made.row(containingFileLine:)) == rowsPastTheEnd)
    }

    @Test func listsOfOneFileWithOtherSeparatorsAreNotEqual() throws {
        let file = try LineFile(data: Data("x,\"a\nb\"\nc;\"d\ne\"\n".utf8))
        var comma = LineList(file: file, scanner: CSVParser(separator: ",").rowScanner)
        comma.scanAll()
        var semicolon = LineList(file: file, scanner: CSVParser(separator: ";").rowScanner)
        semicolon.scanAll()
        #expect(comma.count == semicolon.count)
        #expect(comma.starts != semicolon.starts)
        #expect(comma != semicolon)
        var again = LineList(file: file, scanner: CSVParser(separator: ",").rowScanner)
        again.scanAll()
        #expect(comma == again)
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
        // Against the line scan JSONL uses, of the same bytes, as a time limit on its own fails on a busy machine; the
        // best of three. In a debug build CSV takes about 1.8 times as long (0.50 s against 0.28 s here). In release,
        // on about 1 GB of these rows: CSV 1.2 s, lines 0.3 s.
        let row = "12345,\"some text, quoted\",more text here,\"a\nb\",3.14159\n"
        let rows = 550_000
        let file = try LineFile(data: Data(String(repeating: row, count: rows).utf8))   // about 30 MB
        func best(_ work: () -> Void) -> Duration {
            (0..<3).map { _ in
                let start = ContinuousClock.now
                work()
                return ContinuousClock.now - start
            }.min()!
        }
        var count = 0
        let csv = best {
            var list = LineList(file: file, scanner: CSVParser(separator: ",").rowScanner)
            list.scanAll()
            count = list.count
        }
        let lines = best {
            var list = LineList(file: file)
            list.scanAll()
        }
        #expect(count == rows)
        #expect(csv < lines * 4, "CSV \(csv), lines \(lines)")
    }
}

// MARK: Rows, endings and file lines against the parser

extension CSVRowScannerTests {
    /// A row as the parser finds it, or as the list holds it.
    struct Row: Equatable, CustomStringConvertible {
        var start: Int   // in UTF-16 units
        var ending: LineEndings?   // nil: none
        var extraLines: Int
        var text: String   // without the ending
        var description: String { "(\(start) \(ending.map { "\($0.rawValue)" } ?? "-") +\(extraLines) \(text.debugDescription))" }
    }

    func parserRows(_ text: String) -> [Row] {
        let starts = parserStarts(text)
        let units = Array(text.utf16)
        return starts.indices.map { index in
            var body = Array(units[starts[index]..<(index + 1 < starts.count ? starts[index + 1] : units.count)])
            var ending: LineEndings?
            if body.suffix(2) == [0x0D, 0x0A] { ending = .crlf; body.removeLast(2) }
            else if body.last == 0x0A { ending = .lf; body.removeLast() }
            else if body.last == 0x0D { ending = .cr; body.removeLast() }
            let bodyText = String(decoding: body, as: UTF16.self)
            return Row(start: starts[index], ending: ending, extraLines: LineBreakCount.in(bodyText), text: bodyText)
        }
    }

    /// What differs between the list a scan in chunks of `chunk` finds and the parser's rows, or nil.
    func difference(_ text: String, byteOrderMark: Bool, chunk: Int) throws -> String? {
        let expected = parserRows(text)
        let mark = byteOrderMark ? 3 : 0
        var list = LineList(file: try LineFile(data: (byteOrderMark ? Data([0xEF, 0xBB, 0xBF]) : Data()) + Data(text.utf8)),
                            scanner: CSVParser(separator: ",").rowScanner)
        while list.scan(next: chunk) {
            if !list.isComplete, list.scanned != Int(list.starts[list.starts.count - 1]) { return "scanned past a start" }
        }
        let utf8 = Array(text.utf8)
        let rows = (0..<list.count).map { row in
            let ending = list.ending(ofLine: row)
            return Row(start: String(decoding: utf8[0..<Int(list.starts[row]) - mark], as: UTF8.self).utf16.count,
                       ending: ending.isEmpty ? nil : LineEndings(of: ending),
                       extraLines: list.fileLine(ofRow: row + 1) - list.fileLine(ofRow: row) - 1,
                       text: list.text(ofLine: row))
        }
        if rows != expected { return "rows \(rows), expected \(expected)" }
        let spans = expected.enumerated().filter { $0.element.extraLines > 0 }
            .map { RowSpan(row: $0.offset, extraLines: $0.element.extraLines) }
        if Array(list.spans) != spans { return "spans \(list.spans), expected \(spans)" }
        if list.endings != expected.reduce(into: LineEndings()) { if let ending = $1.ending { $0.insert(ending) } } {
            return "endings \(String(describing: list.endings))"
        }
        if list.endsWithBreak != (expected.last?.ending != nil) { return "endsWithBreak" }
        var lineRows: [Int] = []
        for (index, row) in expected.enumerated() { lineRows += Array(repeating: index, count: row.extraLines + 1) }
        for line in 0..<lineRows.count + 3 {
            let row = line < lineRows.count ? lineRows[line] : expected.count + line - lineRows.count
            if list.row(containingFileLine: line) != row { return "row(containingFileLine: \(line))" }
        }
        return nil
    }

    @Test func edgeFilesAgreeWithTheParserInRowsEndingsAndFileLines() throws {
        for text in ["", "\n", "\r", "\r\n", "\"", "\"\"", "\"\n", "a", "a\r", "\r\n\r\n", "\"a\nb", "x,\"a\r\nb\"",
                     "\"a\"\"\r\n\"\r\n", "a\n\"\n\n\"", "\u{2028}\"\u{2028}\"\n", "a\r\"b\rc\"\r\r\nd"] {
            for byteOrderMark in [false, true] {
                for chunk in [1, 2, 3, 7, 1 << 20] {
                    if let difference = try difference(text, byteOrderMark: byteOrderMark, chunk: chunk) {
                        Issue.record("\(text.debugDescription), mark \(byteOrderMark), chunks of \(chunk): \(difference)")
                    }
                }
            }
        }
    }

    @Test func randomTextsAgreeWithTheParserInRowsEndingsAndFileLines() throws {
        var generator = SeededGenerator(seed: 2026)
        let pieces = ["a", ",", ";", "\"", "\"\"", "\n", "\r\n", "\r", " ", "é", "😀", "\u{2028}"]
        for _ in 0..<500 {
            let text = (0..<Int.random(in: 0...40, using: &generator))
                .map { _ in pieces.randomElement(using: &generator)! }.joined()
            let byteOrderMark = Bool.random(using: &generator)
            for chunk in [1, 3, 1 << 20] {
                if let difference = try difference(text, byteOrderMark: byteOrderMark, chunk: chunk) {
                    Issue.record("\(text.debugDescription), mark \(byteOrderMark), chunks of \(chunk): \(difference)")
                    return
                }
            }
        }
    }
}

/// A seeded random number generator (SplitMix64), so a failure can be repeated.
struct SeededGenerator: RandomNumberGenerator {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
}
