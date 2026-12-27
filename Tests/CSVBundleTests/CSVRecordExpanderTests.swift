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

/// The row back from expanding `row` with `header`, collapsed unchanged.
private func roundTrip(_ row: String, header: String) throws -> String {
    let ctx = context(header, row)
    return try expander.collapse(try expander.expand(row, context: ctx, options: options), context: ctx)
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

    @Test func quotesAndLineBreaksBeforeACombiningMarkSurviveARoundTrip() throws {
        #expect(CSVRecordExpander.shown("\"\u{301}x") == "\"\"\"\u{301}x\"")
        #expect(try CSVRecordExpander.unquoted("\"\"\"\u{301}x\"", at: 0) == "\"\u{301}x")
        #expect(CSVRecordExpander.lines(of: "a\n\u{301}b\r\n\u{301}c") == ["a", "\u{301}b", "\u{301}c"])
        #expect(CSVRecordExpander.label(0, in: ["a\n\u{301}b"]) == "a \u{301}b")
        for row in ["1,\"a\"\"\u{301}b\"", "1,\"\"\"\u{301}x\"", "1,\"x\n\u{301}y\""] {
            #expect(try roundTrip(row, header: "a,b") == row, "\(row.debugDescription)")
        }
        let ctx = context("a,b", "1,2")
        #expect(try expander.collapse("a: 1\nb: a\"\u{301}b", context: ctx) == "1,\"a\"\"\u{301}b\"")
    }

    @Test func emptyingTheOnlyFieldGivesTwoQuotes() throws {
        #expect(try expander.collapse("name:", context: context("name", "Ada")) == "\"\"")
    }

    @Test func unchangedFieldsKeepTheirLineBreaks() throws {
        let row = "1,\"x\r\ny\""
        let ctx = context("a,b", row)
        let expanded = try expander.expand(row, context: ctx, options: options)
        #expect(expanded == "a: 1\nb: x\n   y")
        let edited = expanded.replacingOccurrences(of: "a: 1", with: "a: 2")
        #expect(try expander.collapse(edited, context: ctx) == "2,\"x\r\ny\"")
        #expect(try expander.collapse(edited, context: context("a,b", "1,\"x\ry\"")) == "2,\"x\ry\"")
    }

    @Test func aFieldChangedToACanonicallyEquivalentValueIsAChange() throws {
        let row = "1,\u{E9}"
        let ctx = context("a,b", row)
        let expanded = try expander.expand(row, context: ctx, options: options)
        #expect(expanded == "a: 1\nb: \u{E9}")
        // Compared as UTF-16, since String's == would call them equal too.
        #expect(Array(try expander.collapse("a: 1\nb: e\u{301}", context: ctx).utf16) == Array("1,e\u{301}".utf16))
        #expect(Array(try expander.collapse(expanded, context: ctx).utf16) == Array(row.utf16))
        // An unchanged field keeps its line breaks as written; the same text with the accent written differently is a change.
        let broken = "1,\"\u{E9}\r\nx\""
        let edited = try expander.collapse("a: 1\nb: e\u{301}\n   x", context: context("a,b", broken))
        #expect(Array(edited.utf16) == Array("1,\"e\u{301}\nx\"".utf16))
    }

    @Test func onlyTheSpacesUpToTheValueColumnAreRemovedAfterALabel() throws {
        #expect(try expander.collapse("a:    x\nb: 2", context: context("a,b", "1,2")) == "\"   x\",2")
    }

    @Test func editsAtTheEdgesJoinAndContinuationLinesStartAtTheValueColumn() {
        #expect(expander.editsAtEdgesJoin)
        #expect(expander.continuationIndent(context: context("id,name", "1,2"), record: "id:   1\nname: 2") == 6)
        // The field count comes from the original, as for collapsing: an extra field is labeled by its number.
        #expect(expander.continuationIndent(context: context("a,b", "1,2,3"), record: "a: 1\nb: 2\n3: 3") == 3)
        let long = String(repeating: "x", count: 40)
        #expect(expander.continuationIndent(context: context("a," + long, "1,2"), record: "") == CSVRecordExpander.longLabel + 2)
        // Without labels or the original, the numbered fields in the record.
        #expect(expander.continuationIndent(context: .none, record: "1: a\n2: b") == 3)
    }

    @Test func valuesStartingWithACombiningMarkSurviveARoundTrip() throws {
        for row in ["1,\u{301}x", "1,\"\u{FE0F}\"", "1,\"x\n\u{301}y\"", "1,\u{200D}", "\u{301},\"\n\u{301}\""] {
            #expect(try roundTrip(row, header: "a,b") == row, "\(row.debugDescription)")
        }
        #expect(try roundTrip("1,2", header: "a,\u{301}") == "1,2")
        #expect(try expander.collapse("a: 1\nb: \u{301}x", context: context("a,b", "1,2")) == "1,\u{301}x")
    }

    @Test func problemOffsetsCountCRLF() {
        #expect(throws: Diagnostic(range: NSRange(location: 12, length: 2), message: "This row has only 2 fields.")) {
            try expander.collapse("a: 1\r\nb: 2\r\nzz", context: context("a,b", "1,2"))
        }
    }

    /// The editor breaks lines at a lone `\r` too, so collapsing does: a continuation line after one keeps its indent.
    @Test func aLoneCREndsALineAsALineFeedDoes() throws {
        let ctx = context("h,v", "1,a")
        #expect(try expander.collapse("h: 1\nv: a\r   b", context: ctx) == "1,\"a\nb\"")
        #expect(try expander.collapse("h: 1\rv: a\r   b", context: ctx) == "1,\"a\nb\"")
        #expect(expander.continuationIndent(context: ctx, record: "h: 1\rv: a") == 3)
        #expect(throws: Diagnostic(range: NSRange(location: 10, length: 2), message: "This row has only 2 fields.")) {
            try expander.collapse("h: 1\rv: a\rzz", context: ctx)
        }
    }

    @Test func shortBlankLinesMustBeFollowedByAContinuationLine() throws {
        let ctx = context("a,b", "1,2")
        #expect(throws: Diagnostic(range: NSRange(location: 5, length: 0), message: "This line should start with \"b:\".")) {
            try expander.collapse("a: 1\n\nb: 2", context: ctx)
        }
        #expect(throws: Diagnostic(range: NSRange(location: 10, length: 1), message: "This row has only 2 fields.")) {
            try expander.collapse("a: 1\nb: 2\n ", context: ctx)
        }
        #expect(try expander.collapse("a: x\n\n   y\nb: 2", context: ctx) == "\"x\n\ny\",2")
        #expect(try expander.collapse("a: x\n \n\n   y\nb: 2", context: ctx) == "\"x\n\n\ny\",2")
        #expect(try expander.collapse("a: 1\nb: x\n   \n   y", context: ctx) == "1,\"x\n\ny\"")
    }

    @Test func continuationLinesNeverLookLikeALabelStartingWithSpaces() throws {
        // A label of 26 spaces and ":x" would put values at column 26, where a continuation line ":x: 2" reads as that
        // label. Values start one past the label's spaces instead, so each line reads one way only.
        let spaces = String(repeating: " ", count: 26)
        let header = "a,\"\(spaces):x\""
        let row = "\"1\n:x: 2\",3"
        let expanded = try expander.expand(row, context: context(header, row), options: options)
        #expect(expanded == "a:" + String(repeating: " ", count: 25) + "1\n " + spaces + ":x: 2\n" + spaces + ":x: 3")
        #expect(try roundTrip(row, header: header) == row)
    }

    @Test func labelsStartingWithManySpacesStillCollapse() throws {
        let spaces = String(repeating: " ", count: 30)
        for row in ["1,2", "\"1\n:z\",2", "1,\"2\n3\""] {
            #expect(try roundTrip(row, header: "a,\"\(spaces)\"") == row, "\(row.debugDescription)")
            #expect(try roundTrip(row, header: "a,\"\(spaces)z\"") == row, "\(row.debugDescription)")
        }
    }

    @Test func valuesTooLongForOneFieldAreRefused() throws {
        let ctx = context("a,b", "1,2")
        let fits = "a: 1\nb: x" + String(repeating: "\n   y", count: CSVParser.quotedLineLimit)
        #expect(try expander.collapse(fits, context: ctx).hasPrefix("1,\"x\n"))
        let tooMany = "a: 1\nb: x" + String(repeating: "\n   y", count: CSVParser.quotedLineLimit + 1)
        #expect(throws: Diagnostic(range: NSRange(location: 8, length: 1), message: "This value is too long to save in one field.")) {
            try expander.collapse(tooMany, context: ctx)
        }
    }

    @Test func anyRowSurvivesARoundTripAndAnEditChangesOnlyItsField() throws {
        // A small fixed generator, so failures repeat.
        var seed: UInt64 = 11
        func next(_ bound: Int) -> Int {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Int((seed >> 33) % UInt64(bound))
        }
        let pieces = ["a", "1", ",", ":", "\"", "\n", "\r\n", "\r", " ", "  ", "\t", "\u{301}", "\u{FE0F}", "\u{200D}", "é"]
        func value() -> String { (0..<next(5)).map { _ in pieces[next(pieces.count)] }.joined() }
        let parser = CSVParser(separator: ",")
        func row(_ values: [String]) -> String {
            CSVParser.joined(values.map { value in
                next(2) == 0 ? parser.written(value)
                    : "\"" + value.replacingOccurrences(of: "\"", with: "\"\"", options: .literal) + "\""
            }, separator: ",")
        }
        for _ in 0..<500 {
            let header = row((0..<(1 + next(4))).map { _ in value() })
            let values = (0..<(1 + next(5))).map { _ in value() }
            let original = row(values)
            let ctx = context(header, original)
            let expanded = try expander.expand(original, context: ctx, options: options)
            let note = "header \(header.debugDescription), row \(original.debugDescription)"
            #expect(try expander.collapse(expanded, context: ctx) == original, "\(note)")

            let edited = next(values.count)
            let newValue = CSVRecordExpander.normalizedBreaks(values[edited]) + "Z"
            var newValues = values
            newValues[edited] = newValue
            let editedExpanded = try expander.expand(parser.line(values: newValues, original: nil), context: ctx, options: options)
            let originalText = original as NSString
            var expected = parser.firstRow(in: original).fields.map { originalText.substring(with: $0.range) }
            expected[edited] = parser.written(newValue)
            #expect(try expander.collapse(editedExpanded, context: ctx) == expected.joined(separator: ","),
                    "\(note), field \(edited)")
        }
    }

    @Test func validatingAnExpandedRowReportsWhatCollapsingWould() {
        let ctx = context("id,name", "1,Ada")
        #expect(expander.validate("id: 1\nname: Ada", context: ctx).isEmpty)
        #expect(expander.validate("id: 1\nnom: Ada", context: ctx).first?.message == "This line should start with \"name:\".")
        #expect(expander.validate("a,\"b").first?.message == CSVParser.unclosedQuote)
        #expect(expander.blankLineWarning == "Blank row.")
    }
}

