import Foundation
import PlainviewKit

/// Reads and writes rows of separated values, such as CSV. A quote opens a quoted field only at the start of a field,
/// and a row ends at a line break outside quotes. Offsets are UTF-16.
public struct CSVParser: RecordFinder {
    /// A quoted field running past this many line breaks, or this many UTF-16 units, is taken as never closed.
    public static let quotedLineLimit = 1_000
    public static let quotedLengthLimit = 1_000_000

    static let unclosedQuote = "This quote is never closed."
    static let strayQuote = "A quote inside a field that doesn't start with one is kept as part of the value."
    static let textAfterQuote = "Text after a closing quote is kept as part of the value."
    static let tooLongForOneField = "This value is too long to save in one field."

    static let quote: UInt16 = 0x22
    static let lf: UInt16 = 0x0A
    static let cr: UInt16 = 0x0D

    public struct Field: Sendable, Equatable {
        /// The value: without the quotes around it, and with doubled quotes made single.
        public var value: String
        /// The field as written, quotes included.
        public var range: NSRange
        public var isQuoted: Bool
    }

    public struct Row: Sendable, Equatable {
        public var fields: [Field]
        /// The row without its line ending.
        public var range: NSRange
        /// Problems in the row, with ranges in the text. Their messages don't name the line.
        public var problems: [Diagnostic]
        /// Where the next row starts: past this row's line ending, or the end of what was read.
        public var next: Int
        /// A row with nothing on it, such as an empty line.
        public var isBlank: Bool { range.length == 0 }
    }

    public let separator: Character
    let separatorUnit: UInt16

    /// Reads fields split by `separator`, or by a comma when `separator` isn't usable (`isUsableSeparator`).
    public init(separator: Character) {
        let usable: Character = Self.isUsableSeparator(separator) ? separator : ","
        self.separator = usable
        separatorUnit = usable.utf16.first ?? 0x2C
    }

    /// Finds rows in a file's bytes by the same rules, for the record list.
    public var rowScanner: (any RowScanner)? { CSVRowScanner(separator: separator) }

    /// Whether `separator` can split fields: one UTF-16 unit that isn't a quote or a line break.
    public static func isUsableSeparator(_ separator: Character) -> Bool {
        let units = separator.utf16
        guard units.count == 1, let unit = units.first else { return false }
        return unit != quote && unit != lf && unit != cr
    }

    // MARK: Reading

    /// Every row in `text`. A line break at the very end doesn't start another row.
    public func rows(in text: String) -> [Row] {
        let units = Array(text.utf16)
        var rows: [Row] = []
        var start = 0
        while start < units.count {
            let row = readRow(units, from: start, end: units.count)
            rows.append(row)
            start = row.next
        }
        return rows
    }

    /// The first row of `text`, or a row of one empty field for empty text.
    public func firstRow(in text: String) -> Row {
        let units = Array(text.utf16)
        return readRow(units, from: 0, end: units.count)
    }

    /// Reads the row starting at `start`, looking no further than `end`.
    func readRow(_ u: [UInt16], from start: Int, end: Int) -> Row {
        var fields: [Field] = []
        var problems: [Diagnostic] = []
        var i = start
        while true {
            if i < end, u[i] == Self.quote {
                let open = i
                var value: [UInt16] = []
                var j = i + 1
                var breaks = 0
                var closed = false
                while j < end, j - open <= Self.quotedLengthLimit {
                    let unit = u[j]
                    if unit == Self.quote {
                        if j + 1 < end, u[j + 1] == Self.quote {
                            value.append(Self.quote)
                            j += 2
                            continue
                        }
                        closed = true
                        j += 1
                        break
                    }
                    if unit == Self.lf || unit == Self.cr {
                        breaks += 1
                        if breaks > Self.quotedLineLimit { break }
                        if unit == Self.cr, j + 1 < end, u[j + 1] == Self.lf {
                            value.append(Self.cr)
                            value.append(Self.lf)
                            j += 2
                            continue
                        }
                    }
                    value.append(unit)
                    j += 1
                }
                guard closed else {
                    problems.append(Diagnostic(range: NSRange(location: open, length: 1), message: Self.unclosedQuote))
                    let lineEnd = Self.lineBreak(in: u, after: open, end: end)
                    fields.append(Field(value: String(decoding: u[(open + 1)..<lineEnd], as: UTF16.self),
                                        range: NSRange(location: open, length: lineEnd - open), isQuoted: true))
                    return Row(fields: fields, range: NSRange(location: start, length: lineEnd - start),
                               problems: problems, next: Self.pastLineBreak(in: u, at: lineEnd, end: end))
                }
                var k = j
                while k < end, u[k] != separatorUnit, u[k] != Self.lf, u[k] != Self.cr { k += 1 }
                if k > j {
                    problems.append(Diagnostic(range: NSRange(location: j, length: k - j), severity: .warning,
                                               message: Self.textAfterQuote))
                    value.append(contentsOf: u[j..<k])
                }
                fields.append(Field(value: String(decoding: value, as: UTF16.self),
                                    range: NSRange(location: open, length: k - open), isQuoted: true))
                i = k
            } else {
                var k = i
                var stray: Int?
                while k < end, u[k] != separatorUnit, u[k] != Self.lf, u[k] != Self.cr {
                    if u[k] == Self.quote, stray == nil { stray = k }
                    k += 1
                }
                if let stray {
                    problems.append(Diagnostic(range: NSRange(location: stray, length: 1), severity: .warning,
                                               message: Self.strayQuote))
                }
                fields.append(Field(value: String(decoding: u[i..<k], as: UTF16.self),
                                    range: NSRange(location: i, length: k - i), isQuoted: false))
                i = k
            }
            if i < end, u[i] == separatorUnit {
                i += 1
                continue
            }
            return Row(fields: fields, range: NSRange(location: start, length: i - start), problems: problems,
                       next: Self.pastLineBreak(in: u, at: i, end: end))
        }
    }

