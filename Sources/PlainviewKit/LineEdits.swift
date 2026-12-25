import Foundation

/// Changes to a `LineList`, the document's file: lines replaced, deleted and added. Kept as the document's lines in
/// order, in runs: lines of the file, lines of another file, and lines of new text. A value type, so undo can keep it.
///
/// "Line" here is the document's line as it is now; "file line" or "base line" is a line of the list passed in.
/// After the runs, the document goes on with the file's lines from `tail` to its end, so it grows while the file is
/// still being scanned. Deleting and adding lines at the end should wait for the scan: lines found later would follow.
public struct LineEdits: Sendable, Equatable {
    public enum Run: Sendable, Equatable {
        /// Lines of the document's file, read from whichever list of it is passed in.
        case base(Range<Int>)
        /// Lines of another file, from a complete list: the file before a save, or one Format wrote.
        case list(LineList, Range<Int>)
        /// One line of new text, without a line ending. `origin` is the file line it replaced, if any.
        case text(String, origin: Int?)

        var count: Int {
            switch self {
            case .base(let range), .list(_, let range): range.count
            case .text: 1
            }
        }
    }

    /// A stretch of the document as something to read: lines of a list, or one line of new text.
    public enum Segment: Sendable {
        case lines(LineList, Range<Int>)
        case text(String, origin: Int?)
    }

    /// The document's lines before the tail.
    public private(set) var runs: [Run] = []
    /// After `runs`, the document goes on with the file's lines from this one to its end.
    public private(set) var tail = 0
    /// The line each run starts at, and last, the number of lines in runs.
    private var starts: [Int] = [0]

    public init() {}

    /// No change: the document is the file's lines.
    public var isEmpty: Bool { runs.isEmpty && tail == 0 }

    private var runLines: Int { starts[starts.count - 1] }

    /// The document's number of lines, reading the file's from `lines`.
    public func count(in lines: LineList) -> Int { runLines + max(0, lines.count - tail) }

    // MARK: Reading

    /// The run holding `line` and how far into it, or nil for a line of the tail.
    private func run(at line: Int) -> (index: Int, offset: Int)? {
        guard line < runLines else { return nil }
        var low = 0, high = runs.count - 1
        while low < high {
            let middle = (low + high + 1) / 2
            if starts[middle] <= line { low = middle } else { high = middle - 1 }
        }
        return (low, line - starts[low])
    }

    /// The file line a line reads, or nil for new text and lines of another file.
    public func baseLine(ofLine line: Int) -> Int? {
        precondition(line >= 0, "Lines start at 0.")
        guard let (index, offset) = run(at: line) else { return tail + line - runLines }
        if case .base(let range) = runs[index] { return range.lowerBound + offset }
        return nil
    }

    /// The file line a line reads or replaced, if any.
    public func origin(ofLine line: Int) -> Int? {
        precondition(line >= 0, "Lines start at 0.")
        guard let (index, offset) = run(at: line) else { return tail + line - runLines }
        switch runs[index] {
        case .base(let range): return range.lowerBound + offset
        case .text(_, let origin): return origin
        case .list: return nil
        }
    }

    /// The text of the file line a line reads or replaced, which typing back undoes the change; nil when there is none.
    public func original(ofLine line: Int, in lines: LineList) -> String? {
        origin(ofLine: line).map { lines.text(ofLine: $0) }
    }

    /// Where a file line is now, or nil when it was deleted or replaced.
    public func line(ofBaseLine base: Int) -> Int? {
        if base >= tail { return runLines + base - tail }
        for (index, run) in runs.enumerated() {
            if case .base(let range) = run, range.contains(base) { return starts[index] + base - range.lowerBound }
        }
        return nil
    }

    /// The text of a line that is new text, or nil for a line read from a file.
    public func replacement(ofLine line: Int) -> String? {
        guard let (index, _) = run(at: line), case .text(let text, _) = runs[index] else { return nil }
        return text
    }

    public func isChanged(_ line: Int) -> Bool { replacement(ofLine: line) != nil }

    /// The lines of new text, in order.
    public var changedLines: [Int] {
        runs.indices.compactMap { index in
            if case .text = runs[index] { return starts[index] }
            return nil
        }
    }

    /// Where a line read from a file comes from: the list, `lines` or another, and the line there. Nil for new text.
    public func place(ofLine line: Int, in lines: LineList) -> (list: LineList, line: Int)? {
        guard let (index, offset) = run(at: line) else { return (lines, tail + line - runLines) }
        switch runs[index] {
        case .base(let range): return (lines, range.lowerBound + offset)
        case .list(let other, let range): return (other, range.lowerBound + offset)
        case .text: return nil
        }
    }

