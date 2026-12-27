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

    static let unusableSeparator = "That separator can't be used."

    public let info: BundleInfo
    public let defaultSeparator: Character
    public let separator: Character
    public let firstRowIsHeader: Bool
    let parser: CSVParser

    init(info: BundleInfo, defaultSeparator: Character, separator: Character? = nil, firstRowIsHeader: Bool = true) {
        self.info = info
        self.defaultSeparator = defaultSeparator
        self.separator = separator.flatMap { CSVParser.isUsableSeparator($0) ? $0 : nil } ?? defaultSeparator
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

    /// An unusable separator (`CSVParser.isUsableSeparator`) gives the default separator instead.
    public func configured(separator: Character, firstRowIsHeader: Bool) -> any LanguageBundle {
        CSVLanguage(info: info, defaultSeparator: defaultSeparator, separator: separator, firstRowIsHeader: firstRowIsHeader)
    }

    public func converting(_ text: String, to separator: Character) throws -> String {
        guard CSVParser.isUsableSeparator(separator) else {
            throw Diagnostic(range: NSRange(location: 0, length: 0), message: Self.unusableSeparator)
        }
        return try CSVRewriter.rewrite(text, reading: parser, writing: CSVParser(separator: separator), keepsBlankRows: true)
    }

    public func convertingRow(_ row: String, to separator: Character) throws -> String {
        guard CSVParser.isUsableSeparator(separator) else {
            throw Diagnostic(range: NSRange(location: 0, length: 0), message: Self.unusableSeparator)
        }
        return try CSVRewriter.rewrite(row, reading: parser, writing: CSVParser(separator: separator),
                                       keepsBlankRows: true, namesLines: false)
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
                               message: CSVRecordExpander.fieldCountMessage(count, header: headerCount)))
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
    /// Every row of `text` read with `reading` and written with `writing`, quoting only what needs it. Each row keeps
    /// its own line ending, such as CRLF between rows of a file whose quoted values hold LF, so a last row without one
    /// gets none; a blank row left out takes its ending with it. Throws the first unclosed quote, or the first value
    /// whose written form would read back as an unclosed quote, naming its line.
    /// `namesLines` false leaves the line out of a problem's message, for one row of the record list, which names it.
    static func rewrite(_ text: String, reading: CSVParser, writing: CSVParser, keepsBlankRows: Bool,
                        namesLines: Bool = true) throws -> String {
        let rows = reading.rows(in: text)
        let string = text as NSString
        let lineIndex = namesLines ? LineIndex(text) : nil
        func problem(at range: NSRange, _ message: String) -> Diagnostic {
            guard let lineIndex else { return Diagnostic(range: range, message: message) }
            return Diagnostic(range: range, message: "Line \(lineIndex.line(at: range.location) + 1): \(message)")
        }
        func ending(of row: CSVParser.Row) -> String {
            let end = NSMaxRange(row.range)
            return string.substring(with: NSRange(location: end, length: row.next - end))
        }
        var output = ""
        for row in rows {
            if let error = row.problems.first(where: { $0.severity == .error }) {
                throw problem(at: error.range, error.message)
            }
            if row.isBlank {
                if keepsBlankRows { output += ending(of: row) }
                continue
            }
            let fields = row.fields.map { writing.written($0.value) }
            if let index = fields.firstIndex(where: { !writing.fitsInOneField($0) }) {
                throw problem(at: row.fields[index].range, CSVParser.tooLongForOneField)
            }
            output += CSVParser.joined(fields, separator: writing.separator) + ending(of: row)
        }
        return output
    }
}
