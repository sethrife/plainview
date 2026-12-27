import Foundation

/// Finds where rows end in a file's bytes, for formats whose rows can hold line breaks, such as CSV with quoted
/// fields. Rows are restarting points: scanning always starts at a row's start, so a scanner keeps no state.
public protocol RowScanner: Sendable {
    /// Scans rows starting at `start`, which is a row's start, while rows start before `stop`, reading as far into
    /// `bytes` (the whole file) as each row needs, past `stop` if a row goes on. Rows are numbered from 0 at `start`
    /// in the result's spans.
    func scanRows(in bytes: UnsafeRawBufferPointer, from start: Int, until stop: Int) -> RowScan
}

/// What a scan found.
public struct RowScan: Sendable, Equatable {
    /// The start of each row after the first, in order: the offset just past the line break that ended the row before.
    /// A line break at the very end of the file gives a start equal to the file's size, as `LineList` keeps for
    /// JSONL.
    public var starts: [UInt32] = []
    /// The kinds of line break that ended rows.
    public var endings: LineEndings = []
    /// Rows, numbered from 0 at the scan's start, that hold line breaks, and how many.
    public var spans: [RowSpan] = []
    /// Where the scan stopped: the last start found, or the file's size when the last row ran to the end of the file.
    public var end: Int

    public init(end: Int) { self.end = end }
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

/// File lines in text as the record list counts them: lines end at `\n`, `\r\n` or a lone `\r`.
public enum LineBreakCount {
    public static func `in`(_ text: String) -> Int { before(text.utf16.count, in: text) }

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
