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
}
