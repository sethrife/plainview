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

    @Test func configuringWithAnUnusableSeparatorKeepsTheDefault() throws {
        for separator: Character in ["\"", "\n", "\r\n", "😀"] {
            let choice = try #require(CSVLanguage.csv.configured(separator: separator, firstRowIsHeader: true).separatorChoice)
            #expect(choice.separator == ",", "\(separator.debugDescription)")
        }
        let tsv = try #require(CSVLanguage.tsv.configured(separator: "\"", firstRowIsHeader: true).separatorChoice)
        #expect(tsv.separator == "\t")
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

    @Test func formatKeepsQuotesBeforeACombiningMark() throws {
        let text = "a,b\n\"x\"\"\u{301}y\",\"\"\"\u{301}\"\n"
        #expect(try format(text) == text)
        let values = CSVParser(separator: ",").rows(in: try format(text)).map { $0.fields.map(\.value) }
        #expect(values == [["a", "b"], ["x\"\u{301}y", "\"\u{301}"]])
    }

    @Test func aRowOfOneEmptyFieldStaysARow() throws {
        #expect(try format("a\n\"\"\n") == "a\n\"\"\n")
        #expect(try format("name\n\"\"\nBob\n") == "name\n\"\"\nBob\n")
        let choice = try #require(CSVLanguage.csv.separatorChoice)
        #expect(try choice.converting("a\n\"\"\n", to: ";") == "a\n\"\"\n")
    }

    @Test func theFinalLineBreakIsFoundAfterCRLFAndOnlyKeptAfterARow() throws {
        #expect(try format("a,b\r\n") == "a,b\n")
        #expect(try format("a,b\r") == "a,b\n")
        #expect(try format("\n\n") == "")
        #expect(try format("") == "")
        let choice = try #require(CSVLanguage.csv.separatorChoice)
        #expect(try choice.converting("a,b\r\n", to: ";") == "a;b\n")
        #expect(try choice.converting("\n\n", to: ";") == "\n\n")
    }

    @Test func valuesTooLongForOneFieldStopFormatAndConvert() throws {
        let long = "x\"" + String(repeating: "y", count: CSVParser.quotedLengthLimit - 2)
        #expect(throws: Diagnostic(range: NSRange(location: 2, length: CSVParser.quotedLengthLimit),
                                   message: "Line 2: This value is too long to save in one field.")) {
            try format("a\n" + long + "\n")
        }
        let choice = try #require(CSVLanguage.csv.separatorChoice)
        let wide = "x;" + String(repeating: "y", count: CSVParser.quotedLengthLimit - 2)
        #expect(throws: Diagnostic(range: NSRange(location: 6, length: CSVParser.quotedLengthLimit),
                                   message: "Line 2: This value is too long to save in one field.")) {
            try choice.converting("a,b\n1," + wide + "\n", to: ";")
        }
        let fits = "x;" + String(repeating: "y", count: CSVParser.quotedLengthLimit - 3)
        #expect(try choice.converting("a\n" + fits + "\n", to: ";") == "a\n\"" + fits + "\"\n")
    }

    @Test func convertingTheSeparatorRequotesAndKeepsBlankRows() throws {
        let choice = try #require(CSVLanguage.csv.separatorChoice)
        #expect(try choice.converting("a,\"b;c\"\n\n\"1,2\",3\n", to: ";") == "a;\"b;c\"\n\n1,2;3\n")
        #expect(throws: Diagnostic.self) { try choice.converting("\"open\n", to: ";") }
    }

    @Test func tokensColorTheHeaderNumbersSeparatorsAndQuotes() throws {
        let tokenizer = try #require(CSVLanguage.csv.tokenizer)
        let tokens = tokenizer.tokens(in: "id,name\n42,\"7\"\n", expanded: [])
        #expect(tokens == [
            Token(range: NSRange(location: 0, length: 2), kind: .key),
            Token(range: NSRange(location: 2, length: 1), kind: .comment),
            Token(range: NSRange(location: 3, length: 4), kind: .key),
            Token(range: NSRange(location: 8, length: 2), kind: .number),
            Token(range: NSRange(location: 10, length: 1), kind: .comment),
            Token(range: NSRange(location: 11, length: 1), kind: .comment),
            Token(range: NSRange(location: 13, length: 1), kind: .comment),
        ])
    }

    @Test func quotedHeaderNamesAreKeysAndUnclosedQuotesHaveNoClosingQuote() throws {
        let tokenizer = try #require(CSVLanguage.csv.tokenizer)
        let tokens = tokenizer.tokens(in: "\"id\",name\n\"x\"y,2\n\"7\",8,\"ab\"\"\n", expanded: [])
        #expect(tokens == [
            Token(range: NSRange(location: 0, length: 1), kind: .comment),
            Token(range: NSRange(location: 1, length: 2), kind: .key),
            Token(range: NSRange(location: 3, length: 1), kind: .comment),
            Token(range: NSRange(location: 4, length: 1), kind: .comment),
            Token(range: NSRange(location: 5, length: 4), kind: .key),
            Token(range: NSRange(location: 10, length: 1), kind: .comment),
            Token(range: NSRange(location: 12, length: 1), kind: .comment),
            Token(range: NSRange(location: 14, length: 1), kind: .comment),
            Token(range: NSRange(location: 15, length: 1), kind: .number),
            Token(range: NSRange(location: 17, length: 1), kind: .comment),
            Token(range: NSRange(location: 19, length: 1), kind: .comment),
            Token(range: NSRange(location: 20, length: 1), kind: .comment),
            Token(range: NSRange(location: 21, length: 1), kind: .number),
            Token(range: NSRange(location: 22, length: 1), kind: .comment),
            Token(range: NSRange(location: 23, length: 1), kind: .comment),
        ])
        let unclosedHeader = tokenizer.tokens(in: "\"ab", expanded: [])
        #expect(unclosedHeader == [Token(range: NSRange(location: 0, length: 1), kind: .comment),
                                   Token(range: NSRange(location: 1, length: 2), kind: .key)])
    }

    @Test func staleExpandedRangesDontCrash() throws {
        let tokenizer = try #require(CSVLanguage.csv.tokenizer)
        let header = [Token(range: NSRange(location: 0, length: 1), kind: .key),
                      Token(range: NSRange(location: 1, length: 1), kind: .comment),
                      Token(range: NSRange(location: 2, length: 1), kind: .key)]
        #expect(tokenizer.tokens(in: "a,b", expanded: [NSRange(location: 10, length: 2)]) == header)
        #expect(tokenizer.tokens(in: "a,b", expanded: [NSRange(location: NSNotFound, length: 0)]) == header)
        let text = "a,b\na: 1\nb: 2"
        let past = tokenizer.tokens(in: text, expanded: [NSRange(location: 4, length: 40)])
        #expect(past == header + [Token(range: NSRange(location: 4, length: 2), kind: .key),
                                  Token(range: NSRange(location: 7, length: 1), kind: .number),
                                  Token(range: NSRange(location: 9, length: 2), kind: .key),
                                  Token(range: NSRange(location: 12, length: 1), kind: .number)])
        let overlapping = tokenizer.tokens(in: text, expanded: [NSRange(location: 4, length: 4), NSRange(location: 5, length: 2),
                                                                 NSRange(location: 2, length: 1)])
        #expect(overlapping.first == header.first)
        #expect(zip(overlapping, overlapping.dropFirst()).allSatisfy { NSMaxRange($0.range) <= $1.range.location })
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