    public func text(ofLine line: Int, in lines: LineList) -> String {
        if let text = replacement(ofLine: line) { return text }
        let (list, at) = place(ofLine: line, in: lines)!
        return list.text(ofLine: at)
    }

    /// The document in order, the tail included.
    public func segments(in lines: LineList) -> [Segment] {
        var result: [Segment] = runs.map { run in
            switch run {
            case .base(let range): .lines(lines, range)
            case .list(let other, let range): .lines(other, range)
            case .text(let text, let origin): .text(text, origin: origin)
            }
        }
        if tail < lines.count { result.append(.lines(lines, tail..<lines.count)) }
        return result
    }

    /// The segments of the lines in `range` only.
    public func segments(in lines: LineList, for range: Range<Int>) -> [Segment] {
        var result: [Segment] = []
        var start = 0
        for segment in segments(in: lines) {
            let count: Int
            switch segment {
            case .lines(_, let lines): count = lines.count
            case .text: count = 1
            }
            defer { start += count }
            let lower = max(start, range.lowerBound), upper = min(start + count, range.upperBound)
            guard lower < upper else { continue }
            let overlap = lower..<upper
            switch segment {
            case .lines(let list, let lines):
                let from = lines.lowerBound + overlap.lowerBound - start
                result.append(.lines(list, from..<from + overlap.count))
            case .text: result.append(segment)
            }
            if start + count >= range.upperBound { break }
        }
        return result
    }

    // MARK: Changing

    /// Replaces a line. Text equal to `original`, the text of the file line it reads or replaced
    /// (`original(ofLine:in:)`), puts that file line back.
    /// The text can't hold a line feed. It can't end in a carriage return either, which before an LF ending would join
    /// it, unless `mayEndInCR`, for a line whose ending is CRLF or that has none (`LineList.keepsCarriageReturn(ofLine:)`),
    /// such as undo putting back `x\r` from `x\r\r\n`.
    public mutating func replace(line: Int, with text: String, original: String, mayEndInCR: Bool = false) {
        precondition(line >= 0, "Lines start at 0.")
        let origin = origin(ofLine: line)
        if text == original, let origin {
            splice(line..<line + 1, with: [.base(origin..<origin + 1)])
            return
        }
        Self.checkLine(text, mayEndInCR: mayEndInCR)
        splice(line..<line + 1, with: [.text(text, origin: origin)])
    }

    /// Sets a line's text even when it equals the file's, such as the saved line of an expanded record in a save's
    /// snapshot, so it wins over the file. The text can't hold a line feed; it may end in a carriage return.
    public mutating func set(line: Int, to text: String) {
        precondition(line >= 0, "Lines start at 0.")
        Self.checkLine(text, mayEndInCR: true)
        splice(line..<line + 1, with: [.text(text, origin: origin(ofLine: line))])
    }

    /// Puts back the file line a line of new text replaced. Nothing for other lines.
    public mutating func removeChange(line: Int) {
        guard let (index, _) = run(at: line), case .text(_, let origin?) = runs[index] else { return }
        splice(line..<line + 1, with: [.base(origin..<origin + 1)])
    }

    /// Deletes lines.
    public mutating func delete(_ range: Range<Int>) {
        precondition(range.lowerBound >= 0, "Lines start at 0.")
        splice(range, with: [])
    }

    /// Adds lines of new text before `line`, which may be the line after the last.
    public mutating func insert(_ texts: [String], at line: Int) {
        precondition(line >= 0, "Lines start at 0.")
        for text in texts { Self.checkLine(text, mayEndInCR: false) }
        splice(line..<line, with: texts.map { .text($0, origin: nil) })
    }

    /// Every line of `other`, a complete list of another file, in place of every line of the document.
    public static func lines(of other: LineList, replacing lines: LineList) -> LineEdits {
        precondition(other.isComplete && lines.isComplete, "Replace every line once both files are scanned.")
        var edits = LineEdits()
        edits.splice(0..<lines.count, with: [.list(other, 0..<other.count)])
        return edits
    }

    // MARK: Undo and saving

    /// The same document with nothing read from whichever list of the file is passed in later: the file's lines,
    /// the tail's included, become lines of `lines`, which must be complete. For undo, which a save can outlive.
    public func absolute(in lines: LineList) -> LineEdits {
        precondition(lines.isComplete, "Keep changes once the file is scanned.")
        var edits = LineEdits()
        edits.runs = runs.map { run in
            switch run {
            case .base(let range): .list(lines, range)
            case .text(let text, _): .text(text, origin: nil)
            case .list: run
            }
        }
        if tail < lines.count { edits.runs.append(.list(lines, tail..<lines.count)) }
        edits.tail = lines.count
        edits.rebuildStarts()
        return edits
    }

