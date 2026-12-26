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