extension CSVRecordExpanderTests {
    func crlfContext(original: String) -> RecordContext { RecordContext(labels: ["a", "b"], original: original, lineBreak: "\r\n") }

    @Test func changedFieldsGetTheFilesLineBreak() throws {
        let expander = CSVLanguage.csv.recordExpander!
        let context = RecordContext(labels: ["a", "b"], original: "1,2", lineBreak: "\r\n")
        #expect(try expander.expand("\"x\ny\",2", context: context, options: options) == "a: x\n   y\nb: 2")
        #expect(try expander.collapse("a: x\n   y\nb: 2", context: context) == "\"x\r\ny\",2")
        let kept = RecordContext(labels: ["a", "b"], original: "\"p\nq\",2", lineBreak: "\r\n")
        #expect(try expander.collapse("a: p\n   q\nb: 3", context: kept) == "\"p\nq\",3")   // unchanged field keeps LF
        // A line break before a combining mark is still a line break, and gets the file's too.
        let mark = try expander.expand("\"x\n\u{301}y\",2", context: context, options: options)
        #expect(try expander.collapse(mark, context: context) == "\"x\r\n\u{301}y\",2")
        #expect(try expander.collapse(mark, context: crlfContext(original: "\"x\n\u{301}y\",2")) == "\"x\n\u{301}y\",2")
        // The default stays a line feed, as small files have always written.
        let plain = RecordContext(labels: ["a", "b"], original: "1,2")
        #expect(plain.lineBreak == "\n")
        #expect(try expander.collapse("a: x\n   y\nb: 2", context: plain) == "\"x\ny\",2")
    }

