import Foundation
import PlainviewKit

/// Colors CSV: header names as keys, separators and quotes dimmed, unquoted numbers as numbers; quoted values keep the
/// normal text color. Expanded rows show labels as keys and numeric values as numbers.
struct CSVTokenizer: Tokenizer {
    let parser: CSVParser
    let firstRowIsHeader: Bool

    /// Expanded ranges that start before where coloring has reached, or past the text, are skipped, and ranges running
    /// past the text are cut at its end, so stale ranges never crash.
    func tokens(in text: String, expanded: [NSRange]) -> [Token] {
        let units = Array(text.utf16)
        var tokens: [Token] = []
        var start = 0
        var nextExpanded = 0
        while start < units.count {
            while nextExpanded < expanded.count,
                  expanded[nextExpanded].location < start || expanded[nextExpanded].location >= units.count {
                nextExpanded += 1
            }
            if nextExpanded < expanded.count, expanded[nextExpanded].location == start {
                let range = expanded[nextExpanded]
                let end = range.length > units.count - start ? units.count : start + max(range.length, 0)
                tokens += layoutTokens(units, from: start, to: end)
                let atBreak = end < units.count && (units[end] == CSVParser.lf || units[end] == CSVParser.cr)
                start = atBreak ? CSVParser.pastLineBreak(in: units, at: end, end: units.count) : end
                nextExpanded += 1
                continue
            }
            let end = nextExpanded < expanded.count ? expanded[nextExpanded].location : units.count
            let row = parser.readRow(units, from: start, end: end)
            tokens += rowTokens(row, units, isHeader: firstRowIsHeader && start == 0)
            start = max(row.next, start + 1)
        }
        return tokens
    }

    /// A row of the record list: colored as the header only when it is the first row and the first row is the header.
    func tokens(inRow row: String, isFirst: Bool) -> [Token] {
        guard firstRowIsHeader, !isFirst else { return tokens(in: row, expanded: []) }
        return CSVTokenizer(parser: parser, firstRowIsHeader: false).tokens(in: row, expanded: [])
    }

    private func rowTokens(_ row: CSVParser.Row, _ units: [UInt16], isHeader: Bool) -> [Token] {
        guard !row.isBlank else { return [] }
        let unclosed = Set(row.problems.filter { $0.severity == .error }.map(\.range.location))
        var tokens: [Token] = []
        func add(_ start: Int, _ end: Int, _ kind: TokenKind) {
            if end > start { tokens.append(Token(range: NSRange(location: start, length: end - start), kind: kind)) }
        }
        for (index, field) in row.fields.enumerated() {
            let open = field.range.location
            let fieldEnd = NSMaxRange(field.range)
            if field.isQuoted {
                let closing = unclosed.contains(open) ? nil : Self.closingQuote(units, after: open, end: fieldEnd)
                add(open, open + 1, .comment)
                if isHeader { add(open + 1, closing ?? fieldEnd, .key) }
                if let closing {
                    add(closing, closing + 1, .comment)
                    if isHeader { add(closing + 1, fieldEnd, .key) }
                }
            } else if isHeader {
                add(open, fieldEnd, .key)
            } else if Self.isNumber(field.value) {
                add(open, fieldEnd, .number)
            }
            if index < row.fields.count - 1 { add(fieldEnd, fieldEnd + 1, .comment) }
        }
        return tokens
    }

    /// The quote closing the quoted field opened at `open`, skipping doubled quotes, or nil before `end`.
    static func closingQuote(_ units: [UInt16], after open: Int, end: Int) -> Int? {
        var i = open + 1
        while i < end {
            if units[i] == CSVParser.quote {
                if i + 1 < end, units[i + 1] == CSVParser.quote {
                    i += 2
                    continue
                }
                return i
            }
            i += 1
        }
        return nil
    }

    /// An expanded row: each line not starting with a space is `label: value`; lines starting with one continue a value.
    private func layoutTokens(_ units: [UInt16], from start: Int, to end: Int) -> [Token] {
        var tokens: [Token] = []
        var lineStart = start
        let end = min(end, units.count)
        while lineStart < end {
            var lineEnd = lineStart
            while lineEnd < end, units[lineEnd] != CSVParser.lf, units[lineEnd] != CSVParser.cr { lineEnd += 1 }
            if lineStart < lineEnd, units[lineStart] != 0x20,
               let colon = units[lineStart..<lineEnd].firstIndex(of: 0x3A) {
                tokens.append(Token(range: NSRange(location: lineStart, length: colon + 1 - lineStart), kind: .key))
                var valueStart = colon + 1
                while valueStart < lineEnd, units[valueStart] == 0x20 { valueStart += 1 }
                if valueStart < lineEnd, Self.isNumber(String(decoding: units[valueStart..<lineEnd], as: UTF16.self)) {
                    tokens.append(Token(range: NSRange(location: valueStart, length: lineEnd - valueStart), kind: .number))
                }
            }
            lineStart = CSVParser.pastLineBreak(in: units, at: lineEnd, end: end)
        }
        return tokens
    }

    /// An optional sign, digits, an optional fraction with digits, and an optional exponent with digits.
    static func isNumber(_ text: String) -> Bool {
        var units = Substring(text).utf8[...]
        func digits() -> Int {
            var count = 0
            while let unit = units.first, (0x30...0x39).contains(unit) {
                units = units.dropFirst()
                count += 1
            }
            return count
        }
        if let sign = units.first, sign == 0x2B || sign == 0x2D { units = units.dropFirst() }
        guard digits() > 0 else { return false }
        if units.first == 0x2E {
            units = units.dropFirst()
            guard digits() > 0 else { return false }
        }
        if let e = units.first, e == 0x65 || e == 0x45 {
            units = units.dropFirst()
            if let sign = units.first, sign == 0x2B || sign == 0x2D { units = units.dropFirst() }
            guard digits() > 0 else { return false }
        }
        return units.isEmpty
    }
}