    /// An `absolute(in:)` value as changes to `lines`: lines of `lines`' own file read from it again.
    public func relative(to lines: LineList) -> LineEdits {
        var edits = LineEdits()
        edits.runs = runs.map { run in
            if case .list(let other, let range) = run, other.file.id == lines.file.id { return .base(range) }
            return run
        }
        edits.tail = lines.count
        edits.normalize()
        return edits
    }

    /// The changes left once a save of `written`, the document's changes when it started, over `old` wrote the file
    /// now listed as `new`, where `self` is the document now, also over `old`. A line whose text is as it was in
    /// `written` is as the save left it, even where the save wrote other text, such as an expanded record's saved line.
    /// Only for a save during which no line was added or deleted: the document's lines are where the save wrote them,
    /// so line N is line N of `new`, and only lines of new text can differ from it.
    public func left(afterWriting written: LineEdits, over old: LineList, to new: LineList) -> LineEdits {
        precondition(written.count(in: old) == count(in: old), "No line may be added or deleted during the save.")
        var left = LineEdits()
        for line in Set(changedLines).union(written.changedLines).sorted() where line < new.count {
            let now = text(ofLine: line, in: old)
            guard now != written.text(ofLine: line, in: old) else { continue }
            if now != new.text(ofLine: line) { left.set(line: line, to: now) }
        }
        return left
    }

    // MARK: Runs

    /// Replaces `range` with `new`, taking lines of the tail into the runs first where it reaches past them.
    private mutating func splice(_ range: Range<Int>, with new: [Run]) {
        let start = cut(at: range.lowerBound)
        let end = cut(at: range.upperBound)
        runs.replaceSubrange(start..<end, with: new)
        normalize()
    }

    /// Makes `line` the start of a run, or the end of the runs, and returns that run's index.
    private mutating func cut(at line: Int) -> Int {
        if line > runLines {
            let extra = line - runLines
            runs.append(.base(tail..<tail + extra))
            tail += extra
            rebuildStarts()
        }
        guard let (index, offset) = run(at: line) else { return runs.count }
        guard offset > 0 else { return index }
        let (first, second): (Run, Run)
        switch runs[index] {
        case .base(let range):
            (first, second) = (.base(range.lowerBound..<range.lowerBound + offset), .base(range.lowerBound + offset..<range.upperBound))
        case .list(let other, let range):
            (first, second) = (.list(other, range.lowerBound..<range.lowerBound + offset),
                               .list(other, range.lowerBound + offset..<range.upperBound))
        case .text: preconditionFailure("A line of text has one line.")
        }
        runs.replaceSubrange(index...index, with: [first, second])
        rebuildStarts()
        return index + 1
    }

    /// Joins runs that follow on, drops empty ones, and gives file lines that run into the tail back to it.
    private mutating func normalize() {
        var merged: [Run] = []
        merged.reserveCapacity(runs.count)
        for run in runs where run.count > 0 {
            if let last = merged.last, let joined = Self.join(last, run) {
                merged[merged.count - 1] = joined
            } else {
                merged.append(run)
            }
        }
        while case .base(let range)? = merged.last, range.upperBound == tail {
            merged.removeLast()
            tail = range.lowerBound
        }
        runs = merged
        rebuildStarts()
    }

    private static func join(_ a: Run, _ b: Run) -> Run? {
        switch (a, b) {
        case (.base(let x), .base(let y)) where x.upperBound == y.lowerBound:
            .base(x.lowerBound..<y.upperBound)
        case (.list(let l, let x), .list(let m, let y)) where l.file.id == m.file.id && x.upperBound == y.lowerBound:
            .list(l, x.lowerBound..<y.upperBound)
        default: nil
        }
    }

    private mutating func rebuildStarts() {
        var starts = [Int]()
        starts.reserveCapacity(runs.count + 1)
        var line = 0
        for run in runs {
            starts.append(line)
            line += run.count
        }
        starts.append(line)
        self.starts = starts
    }

    private static func checkLine(_ text: String, mayEndInCR: Bool) {
        precondition(!text.utf8.contains(0x0A), "A line can't hold a line break.")
        precondition(mayEndInCR || text.utf8.last != 0x0D, "A line can't end in a carriage return.")
    }
}
