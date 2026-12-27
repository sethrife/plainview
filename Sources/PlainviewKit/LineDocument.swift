/// A document's lines as they are now: the file's lines read through its changes.
///
/// File lines read the spans of the lists rows come from, as those lists' scanners found them: keep rows of a list
/// scanned with another scanner out of `edits`, such as after a separator change (see `LineEdits`).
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

    /// The file line, from 0, where a row starts in the document as it would be saved: the rows before it, and the line
    /// breaks inside them, from the spans of the lists they read (`LineList.extraLines(inRows:)`) or counted in new text
    /// (`LineBreakCount`). Past the last row, where it would start. Without a scanner, the row itself.
    ///
    /// Walks every change, and the text of those before the row: for one lookup. For many, such as every problem of
    /// a check, the gutter or Go to Line, make a `FileLineIndex` once per version of the document and ask it.
    public func fileLine(ofLine line: Int) -> Int {
        guard lines.scanner != nil else { return line }   // a lone CR in a JSONL line doesn't end it
        var rows = 0
        var extra = 0
        for segment in edits.segments(in: lines) {
            switch segment {
            case .lines(let list, let range):
                if line < rows + range.count {
                    return line + extra + list.extraLines(inRows: range.lowerBound..<range.lowerBound + (line - rows))
                }
                extra += list.extraLines(inRows: range)
                rows += range.count
            case .text(let text, _):
                if line == rows { return line + extra }
                extra += LineBreakCount.in(text)
                rows += 1
            }
        }
        return line + extra
    }

    /// The row holding a file line, from 0, in the document as it would be saved; past the end, the row it would be.
    /// Without a scanner, the line itself.
    ///
    /// The slow reference: it walks every change on each call (O(changes)), and tests check `FileLineIndex` against
    /// it. App code should use a `FileLineIndex`.
    public func line(containingFileLine fileLine: Int) -> Int {
        guard lines.scanner != nil else { return fileLine }
        var rows = 0
        var lineAtRows = 0   // the file line where row `rows` starts
        for segment in edits.segments(in: lines) {
            switch segment {
            case .lines(let list, let range):
                let first = list.fileLine(ofRow: range.lowerBound)
                let after = list.fileLine(ofRow: range.upperBound)   // where the next segment starts, in `list`
                if fileLine < lineAtRows + (after - first) {
                    return rows + list.row(containingFileLine: first + (fileLine - lineAtRows)) - range.lowerBound
                }
                lineAtRows += after - first
                rows += range.count
            case .text(let text, _):
                let lines = LineBreakCount.in(text) + 1
                if fileLine < lineAtRows + lines { return rows }
                lineAtRows += lines
                rows += 1
            }
        }
        return rows + (fileLine - lineAtRows)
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