    @Test func rowsAreCheckedAgainstTheHeader() {
        let expander = CSVLanguage.csv.recordExpander!
        let context = RecordContext(labels: ["a", "b", "c"])
        #expect(expander.checkRow("1,2", context: context).map(\.message) == ["Row has 2 fields; the header has 3."])
        #expect(expander.checkRow("1", context: context).map(\.message) == ["Row has 1 field; the header has 3."])
        #expect(expander.checkRow("1,2", context: context).map(\.severity) == [.warning])
        #expect(expander.checkRow("1,2", context: context).map(\.range) == [NSRange(location: 0, length: 3)])
        #expect(expander.checkRow("1,2,3", context: context).isEmpty)
        #expect(expander.checkRow("1,\"2", context: .none).map(\.message) == ["This quote is never closed."])
        #expect(expander.isBlankRow(""))
        #expect(!expander.isBlankRow("  "))
    }

    @Test func anEmptyRecordHasAFieldForEveryLabel() {
        let expander = CSVLanguage.csv.recordExpander!
        #expect(expander.emptyRecord(context: RecordContext(labels: ["a", "b", "c"])) == ",,")
        #expect(expander.emptyRecord(context: RecordContext(labels: ["a"])) == "\"\"")   // not a blank row
        #expect(expander.emptyRecord(context: .none) == "")
        #expect(CSVLanguage.tsv.recordExpander!.emptyRecord(context: RecordContext(labels: ["a", "b"])) == "\t")
    }
}
