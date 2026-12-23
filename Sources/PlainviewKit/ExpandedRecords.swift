import Foundation

/// Records shown expanded in the editor, such as JSONL lines shown as indented JSON.
/// Works out the file text, where every record is one line again. Ranges are UTF-16 offsets in the editor text.
public struct ExpandedRecords: Sendable, Equatable {
    public static let limit = 10

    public struct Record: Sendable, Equatable {
        /// The expanded text, without a line ending.
        public internal(set) var range: NSRange
        /// The line before it was expanded, without its line ending.
        public let original: String
        /// Whether the expanded text was edited.
        public internal(set) var isChanged: Bool
    }

    /// Sorted by location. They never touch or overlap.
    public private(set) var records: [Record] = []

    public init() {}

    public var isEmpty: Bool { records.isEmpty }
    public var isFull: Bool { records.count >= Self.limit }

    /// The record whose text contains `offset`, counting the offset just past its end.
    public func record(containing offset: Int) -> Record? {
        records.first { $0.range.location <= offset && offset <= NSMaxRange($0.range) }
    }

    /// Adds a record for text that was just put in place of `original`.
    /// False when the limit is reached or another record is there.
    @discardableResult
    public mutating func add(range: NSRange, original: String) -> Bool {
        guard !isFull, record(containing: range.location) == nil, record(containing: NSMaxRange(range)) == nil
        else { return false }
        records.append(Record(range: range, original: original, isChanged: false))
        records.sort { $0.range.location < $1.range.location }
        return true
    }

    public mutating func remove(at location: Int) {
        records.removeAll { $0.range.location == location }
    }

    /// Follows an edit. `editedRange` is in the new text; `delta` is the change in length.
    public mutating func applyEdit(editedRange: NSRange, delta: Int) {
        let start = editedRange.location
        let oldEnd = NSMaxRange(editedRange) - delta
        var moved: [Record] = []
        for var record in records {
            let recordStart = record.range.location
            let recordEnd = NSMaxRange(record.range)
            if oldEnd <= recordStart {
                record.range.location += delta
            } else if start >= recordEnd {
                // Entirely after the record.
            } else if start >= recordStart && oldEnd <= recordEnd {
                record.range.length += delta
                record.isChanged = true
            } else {
                let newStart = min(recordStart, start)
                let newEnd = oldEnd <= recordEnd ? recordEnd + delta : NSMaxRange(editedRange)
                record.range = NSRange(location: newStart, length: newEnd - newStart)
                record.isChanged = true
            }
            if let last = moved.last, NSMaxRange(last.range) >= record.range.location {
                let end = max(NSMaxRange(last.range), NSMaxRange(record.range))
                moved[moved.count - 1].range = NSRange(location: last.range.location, length: end - last.range.location)
                moved[moved.count - 1].isChanged = true
            } else {
                moved.append(record)
            }
        }
        records = moved.filter { $0.range.length > 0 }
    }

    /// The zero-based file line of an editor line, and whether it is the first line of its record.
    /// Lines outside records count as first lines. `lines` must match the editor text.
    public func fileLine(ofEditorLine line: Int, lines: LineIndex) -> (line: Int, isFirst: Bool) {
        var removed = 0
        for record in records {
            let first = lines.line(at: record.range.location)
            let last = lines.line(at: NSMaxRange(record.range))
            if line < first { break }
            if line <= last { return (first - removed, line == first) }
            removed += last - first
        }
        return (line - removed, true)
    }

    /// The text to save. An unchanged record gives back its original line, a valid one is collapsed,
    /// and an invalid one has its lines joined, so nothing typed is lost.
    public func fileText(of text: String, collapse: (String) throws -> String) -> FileText {
        let string = text as NSString
        var output = ""
        var pieces: [FileText.Piece] = []
        var cursor = 0
        var length = 0
        for record in records {
            let before = string.substring(with: NSRange(location: cursor, length: record.range.location - cursor))
            output += before
            length += before.utf16.count
            let body = string.substring(with: record.range)
            let line = record.isChanged ? ((try? collapse(body)) ?? Self.joined(body)) : record.original
            pieces.append(FileText.Piece(editor: record.range, file: NSRange(location: length, length: line.utf16.count)))
            output += line
            length += line.utf16.count
            cursor = NSMaxRange(record.range)
        }
        output += string.substring(from: cursor)
        return FileText(text: output, pieces: pieces)
    }

    /// The lines of `text`, trimmed, without empty ones, joined with single spaces.
    public static func joined(_ text: String) -> String {
        text.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }
}

/// The file text worked out from the editor text, and where each record is in both.
public struct FileText: Sendable, Equatable {
    public struct Piece: Sendable, Equatable {
        public let editor: NSRange
        public let file: NSRange
    }

    public let text: String
    public let pieces: [Piece]

    /// Where a file offset is in the editor text. Offsets inside a record go to its start.
    public func editorOffset(ofFileOffset offset: Int) -> Int {
        var shift = 0
        for piece in pieces {
            if offset < piece.file.location { break }
            if offset < NSMaxRange(piece.file) { return piece.editor.location }
            shift = NSMaxRange(piece.editor) - NSMaxRange(piece.file)
        }
        return offset + shift
    }

    /// Where an editor offset is in the file text. Offsets inside a record go to its start.
    public func fileOffset(ofEditorOffset offset: Int) -> Int {
        var shift = 0
        for piece in pieces {
            if offset < piece.editor.location { break }
            if offset < NSMaxRange(piece.editor) { return piece.file.location }
            shift = NSMaxRange(piece.file) - NSMaxRange(piece.editor)
        }
        return offset + shift
    }

    /// Moves problems found in the file text to the editor text. Problems inside a record are left out,
    /// because they are found again by checking the record's own text.
    public func editorDiagnostics(_ problems: [Diagnostic]) -> [Diagnostic] {
        problems.compactMap { problem in
            if pieces.contains(where: { NSLocationInRange(problem.range.location, $0.file) }) { return nil }
            let range = NSRange(location: editorOffset(ofFileOffset: problem.range.location), length: problem.range.length)
            return Diagnostic(range: range, severity: problem.severity, message: problem.message)
        }
    }
}
