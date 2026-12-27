import Foundation
import Testing
import PlainviewKit
@testable import CSVBundle

private func problems(_ text: String, _ bundle: CSVLanguage = .csv) -> [String] {
    (bundle.validator?.validate(text) ?? []).map(\.message)
}

private func format(_ text: String, _ bundle: CSVLanguage = .csv) throws -> String {
    try #require(bundle.formatter).format(text, options: FormatOptions())
}

/// A small fixed generator, so failures repeat.
private struct Generator {
    var seed: UInt64
    mutating func next(_ bound: Int) -> Int {
        seed = seed &* 6364136223846793005 &+ 1442695040888963407
        return Int((seed >> 33) % UInt64(bound))
    }
    mutating func value() -> String {
        let pieces = ["a", "1", ",", ";", "\t", "|", "\"", "\"\"", "\n", "\r\n", "\r", " ", "\u{301}", "\u{FE0F}", "\u{200D}", "é", "😀"]
        return (0..<next(5)).map { _ in pieces[next(pieces.count)] }.joined()
    }
    /// A row written with `parser`, each field quoted only where needed or always.
    mutating func row(_ values: [String], _ parser: CSVParser) -> String {
        let fields = values.map { value in
            next(2) == 0 ? parser.written(value) : "\"" + value.replacingOccurrences(of: "\"", with: "\"\"", options: .literal) + "\""
        }
        return CSVParser.joined(fields, separator: parser.separator)
    }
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

    @Test func convertingToAnUnusableSeparatorThrows() throws {
        let choice = try #require(CSVLanguage.csv.separatorChoice)
        for separator: Character in ["\"", "\n", "\r", "\r\n", "😀", "e\u{301}"] {
            #expect(throws: Diagnostic(range: NSRange(location: 0, length: 0), message: "That separator can't be used."),
                    "\(separator.debugDescription)") {
                try choice.converting("a,b\n1,2\n", to: separator)
            }
        }
        #expect(try choice.converting("a,b\n", to: "\t") == "a\tb\n")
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

    @Test func theFinalLineBreakKeepsItsKindAndIsOnlyKeptAfterARow() throws {
        #expect(try format("a,b\r\n") == "a,b\r\n")
        #expect(try format("a,b\r") == "a,b\r")
        #expect(try format("a,b\n") == "a,b\n")
        #expect(try format("\n\n") == "")
        #expect(try format("") == "")
        let choice = try #require(CSVLanguage.csv.separatorChoice)
        #expect(try choice.converting("a,b\r\n", to: ";") == "a;b\r\n")
        #expect(try choice.converting("\n\n", to: ";") == "\n\n")
    }

