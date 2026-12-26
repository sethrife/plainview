import Foundation
import PlainviewKit

/// Colors CSV: header names as keys, separators and quotes dimmed, numbers as numbers. Expanded rows show labels as keys
/// and numeric values as numbers.
struct CSVTokenizer: Tokenizer {
    let parser: CSVParser
    let firstRowIsHeader: Bool

    func tokens(in text: String, expanded: [NSRange]) -> [Token] {
        let units = Array(text.utf16)
        var tokens: [Token] = []
        var start = 0
        var nextExpanded = 0
        while start < units.count {
            if nextExpanded < expanded.count, start >= expanded[nextExpanded].location {
                let range = expanded[nextExpanded]
                tokens += layoutTokens(units, in: range)
                start = CSVParser.pastLineBreak(in: units, at: NSMaxRange(range), end: units.count)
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

    private func rowTokens(_ row: CSVParser.Row, _ units: [UInt16], isHeader: Bool) -> [Token] {
        guard !row.isBlank else { return [] }
        var tokens: [Token] = []
        for (index, field) in row.fields.enumerated() {
            if isHeader {
                if field.range.length > 0 { tokens.append(Token(range: field.range, kind: .key)) }
            } else if field.isQuoted {
                tokens.append(Token(range: NSRange(location: field.range.location, length: 1), kind: .comment))
                let closing = NSMaxRange(field.range) - 1
                let isClosed = field.range.length >= 2 && units[closing] == CSVParser.quote
                if isClosed, Self.isNumber(field.value) {
                    tokens.append(Token(range: NSRange(location: field.range.location + 1, length: field.range.length - 2),
                                        kind: .number))
                }
                if isClosed { tokens.append(Token(range: NSRange(location: closing, length: 1), kind: .comment)) }
            } else if Self.isNumber(field.value) {
                tokens.append(Token(range: field.range, kind: .number))
            }
            if index < row.fields.count - 1 {
                tokens.append(Token(range: NSRange(location: NSMaxRange(field.range), length: 1), kind: .comment))
            }
        }
        return tokens
    }

    /// An expanded row: each line not starting with a space is `label: value`; lines starting with one continue a value.
    private func layoutTokens(_ units: [UInt16], in range: NSRange) -> [Token] {
        var tokens: [Token] = []
        var lineStart = range.location
        let end = NSMaxRange(range)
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
