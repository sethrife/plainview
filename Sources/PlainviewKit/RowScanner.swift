import Foundation

/// Finds where rows end in a file's bytes, for formats whose rows can hold line breaks, such as CSV with quoted
/// fields. Rows are restarting points: scanning always starts at a row's start, so a scanner keeps no state.
/// Scanners are equal when they find the same rows, such as CSV scanners with the same separator.
///
/// Saving trusts a scanner to read rows alike wherever they are: a row that reads on its own as one row, without
/// `RowScan.readsPastEnds`, reads as that row followed by a line break anywhere a row starts, and so does a row of a
/// scan without it. Where that may not hold, saves say to scan the new file again (`LineFileWriter.Output.needsRescan`).
public protocol RowScanner: Sendable, Equatable {
    /// Scans rows starting at `start`, which is a row's start, while rows start before `stop`, reading as far into
    /// `bytes` (the whole file) as each row needs, past `stop` if a row goes on. The result's `start` is `start`, and
    /// its spans number rows from 0 there.
    func scanRows(in bytes: UnsafeRawBufferPointer, from start: Int, until stop: Int) -> RowScan
}

extension RowScanner {
    /// Whether `other` is a scanner of the same kind that finds the same rows.
    func isEqual(to other: any RowScanner) -> Bool { (other as? Self) == self }
}

/// What a scan found.
public struct RowScan: Sendable, Equatable {
    /// Where the scan started: the start of its row 0, which `LineList.add(_:)` checks is the last row it has found.
    public let start: Int
    /// The start of each row after the first, in order: the offset just past the line break that ended the row before.
    /// A line break at the very end of the file gives a start equal to the file's size, as `LineList` keeps for
    /// JSONL.
    public var starts: [UInt32] = []
    /// The kinds of line break that ended rows.
    public var endings: LineEndings = []
    /// Rows, numbered from 0 at the scan's start, that hold line breaks, and how many: one or more, sorted by row.
    public var spans: [RowSpan] = []
    /// Where the scan stopped: the last start found, or the file's size when the last row ran to the end of the file.
    public var end: Int
    /// Whether where some row found ends depends on bytes after it, such as a row with a CSV quote never closed,
    /// which a quote written after it could close: rows copied from such a file elsewhere may not read the same.
    public var readsPastEnds = false

    /// An empty scan from `start`, which has got no further.
    public init(start: Int) {
        self.start = start
        end = start
    }
}

extension RowScanner {
    /// The line breaks inside `bytes` read on their own as a row, or nil when they don't read as exactly one row
    /// whose end depends on nothing after it: more than one row, a line break that ends the row, or a quote never
    /// closed. Written with an ending of its own wherever a row starts, such a row reads the same.
    func lineBreaks(inOneRow bytes: UnsafeRawBufferPointer) -> Int? {
        let scan = scanRows(in: bytes, from: 0, until: bytes.count)
        guard scan.starts.isEmpty, !scan.readsPastEnds else { return nil }
        return scan.spans.first?.extraLines ?? 0
    }
}

/// A row that spans more than one file line.
public struct RowSpan: Sendable, Equatable, Hashable {
    public var row: Int
    /// The line breaks inside the row.
    public var extraLines: Int

    public init(row: Int, extraLines: Int) {
        self.row = row
        self.extraLines = extraLines
    }
}

/// Rows that span more than one file line, sorted by row, kept in 8 bytes each: the row, and the line breaks inside
/// it and the rows before it in the list, both in 4 bytes, as a file under 4 GB has fewer rows and line breaks than
/// that. A collection of `RowSpan`, so a list's spans are read without copying them.
public struct RowSpans: Sendable, Equatable, RandomAccessCollection, ExpressibleByArrayLiteral,
                        CustomStringConvertible {
    /// The rows, sorted.
    private var rows: ContiguousArray<UInt32> = []
    /// `lineBreaks[i]`: the line breaks inside the spans up to and including `i`.
    private var lineBreaks: ContiguousArray<UInt32> = []

    public init() {}

    public init(arrayLiteral spans: RowSpan...) {
        for span in spans { append(span) }
    }

    public init(_ spans: some Sequence<RowSpan>) {
        for span in spans { append(span) }
    }

    public var startIndex: Int { 0 }
    public var endIndex: Int { rows.count }

    public subscript(index: Int) -> RowSpan {
        RowSpan(row: Int(rows[index]), extraLines: Int(lineBreaks[index]) - lineBreaks(before: index))
    }

    public var description: String { Array(self).description }

    /// Adds a span after the others: its row must come after theirs, and it must hold a line break.
    public mutating func append(_ span: RowSpan) {
        precondition(rows.last.map { Int($0) < span.row } ?? (span.row >= 0), "Spans must be sorted by row.")
        precondition(span.extraLines > 0, "A span holds a line break.")
        let total = lineBreaks(before: rows.count) + span.extraLines
        guard let row = UInt32(exactly: span.row), let total = UInt32(exactly: total) else {
            preconditionFailure("Spans must fit in 4 bytes.")
        }
        rows.append(row)
        lineBreaks.append(total)
    }

    public mutating func reserveCapacity(_ count: Int) {
        rows.reserveCapacity(count)
        lineBreaks.reserveCapacity(count)
    }

    /// The line breaks inside the spans before `index`.
    public func lineBreaks(before index: Int) -> Int {
        index == 0 ? 0 : Int(lineBreaks[index - 1])
    }

    /// The index of the first span whose row is `row` or later: the number of spans before `row`.
    public func firstIndex(atOrAfterRow row: Int) -> Int {
        var low = 0, high = rows.count
        while low < high {
            let mid = (low + high) / 2
            if Int(rows[mid]) < row { low = mid + 1 } else { high = mid }
        }
        return low
    }

    /// The number of spans that start at or before file line `line`, counting file lines from 0 in a list whose
    /// rows other than these hold one line each.
    func count(startingAtOrBeforeFileLine line: Int) -> Int {
        var low = 0, high = rows.count
        while low < high {
            let mid = (low + high) / 2
            if Int(rows[mid]) + lineBreaks(before: mid) <= line { low = mid + 1 } else { high = mid }
        }
        return low
    }

    /// The spans of rows in `range`, without copying them.
    public func spans(inRows range: Range<Int>) -> Slice<RowSpans> {
        self[firstIndex(atOrAfterRow: range.lowerBound)..<firstIndex(atOrAfterRow: range.upperBound)]
    }
}

/// File lines in text as the record list counts them: lines end at `\n`, `\r\n` or a lone `\r`.
public enum LineBreakCount {
    public static func `in`(_ text: String) -> Int { before(text.utf16.count, in: text) }

    /// Line breaks in UTF-8 bytes, counted as in text.
    public static func `in`(_ bytes: UnsafeRawBufferPointer) -> Int {
        var count = 0
        var previousWasCR = false
        for byte in bytes {
            if byte == 0x0D { count += 1 } else if byte == 0x0A, !previousWasCR { count += 1 }
            previousWasCR = byte == 0x0D
        }
        return count
    }

    /// Line breaks that end before UTF-16 offset `offset`: a `\r\n` counts once, at its `\r`.
    public static func before(_ offset: Int, in text: String) -> Int {
        var count = 0
        var previousWasCR = false
        for (index, unit) in text.utf16.enumerated() {
            if index >= offset { break }
            if unit == 0x0D { count += 1 }
            else if unit == 0x0A, !previousWasCR { count += 1 }
            previousWasCR = unit == 0x0D
        }
        return count
    }
}
