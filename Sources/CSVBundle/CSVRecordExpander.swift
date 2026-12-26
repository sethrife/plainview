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
        let name = labels[index].replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ").replacingOccurrences(of: "\n", with: " ")
        return name.isEmpty ? "\(index + 1)" : name
    }

    /// Where values start: after the longest label, up to `longLabel` characters, its colon and one space.
    static func valueColumn(_ labels: [String]) -> Int { min(labels.map(\.count).max() ?? 0, longLabel) + 2 }

    /// A value as shown: in quotes when spaces at its edges or a quote at its start would otherwise be lost.
    static func shown(_ value: String) -> String {
        let units = value.utf16
        let needsQuotes = units.first == 0x22 || units.first == 0x20 || units.first == 0x09
            || units.last == 0x20 || units.last == 0x09
        return needsQuotes ? "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : value
    }

    /// The lines of a value, split at `\r\n`, `\r` and `\n`.
    static func lines(of value: String) -> [String] {
        value.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n")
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
            let pad = String(repeating: " ", count: max(1, column - prefix.count))
            return prefix + pad + Self.lines(of: shown).joined(separator: "\n" + indent)
        }.joined(separator: "\n")
    }

    // MARK: Collapsing

    func collapse(_ text: String, context: RecordContext) throws -> String {
        let lines = text.components(separatedBy: "\n").map { $0.hasSuffix("\r") ? String($0.dropLast()) : $0 }
        let count = context.original.map { parser.firstRow(in: $0).fields.count }
            ?? context.labels?.count
            ?? Self.numberedFieldCount(lines)
        let labels = (0..<count).map { Self.label($0, in: context.labels) }
        let column = Self.valueColumn(labels)
        let indent = String(repeating: " ", count: column)

        var values: [(lines: [String], location: Int)] = []
        var offset = 0
        for line in lines {
            let length = line.utf16.count
            defer { offset += length + 1 }
            let next = values.count
            if next < labels.count, line.hasPrefix(labels[next] + ":") {
                let prefix = labels[next] + ":"
                var rest = Substring(line.dropFirst(prefix.count))
                var spaces = max(1, column - prefix.count)
                while spaces > 0, rest.first == " " {
                    rest = rest.dropFirst()
                    spaces -= 1
                }
                values.append(([String(rest)], offset + (line.utf16.count - rest.utf16.count)))
            } else if !values.isEmpty, line.hasPrefix(indent) {
                values[values.count - 1].lines.append(String(line.dropFirst(column)))
            } else if !values.isEmpty, line.allSatisfy({ $0 == " " }) {
                values[values.count - 1].lines.append("")
            } else {
                let message = next < labels.count ? "This line should start with \"\(labels[next]):\"."
                    : "This row has only \(labels.count) field\(labels.count == 1 ? "" : "s")."
                throw Diagnostic(range: NSRange(location: offset, length: length), message: message)
            }
        }
        if values.count < labels.count {
            throw Diagnostic(range: NSRange(location: text.utf16.count, length: 0),
                             message: "The field \"\(labels[values.count])\" is missing.")
        }
        let read = try values.map { value in try Self.unquoted(value.lines.joined(separator: "\n"), at: value.location) }
        return parser.line(values: read, original: context.original)
    }

    /// How many fields lines labeled `1:`, `2:` and so on give, for a record without labels or its original.
    static func numberedFieldCount(_ lines: [String]) -> Int {
        var count = 0
        for line in lines where line.hasPrefix("\(count + 1):") { count += 1 }
        return count
    }

    /// A value as typed: one in quotes loses them, with doubled quotes made single.
    static func unquoted(_ value: String, at location: Int) throws -> String {
        guard value.hasPrefix("\"") else { return value }
        guard value.count >= 2, value.hasSuffix("\"") else {
            throw Diagnostic(range: NSRange(location: location, length: 1),
                             message: "This value starts with a quote, so it must end with one.")
        }
        return String(value.dropFirst().dropLast()).replacingOccurrences(of: "\"\"", with: "\"")
    }
}
