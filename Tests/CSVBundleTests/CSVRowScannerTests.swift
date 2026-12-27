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
