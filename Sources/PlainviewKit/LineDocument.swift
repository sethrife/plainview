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
