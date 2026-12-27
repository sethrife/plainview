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

    @Test func aValueChangedToACanonicallyEquivalentOneIsWrittenAsTyped() {
        // "é" as one scalar, then as "e" and a combining accent: equal as Strings, but not the same text.
        // Compared as UTF-16, since String's == would call them equal too.
        #expect(Array(comma.line(values: ["e\u{301}", "x"], original: "\u{E9},x").utf16) == Array("e\u{301},x".utf16))
        #expect(Array(comma.line(values: ["\u{E9}", "x"], original: "e\u{301},x").utf16) == Array("\u{E9},x".utf16))
        #expect(Array(comma.line(values: ["\u{E9}", "x"], original: "\"\u{E9}\",x").utf16) == Array("\"\u{E9}\",x".utf16))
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

    @Test func limitedRowStartsAgreeWithAFullScanAcrossChunks() {
        var seed: UInt64 = 7
        func next() -> UInt64 {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return seed >> 33
        }
        let long = String(repeating: "x", count: CSVParser.firstChunk - 3)
        let pieces = ["a", ",", "\"", "\n", "\r", "\r\n", "\"\"", long, String(long.prefix(1500)), "\"" + long + "\"\n"]
        for _ in 0..<150 {
            let text = (0..<Int(next() % 16)).map { _ in pieces[Int(next() % UInt64(pieces.count))] }.joined() as NSString
            let all = NSRange(location: 0, length: text.length)
            let full = comma.scanRecordStarts(in: text, range: all, limit: .max)
            for limit in [1, 2, 3, 7] {
                #expect(comma.recordStarts(in: text, range: all, limit: limit) == Array(full.starts.prefix(limit)),
                        "\(limit) \((text as String).debugDescription)")
            }
            // From a later row start to the end.
            let from = full.starts[Int(next() % UInt64(full.starts.count))]
            let rest = NSRange(location: from, length: text.length - from)
            #expect(comma.recordStarts(in: text, range: rest, limit: 2)
                    == Array(comma.recordStarts(in: text, range: rest, limit: .max).prefix(2)))
        }
    }

    @Test func aScanSaysWhenARowDependsOnTextAfterIt() {
        func scan(_ text: String, limit: Int = .max) -> RecordScan {
            comma.scanRecordStarts(in: text as NSString, range: NSRange(location: 0, length: text.utf16.count), limit: limit)
        }
        #expect(scan("a\n\"b\"\nc\n") == RecordScan(starts: [0, 2, 6], readsPastEnds: false))
        #expect(scan("a\n\"b\nc\n") == RecordScan(starts: [0, 2, 5], readsPastEnds: true))
        #expect(scan("a\n\"b\nc\n", limit: 2) == RecordScan(starts: [0, 2], readsPastEnds: false))
        let pastTheLimit = "\"" + String(repeating: "\n", count: CSVParser.quotedLineLimit + 1) + "\"\n"
        #expect(scan(pastTheLimit).readsPastEnds)
    }

    @Test func quotesFollowedByACombiningMarkAreStillDoubled() {
        #expect(comma.written("a\"\u{301}b") == "\"a\"\"\u{301}b\"")
        #expect(comma.written("\"\u{301}") == "\"\"\"\u{301}\"")
        let row = comma.line(values: ["a\"\u{301}b", "x"], original: nil)
        #expect(comma.rows(in: row).first?.fields.map(\.value) == ["a\"\u{301}b", "x"])
    }

    @Test func aRowOfOneEmptyFieldIsWrittenAsTwoQuotes() {
        #expect(comma.line(values: [""], original: nil) == "\"\"")
        #expect(comma.line(values: [""], original: "x") == "\"\"")
        #expect(comma.line(values: [""], original: "\"\"") == "\"\"")
        #expect(comma.line(values: ["", ""], original: nil) == ",")
    }

    @Test func onlyUsableSeparatorsAreUsed() {
        for separator: Character in [",", ";", "\t", "|", "x", "é"] {
            #expect(CSVParser.isUsableSeparator(separator), "\(separator)")
        }
        for separator: Character in ["\"", "\n", "\r", "\r\n", "😀", "e\u{301}"] {
            #expect(!CSVParser.isUsableSeparator(separator), "\(separator.debugDescription)")
        }
        #expect(CSVParser(separator: "😀").separator == ",")
        #expect(CSVParser(separator: "\"").separator == ",")
        #expect(CSVParser(separator: ";").separator == ";")
    }

    @Test func noRowStartsForALimitOfZeroOrLess() {
        let text = "a\nb\n" as NSString
        #expect(comma.recordStarts(in: text, range: NSRange(location: 0, length: text.length), limit: 0) == [])
        #expect(comma.recordStarts(in: text, range: NSRange(location: 0, length: text.length), limit: -1) == [])
    }

    @Test func writtenFieldsPastTheReadLimitsDontFit() {
        #expect(comma.fitsInOneField("plain"))
        #expect(comma.fitsInOneField("\"" + String(repeating: "\n", count: CSVParser.quotedLineLimit) + "\""))
        #expect(!comma.fitsInOneField("\"" + String(repeating: "\n", count: CSVParser.quotedLineLimit + 1) + "\""))
        #expect(!comma.fitsInOneField("\"" + String(repeating: "x", count: CSVParser.quotedLengthLimit) + "\""))
        #expect(comma.fitsInOneField("\"" + String(repeating: "x", count: CSVParser.quotedLengthLimit - 1) + "\""))
    }

    @Test func guessingOpensQuotesOnlyAtTheStartOfAField() {
        #expect(CSVParser.guessSeparator(in: "5\" bolt;size\n1;2\n") == ";")
        #expect(CSVParser.guessSeparator(in: "a\"b|c|d\ne,f\n") == "|")
        #expect(CSVParser.guessSeparator(in: "\"a\"\"b,c\";d\n") == ";")
        #expect(CSVParser.guessSeparator(in: "x;\"a,b\"\n") == ";")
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
