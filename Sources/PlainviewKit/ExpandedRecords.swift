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
        /// Whether the expanded text was edited. Text typed back to `expanded` isn't a change: ask
        /// `isChanged(_:in:)`.
        public internal(set) var isChanged: Bool
        /// The text put in place of `original`, if known. Nil once the record took in other text, as by joining another.
        public internal(set) var expanded: String?
        /// What the record was expanded with, such as CSV's header labels, used again to collapse it.
        public internal(set) var context: RecordContext
    }

    /// Sorted by location. They never touch or overlap.
    public private(set) var records: [Record] = []

    /// Whether an edit touching a record's first or last character, such as typing right after it, changes the record
    /// (`RecordExpander.editsAtEdgesJoin`). Off, such an edit is outside the record.
    public var joinsEditsAtEdges = false

    public init() {}

    public var isEmpty: Bool { records.isEmpty }
    public var isFull: Bool { records.count >= Self.limit }

    /// The record whose text contains `offset`, counting the offset just past its end.
    public func record(containing offset: Int) -> Record? {
        records.first { $0.range.location <= offset && offset <= NSMaxRange($0.range) }
    }

    /// The first record whose text touches or overlaps `range`.
    public func record(touching range: NSRange) -> Record? {
        records.first { $0.range.location <= NSMaxRange(range) && range.location <= NSMaxRange($0.range) }
    }

    /// Adds a record for text that was just put in place of `original`.
    /// False when the limit is reached or the range touches or overlaps another record.
    @discardableResult
    public mutating func add(range: NSRange, original: String, expanded: String? = nil, context: RecordContext = .none) -> Bool {
        guard !isFull, record(touching: range) == nil else { return false }
        records.append(Record(range: range, original: original, isChanged: false, expanded: expanded, context: context))
        records.sort { $0.range.location < $1.range.location }
        return true
    }

    public mutating func remove(at location: Int) {
        records.removeAll { $0.range.location == location }
    }

    /// Follows an edit. `editedRange` is in the new text, `delta` is the change in length, and `text` is the new text.
    ///
    /// An edit before a record moves it, and one after it leaves it alone. An edit inside a record changes it.
    /// An edit covering a whole record removes the record and keeps the new text as typed.
    /// An edit across a record's start or end changes the record, which then runs from the start of the line
    /// where its text now begins to the end of the line where it now ends, and never takes in a line break
    /// that the edit put before or after it. With `joinsEditsAtEdges`, an edit that only touches a record's start or
    /// end, such as typing right after it or deleting up to it, counts as crossing it; otherwise it is outside.
    ///
    /// What this guarantees: a line break that separates file lines, including one an edit puts next to a record,
    /// is never inside a record. `fileLine(ofEditorLine:lines:savedLineBreaks:)` relies on this, and so does saving:
    /// collapsing a record removes its line breaks, which must never be the ones between file lines.
    public mutating func applyEdit(editedRange: NSRange, delta: Int, in text: NSString) {
        let start = editedRange.location
        let editEnd = NSMaxRange(editedRange)
        let oldEnd = editEnd - delta
        var moved: [Record] = []
        for var record in records {
            let recordStart = record.range.location
            let recordEnd = NSMaxRange(record.range)
            if oldEnd < recordStart || (oldEnd == recordStart && !joinsEditsAtEdges) {
                record.range.location += delta
            } else if start > recordEnd || (start == recordEnd && !joinsEditsAtEdges) {
                // Entirely after the record.
            } else if start <= recordStart && oldEnd >= recordEnd {
                // Covers the whole record.
                continue
            } else if start > recordStart && oldEnd < recordEnd || (start >= recordStart && oldEnd <= recordEnd
                                                                       && !joinsEditsAtEdges) {
                record.range.length += delta
                record.isChanged = true
            } else if start <= recordStart {
                // Crosses the start: begin at the line where the record's text now begins, and never before
                // the end of the last line break in the inserted text, such as a typed "\r" before the record's "\n".
                let newStart = max(lineStart(of: editEnd, in: text), endOfLastLineBreak(in: NSRange(location: start, length: editEnd - start), of: text))
                record.range = NSRange(location: newStart, length: recordEnd + delta - newStart)
                record.isChanged = true
            } else {
                // Crosses the end: stop before the first line break in the inserted text, or at the end of the line.
                let newEnd = contentsEnd(of: start, in: text)
                record.range = NSRange(location: recordStart, length: newEnd - recordStart)
                record.isChanged = true
            }
            guard record.range.length > 0 else { continue }
            if let last = moved.last, NSMaxRange(last.range) >= record.range.location {
                let end = max(NSMaxRange(last.range), NSMaxRange(record.range))
                moved[moved.count - 1].range = NSRange(location: last.range.location, length: end - last.range.location)
                moved[moved.count - 1].isChanged = true
                moved[moved.count - 1].expanded = nil
            } else {
                moved.append(record)
            }
        }
        records = moved
    }

    /// After an edit, takes into each record the lines right after it that continue it, such as a CSV value's next
    /// line typed indented to the value column, and marks it changed. The first of those lines must meet the edit, and
    /// every character on each of them outside the edit must be a space, so lines that were already there, such as
    /// rows that start with spaces, stay out even when edited. Each line taken in starts with at least
    /// `indent(record)` spaces (none when nil or zero) and holds no other record's start; the first line that fails
    /// any of this, even an empty one, ends them. The record then ends where the last one's contents end, so it
    /// still never holds the line break after it. `editedRange` is in the new text, `text`.
    public mutating func takeInContinuationLines(after editedRange: NSRange, in text: NSString,
                                                 indent: (Record) -> Int?) {
        let editStart = editedRange.location
        let editEnd = NSMaxRange(editedRange)
        for index in records.indices {
            let record = records[index]
            let end = NSMaxRange(record.range)
            if end > editEnd { break }
            let nextStart = index + 1 < records.count ? records[index + 1].range.location : Int.max
            var lineEnd = 0, contentsEnd = 0
            text.getLineStart(nil, end: &lineEnd, contentsEnd: &contentsEnd, for: NSRange(location: end, length: 0))
            // Only a record that ends where its line's contents end, with a line after it that meets the edit.
            guard contentsEnd == end, lineEnd > end, lineEnd <= editEnd else { continue }
            text.getLineStart(nil, end: nil, contentsEnd: &contentsEnd, for: NSRange(location: lineEnd, length: 0))
            guard contentsEnd >= editStart, nextStart > contentsEnd, let width = indent(record), width > 0 else { continue }
            var newEnd = end
            var lineStart = lineEnd
            while true {
                text.getLineStart(nil, end: &lineEnd, contentsEnd: &contentsEnd, for: NSRange(location: lineStart, length: 0))
                guard nextStart > contentsEnd, Self.startsWithSpaces(width, at: lineStart, before: contentsEnd, in: text),
                      Self.onlySpaces(in: NSRange(location: lineStart, length: contentsEnd - lineStart), outside: editedRange,
                                      in: text)
                else { break }
                newEnd = contentsEnd
                guard lineEnd > contentsEnd else { break }
                lineStart = lineEnd
            }
            guard newEnd > end else { continue }
            records[index].range.length = newEnd - record.range.location
            records[index].isChanged = true
        }
    }

    /// Whether every character in `range` outside `edit` is a space.
    private static func onlySpaces(in range: NSRange, outside edit: NSRange, in text: NSString) -> Bool {
        for index in range.location..<NSMaxRange(range) where !NSLocationInRange(index, edit) {
            if text.character(at: index) != 0x20 { return false }
        }
        return true
    }

    /// Whether the text at `offset` starts with `count` spaces, all before `limit`.
    private static func startsWithSpaces(_ count: Int, at offset: Int, before limit: Int, in text: NSString) -> Bool {
        guard offset + count <= limit else { return false }
        for index in offset..<(offset + count) where text.character(at: index) != 0x20 { return false }
        return true
    }

    /// Whether a record in `text` is a change: it was edited, and isn't its expanded text again.
    public func isChanged(_ record: Record, in text: NSString) -> Bool {
        guard record.isChanged else { return false }
        guard let expanded = record.expanded, (expanded as NSString).length == record.range.length else { return true }
        // Compared as UTF-16: String's == calls canonically equivalent text, such as "é" written two ways, the same.
        return !text.substring(with: record.range).utf16.elementsEqual(expanded.utf16)
    }

    /// The start of the line containing `offset`. Line breaks are the ones `NSString` and `LineIndex` use.
    private func lineStart(of offset: Int, in text: NSString) -> Int {
        var lineStart = 0
        text.getLineStart(&lineStart, end: nil, contentsEnd: nil, for: NSRange(location: offset, length: 0))
        return lineStart
    }

    /// Just after the last line break in `range`, or 0 if there is none.
    private func endOfLastLineBreak(in range: NSRange, of text: NSString) -> Int {
        var index = NSMaxRange(range)
        while index > range.location {
            switch text.character(at: index - 1) {
            case 0x0A, 0x0D, 0x85, 0x2028, 0x2029: return index
            default: index -= 1
            }
        }
        return 0
    }

    /// The end of the contents, before the line break, of the line containing `offset`.
    private func contentsEnd(of offset: Int, in text: NSString) -> Int {
        var contentsEnd = 0
        text.getLineStart(nil, end: nil, contentsEnd: &contentsEnd, for: NSRange(location: offset, length: 0))
        return contentsEnd
    }

    /// The zero-based file line of an editor line, and whether it is the first line of its record.
    /// Lines outside records count as first lines. `lines` must match the editor text. `savedLineBreaks` says how many
    /// line breaks a record keeps when saved, such as a CSV row with a line break in a quoted field; JSONL records keep none.
    /// Relies on every record being whole lines; see `applyEdit(editedRange:delta:in:)`.
    public func fileLine(ofEditorLine line: Int, lines: LineIndex,
                         savedLineBreaks: (Record) -> Int = { _ in 0 }) -> (line: Int, isFirst: Bool) {
        var removed = 0
        for record in records {
            let first = lines.line(at: record.range.location)
            let last = lines.line(at: NSMaxRange(record.range))
            if line < first { break }
            if line <= last { return (first - removed, line == first) }
            removed += last - first - savedLineBreaks(record)
        }
        return (line - removed, true)
    }

    /// The text to save. An unchanged record gives back its original line, a valid one is collapsed with its context,
    /// and an invalid one has its lines joined, so nothing typed is lost.
    public func fileText(of text: String, collapse: (String, RecordContext) throws -> String) -> FileText {
        guard !records.isEmpty else { return FileText(text: text, pieces: []) }
        let (output, pieces) = build(text as NSString, upTo: nil, collapse: collapse)
        return FileText(text: output as String, pieces: pieces)
    }

    public func fileText(of text: String, collapse: (String) throws -> String) -> FileText {
        fileText(of: text) { body, _ in try collapse(body) }
    }

    /// The first `length` UTF-16 units of the file text, or all of it if shorter, without splitting a character.
    /// Only collapses the records it needs, so it stays fast however long the text is.
    public func filePrefix(of text: String, length: Int, collapse: (String, RecordContext) throws -> String) -> String {
        let string = text as NSString
        let output = records.first.map { $0.range.location < length } == true
            ? build(string, upTo: length, collapse: collapse).text : string
        guard output.length > length else { return output as String }
        let cut = output.rangeOfComposedCharacterSequence(at: length).location
        return output.substring(to: cut)
    }

    public func filePrefix(of text: String, length: Int, collapse: (String) throws -> String) -> String {
        filePrefix(of: text, length: length) { body, _ in try collapse(body) }
    }

    /// Builds the file text, stopping once it is at least `limit` long. Appending to an `NSMutableString` keeps
    /// the text in UTF-16, which is much faster than appending to a `String` when the text isn't ASCII.
    private func build(_ string: NSString, upTo limit: Int?,
                       collapse: (String, RecordContext) throws -> String) -> (text: NSMutableString, pieces: [FileText.Piece]) {
        let output = NSMutableString(capacity: string.length)
        var pieces: [FileText.Piece] = []
        var cursor = 0
        for record in records {
            if let limit, output.length >= limit { return (output, pieces) }
            output.append(string.substring(with: NSRange(location: cursor, length: record.range.location - cursor)))
            let body = string.substring(with: record.range)
            let line = Self.savedLine(text: body, original: record.original, isChanged: isChanged(record, in: string)) {
                try collapse($0, record.context)
            }
            pieces.append(FileText.Piece(editor: record.range, file: NSRange(location: output.length, length: line.utf16.count)))
            output.append(line)
            cursor = NSMaxRange(record.range)
        }
        let rest = string.length - cursor
        // A little past the limit, so the caller can cut it without splitting a character.
        let wanted = limit.map { min(rest, max(0, $0 - output.length) + 16) } ?? rest
        output.append(string.substring(with: NSRange(location: cursor, length: wanted)))
        return (output, pieces)
    }

    /// The line an expanded record is saved as: its original line if unchanged; otherwise `collapse(text)`,
    /// or its lines joined with single spaces if that throws, so nothing typed is lost.
    public static func savedLine(text: String, original: String, isChanged: Bool,
                                 collapse: (String) throws -> String) -> String {
        guard isChanged else { return original }
        return (try? collapse(text)) ?? joined(text)
    }

    /// The lines of `text`, trimmed, without empty ones, joined with single spaces.
    /// Only `\n` and `\r` end lines here, so other separators, such as U+2028 inside a JSON string, are kept.
    public static func joined(_ text: String) -> String {
        text.split(whereSeparator: { $0 == "\n" || $0 == "\r" || $0 == "\r\n" })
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

    /// Moves problems found in the file text to the editor text. Problems starting inside a record are left out,
    /// because they are found again by checking the record's own text. One starting before a record and running into
    /// it, such as a quote above it that the file reads as running on into it, is kept up to the record's start: the
    /// record's own check can't find it.
    public func editorDiagnostics(_ problems: [Diagnostic]) -> [Diagnostic] {
        problems.compactMap { problem in
            let start = problem.range.location
            if pieces.contains(where: { NSLocationInRange(start, $0.file) }) { return nil }
            var length = problem.range.length
            if let next = pieces.first(where: { start < $0.file.location }), start + length > next.file.location {
                length = next.file.location - start
            }
            let range = NSRange(location: editorOffset(ofFileOffset: start), length: length)
            return Diagnostic(range: range, severity: problem.severity, message: problem.message)
        }
    }
}