    /// Where the row after the one starting at `start` starts, by the same rules as `readRow`, without reading values.
    /// `unclosed` is set for a quote that's never closed, whose row then depends on text after where it ends, and
    /// `unclosedReachedEnd` when looking for its closing quote reached `end`.
    func nextRowStart(_ u: [UInt16], from start: Int, end: Int, unclosed: inout Bool, unclosedReachedEnd: inout Bool) -> Int {
        var i = start
        while true {
            if i < end, u[i] == Self.quote {
                let open = i
                var j = i + 1
                var breaks = 0
                var closed = false
                while j < end, j - open <= Self.quotedLengthLimit {
                    let unit = u[j]
                    if unit == Self.quote {
                        if j + 1 < end, u[j + 1] == Self.quote {
                            j += 2
                            continue
                        }
                        closed = true
                        j += 1
                        break
                    }
                    if unit == Self.lf || unit == Self.cr {
                        breaks += 1
                        if breaks > Self.quotedLineLimit { break }
                        if unit == Self.cr, j + 1 < end, u[j + 1] == Self.lf {
                            j += 2
                            continue
                        }
                    }
                    j += 1
                }
                guard closed else {
                    unclosed = true
                    if j >= end { unclosedReachedEnd = true }
                    return Self.pastLineBreak(in: u, at: Self.lineBreak(in: u, after: open, end: end), end: end)
                }
                i = j
            }
            while i < end, u[i] != separatorUnit, u[i] != Self.lf, u[i] != Self.cr { i += 1 }
            if i < end, u[i] == separatorUnit {
                i += 1
                continue
            }
            return Self.pastLineBreak(in: u, at: i, end: end)
        }
    }

    public func recordStarts(in text: NSString, range: NSRange, limit: Int) -> [Int] {
        scanRecordStarts(in: text, range: range, limit: limit).starts
    }

    /// Copies only as much of `range` as it reads: a small `limit` reads a little, starting with `firstChunk` units
    /// and doubling. A row is only taken from a copy when reading it never needed text past the copy's end.
    public func scanRecordStarts(in text: NSString, range: NSRange, limit: Int) -> RecordScan {
        guard limit > 0 else { return RecordScan(starts: [], readsPastEnds: false) }
        var units: [UInt16] = []
        func copy(upTo count: Int) {
            let old = units.count
            units.append(contentsOf: repeatElement(0, count: count - old))
            units.withUnsafeMutableBufferPointer { buffer in
                if let base = buffer.baseAddress {
                    text.getCharacters(base + old, range: NSRange(location: range.location + old, length: count - old))
                }
            }
        }
        copy(upTo: limit == .max ? range.length : min(range.length, Self.firstChunk))
        var starts: [Int] = []
        var readsPast = false
        var i = 0
        repeat {
            starts.append(range.location + i)
            if starts.count >= limit { break }
            while true {
                var unclosed = false, unclosedReachedEnd = false
                let next = nextRowStart(units, from: i, end: units.count, unclosed: &unclosed,
                                        unclosedReachedEnd: &unclosedReachedEnd)
                if units.count < range.length, next >= units.count || unclosedReachedEnd {
                    copy(upTo: min(range.length, units.count * 2))
                    continue
                }
                readsPast = readsPast || unclosed
                i = next
                break
            }
        } while i < range.length
        return RecordScan(starts: starts, readsPastEnds: readsPast)
    }