    /// Excel style, as in a file whose line endings are Mixed: CRLF between rows, LF inside quoted values.
    @Test func formatAndConvertKeepEachRowsLineEnding() throws {
        let excel = "a,b\r\n\"x\ny\",2\r\n"
        #expect(try format(excel) == excel)
        let choice = try #require(CSVLanguage.csv.separatorChoice)
        #expect(try choice.converting(excel, to: ";") == "a;b\r\n\"x\ny\";2\r\n")
        // Blank rows that Format drops take their line endings with them; Convert keeps both.
        #expect(try format("\"a\"\r\n\r\nb\n\nc\r") == "a\r\nb\nc\r")
        #expect(try choice.converting("a\r\n\r\nb\n\nc", to: ";") == "a\r\n\r\nb\n\nc")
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

    @Test func formatAndConvertKeepEveryValueOfAnyRows() throws {
        var generator = Generator(seed: 7)
        let comma = CSVParser(separator: ",")
        let toSemicolons = try #require(CSVLanguage.csv.separatorChoice)
        let fromSemicolons = try #require(CSVLanguage.csv.configured(separator: ";", firstRowIsHeader: true).separatorChoice)
        for _ in 0..<500 {
            let rows = (0..<(1 + generator.next(4))).map { _ in (0..<(1 + generator.next(4))).map { _ in generator.value() } }
            let breaks = ["\n", "\r\n", "\r"]
            var text = ""
            for (index, row) in rows.enumerated() {
                text += generator.row(row, comma)
                if index < rows.count - 1 || generator.next(2) == 0 { text += breaks[generator.next(breaks.count)] }
            }
            let read = { (text: String, parser: CSVParser) in parser.rows(in: text).map { $0.fields.map(\.value) } }
            #expect(read(text, comma) == rows, "\(text.debugDescription)")
            let formatted = try format(text)
            #expect(read(formatted, comma) == rows, "\(text.debugDescription)")
            #expect(try format(formatted) == formatted, "\(text.debugDescription)")
            let semicolons = try toSemicolons.converting(text, to: ";")
            #expect(read(semicolons, CSVParser(separator: ";")) == rows, "\(text.debugDescription)")
            let back = try fromSemicolons.converting(semicolons, to: ",")
            #expect(read(back, comma) == rows, "\(text.debugDescription)")
            #expect(back == formatted, "\(text.debugDescription)")
        }
    }

    @Test func atMostAThousandErrorsAndAThousandWarnings() {
        // A quote 1,001 line breaks from the next one is never closed, so each of these is an error.
        let unclosed = String(repeating: "\"x" + String(repeating: "\n", count: CSVParser.quotedLineLimit + 1), count: 1_005)
        let found = CSVLanguage.csv.validator?.validate("a\n" + unclosed + "b\n") ?? []
        #expect(found.filter { $0.severity == .error }.count == CSVValidator.maxDiagnostics)
        #expect(found.filter { $0.severity == .warning }.count <= CSVValidator.maxDiagnostics)
        let stray = String(repeating: "x\"y\n", count: 1_005)
        let warnings = CSVLanguage.csv.validator?.validate("a\n" + stray) ?? []
        #expect(warnings.count == CSVValidator.maxDiagnostics)
        #expect(warnings.allSatisfy { $0.severity == .warning })
        #expect(warnings.last?.message == "Line 1001: \(CSVParser.strayQuote)")
    }

    @Test func problemsInRowsThatSpanLinesNameTheLineTheyAreOn() {
        #expect(problems("a,b\n1,\"x\ny\"z\n") == ["Line 3: \(CSVParser.textAfterQuote)"])
        #expect(problems("a,b\n\"x\ny\",2,3\n") == ["Line 2: Row has 3 fields; the header has 2."])
        #expect(problems("a,b\n\"x\r\ny\",2\n\"open\n") == ["Line 4: This quote is never closed.",
                                                       "Line 4: Row has 1 field; the header has 2."])
    }

    @Test func tsvFormatsAndConverts() throws {
        #expect(try format("\"a\"\t\"b c\"\n\n\"x\ty\"\t\" z\"\t1,2\n", .tsv) == "a\tb c\n\"x\ty\"\t\" z\"\t1,2\n")
        let tsv = try #require(CSVLanguage.tsv.separatorChoice)
        #expect(try tsv.converting("a\t\"b,c\"\n1,2\t3\n", to: ",") == "a,\"b,c\"\n\"1,2\",3\n")
        let csv = try #require(CSVLanguage.csv.separatorChoice)
        #expect(try csv.converting("a,\"b,c\"\n\"1,2\",\"x\ty\"\n", to: "\t") == "a\tb,c\n1,2\t\"x\ty\"\n")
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

extension CSVLanguageTests {
    /// The record list's checker, over rows the CSV scanner finds in the file's bytes, reports what the small-file
    /// validator reports for the same text: the same messages, naming the same lines, with the same severities, at the
    /// same places in the text (but for blank rows, whose ranges differ). (Texts without U+2028, U+2029 or U+0085,
    /// which only small files count as line breaks.)
    @Test func largeFilesReportWhatSmallFilesReport() throws {
        var generator = SeededGenerator(seed: 2026)
        let pieces = ["a", "1", ",", ";", "\t", "§", "\"", "\"\"", "\n", "\n", "\r\n", "\r", " ", "é", "😀", "\u{301}"]
        let bundles = [CSVLanguage.csv, CSVLanguage.tsv,
                       CSVLanguage.csv.configured(separator: ";", firstRowIsHeader: false) as! CSVLanguage,
                       CSVLanguage.tsv.configured(separator: "\t", firstRowIsHeader: false) as! CSVLanguage,
                       CSVLanguage.csv.configured(separator: "§", firstRowIsHeader: true) as! CSVLanguage]
        for _ in 0..<1_200 {
            let text = (0..<Int.random(in: 0...40, using: &generator))
                .map { _ in pieces.randomElement(using: &generator)! }.joined()
            for bundle in bundles {
                let blankStarts = Set(bundle.parser.rows(in: text).filter(\.isBlank).map(\.range.location))
                let small = (bundle.validator?.validate(text) ?? []).map { problem in
                    let blank = problem.message.hasSuffix("Blank row.") && blankStarts.contains(problem.range.location)
                    return "\(problem.severity) @\(blank ? "-" : String(problem.range.location)): \(problem.message)"
                }
                let data = Data(text.utf8)
                var list = LineList(file: try LineFile(data: data), scanner: bundle.parser.rowScanner)
                list.scanAll()
                let expander = try #require(bundle.recordExpander)
                let large = LineChecker(expander: expander).check(list, header: { document in
                    document.count > 0 ? expander.context(forHeader: document.text(ofLine: 0)) : .none
                }).problems.map { problem in
                    let rowStart = String(decoding: data[..<list.byteRange(ofLine: problem.line).lowerBound], as: UTF8.self)
                        .utf16.count
                    let blank = expander.isBlankRow(list.text(ofLine: problem.line))
                    let location = blank ? "-" : String(rowStart + problem.diagnostic.range.location)
                    return "\(problem.diagnostic.severity) @\(location): \(problem.diagnostic.message)"
                }
                #expect(large == small, "\(text.debugDescription) in \(bundle.info.name), separator \(bundle.separator)")
            }
        }
    }
}

@Test func onlyTheFirstRowOfAListIsColoredAsTheHeader() throws {
    let tokenizer = try #require(CSVLanguage.csv.tokenizer)
    #expect(tokenizer.tokens(inRow: "name,age", isFirst: true).first?.kind == .key)
    let row = tokenizer.tokens(inRow: "Ada,36", isFirst: false)
    #expect(!row.contains { $0.kind == .key })
    #expect(row.contains { $0.kind == .number && $0.range == NSRange(location: 4, length: 2) })
    // Without a header, the first row is a row like any other.
    let plain = try #require(CSVLanguage.csv.configured(separator: ",", firstRowIsHeader: false).tokenizer)
    #expect(plain.tokens(inRow: "1,2", isFirst: true).allSatisfy { $0.kind != .key })
}

@Test func oneRowIsFormattedAndConvertedForTheList() throws {
    let expander = try #require(CSVLanguage.csv.recordExpander)
    #expect(try expander.formatRow("\"1\",\"a\nb\",\" c\"") == "1,\"a\nb\",\" c\"")
    #expect(try expander.formatRow("\"x\"\"\"") == "\"x\"\"\"")
    #expect(throws: Diagnostic(range: NSRange(location: 2, length: 1), message: "This quote is never closed.")) {
        try expander.formatRow("1,\"never")
    }
    #expect(try CSVLanguage.csv.convertingRow("a,\"b;c\",\"d\ne\"", to: ";") == "a;\"b;c\";\"d\ne\"")
    #expect(try CSVLanguage.csv.convertingRow("", to: ";") == "")
    #expect(throws: Diagnostic.self) { try CSVLanguage.csv.convertingRow("a,b", to: "\"") }
}
