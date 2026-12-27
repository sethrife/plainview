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
    /// A row's first line starts with a label and its last line ends with a value, so typing at either edge edits it.
    var editsAtEdgesJoin: Bool { true }

    /// The value column: a line right after the row starting with this many spaces continues its last value.
    func continuationIndent(context: RecordContext, record: String) -> Int? {
        Self.valueColumn(labels(context: context, lines: Self.lines(ofExpanded: record)))
    }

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

    /// Problems in a row as written in the file, and a warning when its fields aren't the header's, as
    /// `CSVValidator` finds them in a small file.
    func checkRow(_ row: String, context: RecordContext) -> [Diagnostic] {
        let read = parser.firstRow(in: row)
        var problems = read.problems
        if let labels = context.labels, read.fields.count != labels.count {
            problems.append(Diagnostic(range: read.range, severity: .warning,
                                       message: Self.fieldCountMessage(read.fields.count, header: labels.count)))
        }
        return problems
    }

    /// Only an empty row is blank: one of spaces is a record of one field.
    func isBlankRow(_ text: String) -> Bool { text.isEmpty }

    /// The row with quotes only where needed, as Format writes it in a small file.
    func formatRow(_ row: String) throws -> String {
        try CSVRewriter.rewrite(row, reading: parser, writing: parser, keepsBlankRows: true, namesLines: false)
    }

    /// A row of empty fields, one per label, written so that one field doesn't make a blank row.
    func emptyRecord(context: RecordContext) -> String {
        guard let labels = context.labels, !labels.isEmpty else { return "" }
        return CSVParser.joined(Array(repeating: "", count: labels.count), separator: parser.separator)
    }

    /// The warning for a row with `count` fields under a header with `header`.
    static func fieldCountMessage(_ count: Int, header: Int) -> String {
        "Row has \(count) field\(count == 1 ? "" : "s"); the header has \(header)."
    }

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
        let name = normalizedBreaks(labels[index]).replacingOccurrences(of: "\n", with: " ", options: .literal)
        return name.isEmpty ? "\(index + 1)" : name
    }

    /// Where values start: after the longest label, up to `longLabel` characters, its colon and one space. Always past
    /// the spaces a label starts with, so a label's line never starts like a continuation line.
    static func valueColumn(_ labels: [String]) -> Int {
        let column = min(labels.map(\.count).max() ?? 0, longLabel) + 2
        let leadingSpaces = labels.map { $0.unicodeScalars.prefix { $0 == " " }.count }.max() ?? 0
        return max(column, leadingSpaces + 1)
    }

    /// The spaces between a label's colon and its value.
    static func padding(_ label: String, column: Int) -> Int { max(1, column - label.count - 1) }

    /// A value as shown: in quotes when spaces at its edges or a quote at its start would otherwise be lost.
    static func shown(_ value: String) -> String {
        let units = value.utf16
        let needsQuotes = units.first == 0x22 || units.first == 0x20 || units.first == 0x09
            || units.last == 0x20 || units.last == 0x09
        guard needsQuotes else { return value }
        return "\"" + value.replacingOccurrences(of: "\"", with: "\"\"", options: .literal) + "\""
    }

    /// `text` with `\r\n` and `\r` made `\n`.
    static func normalizedBreaks(_ text: String) -> String {
        text.replacingOccurrences(of: "\r\n", with: "\n", options: .literal)
            .replacingOccurrences(of: "\r", with: "\n", options: .literal)
    }

    /// The lines of a value, split at `\r\n`, `\r` and `\n`, even where a combining mark follows the break.
    static func lines(of value: String) -> [String] {
        normalizedBreaks(value).unicodeScalars.split(separator: "\n", omittingEmptySubsequences: false)
            .map { String(String.UnicodeScalarView($0)) }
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
            let pad = String(repeating: " ", count: Self.padding(label, column: column))
            return prefix + pad + Self.lines(of: shown).joined(separator: "\n" + indent)
        }.joined(separator: "\n")
    }

    // MARK: Collapsing

    /// A line of an expanded row, matched by Unicode scalars so a combining mark after a space or a line break doesn't
    /// hide it, and how many UTF-16 units its line break takes.
    typealias Line = (scalars: String.UnicodeScalarView, breakLength: Int)

    /// The lines of an expanded row, split at `\r\n`, `\r` and `\n`, as the editor breaks them.
    static func lines(ofExpanded text: String) -> [Line] {
        let scalars = Array(text.unicodeScalars)
        var lines: [Line] = []
        var start = 0, index = 0
        while index < scalars.count {
            let scalar = scalars[index]
            guard scalar == "\n" || scalar == "\r" else {
                index += 1
                continue
            }
            let length = scalar == "\r" && index + 1 < scalars.count && scalars[index + 1] == "\n" ? 2 : 1
            lines.append((String.UnicodeScalarView(scalars[start..<index]), length))
            index += length
            start = index
        }
        lines.append((String.UnicodeScalarView(scalars[start...]), 1))
        return lines
    }

    /// The labels of an expanded row: one per field of its original, or of its context's labels, or else one per
    /// numbered line.
    func labels(context: RecordContext, lines: [Line], originalFields: [CSVParser.Field]? = nil) -> [String] {
        let fields = originalFields ?? context.original.map { parser.firstRow(in: $0).fields }
        let count = fields?.count ?? context.labels?.count ?? Self.numberedFieldCount(lines)
        return (0..<count).map { Self.label($0, in: context.labels) }
    }

    func collapse(_ text: String, context: RecordContext) throws -> String {
        let lines = Self.lines(ofExpanded: text)
        let originalFields = context.original.map { parser.firstRow(in: $0).fields }
        let labels = labels(context: context, lines: lines, originalFields: originalFields)
        let column = Self.valueColumn(labels)

        var values: [(lines: [String], location: Int, firstLineLength: Int)] = []
        var offset = 0
        for (index, line) in lines.enumerated() {
            let lineStart = offset
            let length = String(line.scalars).utf16.count
            offset += length + line.breakLength
            let next = values.count
            if !values.isEmpty, Self.isContinuation(line.scalars, column: column) {
                values[values.count - 1].lines.append(String(String.UnicodeScalarView(line.scalars.dropFirst(column))))
            } else if next < labels.count, line.scalars.starts(with: (labels[next] + ":").unicodeScalars) {
                var rest = line.scalars.dropFirst((labels[next] + ":").unicodeScalars.count)
                var spaces = Self.padding(labels[next], column: column)
                while spaces > 0, rest.first == " " {
                    rest = rest.dropFirst()
                    spaces -= 1
                }
                let value = String(String.UnicodeScalarView(rest))
                let valueLength = value.utf16.count
                values.append(([value], lineStart + length - valueLength, valueLength))
            } else if !values.isEmpty, Self.isShortBlank(line.scalars, column: column),
                      Self.continuationFollows(lines, after: index, column: column) {
                values[values.count - 1].lines.append("")
            } else {
                let message = next < labels.count ? "This line should start with \"\(labels[next]):\"."
                    : "This row has only \(labels.count) field\(labels.count == 1 ? "" : "s")."
                throw Diagnostic(range: NSRange(location: lineStart, length: length), message: message)
            }
        }
        if values.count < labels.count {
            throw Diagnostic(range: NSRange(location: text.utf16.count, length: 0),
                             message: "The field \"\(labels[values.count])\" is missing.")
        }
        let read = try values.enumerated().map { index, value in
            let read = try Self.unquoted(value.lines.joined(separator: "\n"), at: value.location)
            // A field left unchanged keeps the line breaks it had, which show as \n here. Compared as UTF-16, as
            // canonically equivalent text, such as "é" written two ways, is still a change.
            if let originalFields, index < originalFields.count,
               Self.normalizedBreaks(originalFields[index].value).utf16.elementsEqual(read.utf16) {
                return originalFields[index].value
            }
            // A changed one gets the context's line break, such as the file's own.
            guard context.lineBreak != "\n" else { return read }
            return read.replacingOccurrences(of: "\n", with: context.lineBreak, options: .literal)
        }
        let fields = parser.fields(values: read, original: context.original)
        if let index = fields.firstIndex(where: { !parser.fitsInOneField($0) }) {
            throw Diagnostic(range: NSRange(location: values[index].location, length: values[index].firstLineLength),
                             message: CSVParser.tooLongForOneField)
        }
        return CSVParser.joined(fields, separator: parser.separator)
    }

    /// A line continuing a value: it starts with `column` spaces.
    static func isContinuation(_ line: String.UnicodeScalarView, column: Int) -> Bool {
        line.count >= column && line.prefix(column).allSatisfy { $0 == " " }
    }

    /// An empty or spaces-only line shorter than the value column.
    static func isShortBlank(_ line: String.UnicodeScalarView, column: Int) -> Bool {
        line.count < column && line.allSatisfy { $0 == " " }
    }

    /// Whether a continuation line follows line `index`, after any more short blank lines.
    static func continuationFollows(_ lines: [Line], after index: Int, column: Int) -> Bool {
        var next = index + 1
        while next < lines.count, isShortBlank(lines[next].scalars, column: column) { next += 1 }
        return next < lines.count && isContinuation(lines[next].scalars, column: column)
    }

    /// How many fields lines labeled `1:`, `2:` and so on give, for a record without labels or its original.
    static func numberedFieldCount(_ lines: [Line]) -> Int {
        var count = 0
        for line in lines where line.scalars.starts(with: "\(count + 1):".unicodeScalars) { count += 1 }
        return count
    }

    /// A value as typed: one in quotes loses them, with doubled quotes made single.
    static func unquoted(_ value: String, at location: Int) throws -> String {
        let units = value.utf16
        guard units.first == 0x22 else { return value }
        guard units.count >= 2, units.last == 0x22 else {
            throw Diagnostic(range: NSRange(location: location, length: 1),
                             message: "This value starts with a quote, so it must end with one.")
        }
        return String(decoding: Array(units.dropFirst().dropLast()), as: UTF16.self)
            .replacingOccurrences(of: "\"\"", with: "\"", options: .literal)
    }
}
