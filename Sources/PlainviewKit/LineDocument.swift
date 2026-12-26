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
        guard let (list, at) = edits.place(ofLine: line, in: lines) else {
            preconditionFailure("A line that isn't new text is read from a file.")
        }
        return String(validating: list.file.data[list.byteRange(ofLine: at)], as: UTF8.self)
    }

    /// The digest of every line as it reads now (`LineDigest`), or nil once `isCancelled` says so, which is asked
    /// between runs of lines and every 64K lines. Reads every line: call it off the main thread for a large document.
    public func digest(isCancelled: () -> Bool = { false }) -> LineDigest? {
        var digest = LineDigest()
        var sinceAsked = 0
        for segment in edits.segments(in: lines) {
            if isCancelled() { return nil }
            switch segment {
            case .lines(let list, let range):
                let stopped = list.file.data.withUnsafeBytes { raw -> Bool in
                    for line in range {
                        sinceAsked += 1
                        if sinceAsked >= 65_536 {
                            sinceAsked = 0
                            if isCancelled() { return true }
                        }
                        digest.add(UnsafeRawBufferPointer(rebasing: raw[list.byteRange(ofLine: line)]))
                    }
                    return false
                }
                if stopped { return nil }
            case .text(let text, _):
                digest.add(text)
            }
        }
        return digest
    }

    /// Whether the document written out ends with a line break, as `LineFileWriter` writes it, for a complete list:
    /// when its last line is a file's line that has one, a line of new text that replaced one that has one, an added
    /// line, which gets the file's ending, even after a last line that had none, or an empty line, which gets it too.
    /// False with no lines.
    public var endsWithBreak: Bool {
        let last = count - 1
        guard last >= 0 else { return false }
        let place: (list: LineList, line: Int)
        if let text = edits.replacement(ofLine: last) {
            guard !text.isEmpty, let origin = edits.origin(ofLine: last) else { return true }
            place = origin.place(in: lines)
        } else {
            place = edits.place(ofLine: last, in: lines)!
        }
        return !place.list.ending(ofLine: place.line).isEmpty
    }
}
