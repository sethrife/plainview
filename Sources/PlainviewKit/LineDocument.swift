/// A document's lines as they are now: the file's lines read through its changes.
public struct LineDocument: Sendable {
    public let lines: LineList
    public let edits: LineEdits

    public init(lines: LineList, edits: LineEdits = LineEdits()) {
        self.lines = lines
        self.edits = edits
    }

    public var count: Int { edits.count(in: lines) }

    public func text(ofLine line: Int) -> String { edits.text(ofLine: line, in: lines) }

    /// The text of a line, as `text(ofLine:)`, or nil when it is read from a file whose bytes there aren't valid UTF-8,
    /// which `text(ofLine:)` would read as U+FFFD. New text is always valid.
    public func validText(ofLine line: Int) -> String? {
        if let text = edits.replacement(ofLine: line) { return text }
        let (list, at) = edits.place(ofLine: line, in: lines)!
        return String(validating: list.file.data[list.byteRange(ofLine: at)], as: UTF8.self)
    }

    /// Whether every line reads the same bytes as the line of `other`, a complete list, of the same number, and there
    /// are as many: lines of `other` itself in place, lines of another file with the same bytes, such as the file a
    /// save wrote from it, and new text that is the same. Reads every line not of `other` itself.
    ///
    /// A run of a file's lines is compared as one block, from its first line's start to the end of its last line's
    /// text, so the line endings between its lines must match too, CRLF against LF included; the ending after a run's
    /// last line, and after a line of new text, isn't compared. Lines that differ only in such an ending may read as
    /// different, never the other way round.
    public func reads(_ other: LineList) -> Bool {
        precondition(other.isComplete, "Compare with a complete list.")
        guard count == other.count else { return false }
        var line = 0
        for segment in edits.segments(in: lines) {
            switch segment {
            case .lines(let list, let range):
                defer { line += range.count }
                guard !range.isEmpty, list.file.id != other.file.id || range.lowerBound != line else { continue }
                let mine = Int(list.starts[range.lowerBound])..<list.byteRange(ofLine: range.upperBound - 1).upperBound
                let theirs = Int(other.starts[line])..<other.byteRange(ofLine: line + range.count - 1).upperBound
                guard list.file.data[mine] == other.file.data[theirs] else { return false }
            case .text(let text, _):
                defer { line += 1 }
                guard text.utf8.elementsEqual(other.file.data[other.byteRange(ofLine: line)]) else { return false }
            }
        }
        return true
    }

    /// Whether the document written out ends with a line break, as `LineFileWriter` writes it, for a complete list:
    /// when its last line is a file's line that has one, a line of new text that replaced one that has one, or an added
    /// line, which gets the file's ending, even after a last line that had none. False with no lines.
    public var endsWithBreak: Bool {
        let last = count - 1
        guard last >= 0 else { return false }
        let place: (list: LineList, line: Int)
        if edits.replacement(ofLine: last) != nil {
            guard let origin = edits.origin(ofLine: last) else { return true }
            place = origin.place(in: lines)
        } else {
            place = edits.place(ofLine: last, in: lines)!
        }
        return !place.list.ending(ofLine: place.line).isEmpty
    }
}