    /// How many UTF-16 units a scan for a limited number of row starts copies first.
    static let firstChunk = 4096

    /// The first line break after `index`, or `end`.
    static func lineBreak(in u: [UInt16], after index: Int, end: Int) -> Int {
        var i = index + 1
        while i < end, u[i] != lf, u[i] != cr { i += 1 }
        return i
    }

    /// Past the line break at `index`, which may be `\r\n`, or `index` itself at `end`.
    static func pastLineBreak(in u: [UInt16], at index: Int, end: Int) -> Int {
        guard index < end else { return index }
        return u[index] == cr && index + 1 < end && u[index + 1] == lf ? index + 2 : index + 1
    }

    // MARK: Writing

    /// A value as written in a row: in quotes, with any quote inside doubled, when it holds the separator, a quote or
    /// a line break, or starts or ends with a space or a tab.
    public func written(_ value: String) -> String {
        let units = value.utf16
        let needsQuotes = units.contains { $0 == separatorUnit || $0 == Self.quote || $0 == Self.lf || $0 == Self.cr }
            || units.first == 0x20 || units.first == 0x09 || units.last == 0x20 || units.last == 0x09
        guard needsQuotes else { return value }
        return "\"" + value.replacingOccurrences(of: "\"", with: "\"\"", options: .literal) + "\""
    }

    /// A row from its values. A field of `original` with the same value, UTF-16 unit for UTF-16 unit, keeps its text as
    /// written there. A row of one empty field is written `""`, so it doesn't become a blank line.
    public func line(values: [String], original: String?) -> String {
        Self.joined(fields(values: values, original: original), separator: separator)
    }

    /// The fields of a row from its values, as `line(values:original:)` writes them.
    func fields(values: [String], original: String?) -> [String] {
        let originalText = original.map { $0 as NSString }
        let fields = original.map { firstRow(in: $0).fields } ?? []
        return values.enumerated().map { index, value in
            // Not String's ==, which calls canonically equivalent text, such as "é" written two ways, the same.
            if index < fields.count, fields[index].value.utf16.elementsEqual(value.utf16), let originalText {
                return originalText.substring(with: fields[index].range)
            }
            return written(value)
        }
    }

    /// Fields joined into a row; a row of one empty field is written `""`.
    static func joined(_ fields: [String], separator: Character) -> String {
        if fields.count == 1, fields[0].isEmpty { return "\"\"" }
        return fields.joined(separator: String(separator))
    }

    /// Whether `field`, as written in a row, reads back as one field: false for a quoted field past
    /// `quotedLineLimit` line breaks or `quotedLengthLimit` UTF-16 units, which would read as never closed.
    func fitsInOneField(_ field: String) -> Bool {
        guard field.utf16.first == Self.quote else { return true }
        return !firstRow(in: field).problems.contains { $0.severity == .error }
    }

    // MARK: Guessing

    /// The separator a CSV file's first row suggests: a semicolon or a pipe when the row has one of those and no comma
    /// outside quotes, whichever it has more of, a semicolon when equal. Nil means a comma.
    /// A quote opens a quoted section only at the start of the text or right after a comma, semicolon or pipe.
    public static func guessSeparator(in text: String) -> Character? {
        var commas = 0, semicolons = 0, pipes = 0
        let units = Array(text.utf16.prefix(65_536))
        var inQuotes = false
        var atFieldStart = true
        var i = 0
        while i < units.count {
            let unit = units[i]
            i += 1
            if inQuotes {
                if unit == quote {
                    if i < units.count, units[i] == quote { i += 1 } else { inQuotes = false }
                }
                continue
            }
            if unit == quote, atFieldStart {
                inQuotes = true
                atFieldStart = false
                continue
            }
            if unit == lf || unit == cr { break }
            atFieldStart = true
            switch unit {
            case 0x2C: commas += 1
            case 0x3B: semicolons += 1
            case 0x7C: pipes += 1
            default: atFieldStart = false
            }
        }
        guard commas == 0, semicolons + pipes > 0 else { return nil }
        return pipes > semicolons ? "|" : ";"
    }
}
