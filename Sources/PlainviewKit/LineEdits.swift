import Foundation

/// The line of a file a line of new text replaced: a line of the document's file, read from whichever list of it is
/// passed in, or a line of another file's list. Typing the line's text back puts it back.
public enum LineOrigin: Sendable, Equatable {
    case base(Int)
    case list(LineList, Int)

    /// The list it names, `lines` for the document's file, and the line there.
    public func place(in lines: LineList) -> (list: LineList, line: Int) {
        switch self {
        case .base(let line): (lines, line)
        case .list(let list, let line): (list, line)
        }
    }

    /// The line's text, as in `LineList.text(ofLine:)`.
    public func text(in lines: LineList) -> String {
        let (list, line) = place(in: lines)
        return list.text(ofLine: line)
    }
}

/// Changes to a `LineList`, the document's file: lines replaced, deleted and added. Kept as the document's lines in
/// order, in runs: lines of the file, lines of another file, and lines of new text. A value type, so undo can keep it.
///
/// "Line" here is the document's line as it is now; "file line" or "base line" is a line of the list passed in.
/// After the runs, the document goes on with the file's lines from `tail` to its end, so it grows while the file is
/// still being scanned. Deleting and adding lines at the end should wait for the scan: lines found later would follow.
///
/// In row mode, runs of another list's rows are only rows here when that list was scanned alike
/// (`LineList.scansAlike(_:)`). After a separator change, which rescans the file with another scanner, don't keep
/// changes holding rows of the old list: saving them says to scan again, but file lines (`LineDocument`,
/// `FileLineIndex`) still read the old rows' spans. Undo of such a change should restore the old list and its changes.
public struct LineEdits: Sendable, Equatable {
    public enum Run: Sendable, Equatable {
        /// Lines of the document's file, read from whichever list of it is passed in.
        case base(Range<Int>)
        /// Lines of another file, from a complete list: the file before a save, or one Format wrote.
        case list(LineList, Range<Int>)
        /// One line of new text, without a line ending. `origin` is the line it replaced, if any.
        case text(String, origin: LineOrigin?)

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
        case text(String, origin: LineOrigin?)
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
        precondition(line >= 0, "Lines start at 0.")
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

    /// The line a line reads or replaced, of the file or another one; nil for a line added as new text.
    public func origin(ofLine line: Int) -> LineOrigin? {
        guard let (index, offset) = run(at: line) else { return .base(tail + line - runLines) }
        switch runs[index] {
        case .base(let range): return .base(range.lowerBound + offset)
        case .list(let other, let range): return .list(other, range.lowerBound + offset)
        case .text(_, let origin): return origin
        }
    }

    /// The text of the line a line reads or replaced, which typing back undoes the change; nil when there is none.
    public func original(ofLine line: Int, in lines: LineList) -> String? {
        origin(ofLine: line)?.text(in: lines)
    }

    /// The text of a line that is new text, or nil for a line read from a file.
    public func replacement(ofLine line: Int) -> String? {
        guard let (index, _) = run(at: line), case .text(let text, _) = runs[index] else { return nil }
        return text
    }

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

    /// About the first `maxBytes` bytes of the document, lines joined with `\n`, such as for a draft's name. With no
    /// change, the file's own bytes, line endings and all, which need no scan. Reads no more than that of any line,
    /// however long, and leaves out a character cut at the end.
    public func textPrefix(in lines: LineList, maxBytes: Int = 4096) -> String {
        let file = lines.file
        guard !isEmpty else {
            return Self.decodingWholeCharacters(file.data[file.bodyStart..<min(file.data.count, file.bodyStart + maxBytes)])
        }
        var bytes: [UInt8] = []
        var line = 0
        let count = count(in: lines)
        while line < count, bytes.count < maxBytes {
            if line > 0 { bytes.append(0x0A) }
            let room = maxBytes - bytes.count
            if let text = replacement(ofLine: line) {
                bytes += text.utf8.prefix(room)
            } else if let (list, at) = place(ofLine: line, in: lines) {
                let range = list.byteRange(ofLine: at)
                bytes += list.file.data[range.lowerBound..<min(range.upperBound, range.lowerBound + room)]
            }
            line += 1
        }
        return Self.decodingWholeCharacters(bytes.prefix(maxBytes))
    }

    /// UTF-8 as text, without a sequence cut at the end, which would decode as U+FFFD.
    private static func decodingWholeCharacters<Bytes: BidirectionalCollection<UInt8>>(_ bytes: Bytes) -> String {
        var end = bytes.endIndex
        var lead = end
        var continuations = 0
        while lead > bytes.startIndex, continuations < 4 {
            lead = bytes.index(before: lead)
            guard bytes[lead] & 0xC0 == 0x80 else { break }
            continuations += 1
        }
        if lead < end, bytes[lead] & 0xC0 == 0xC0 {
            let byte = bytes[lead]
            let length = byte >= 0xF0 ? 4 : byte >= 0xE0 ? 3 : 2
            if length > continuations + 1 { end = lead }
        }
        return String(decoding: bytes[bytes.startIndex..<end], as: UTF8.self)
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

    /// Replaces a line, which must exist: one before `count(in:)`. Text equal to `original`, the text of the line it
    /// reads or replaced (`original(ofLine:in:)`), puts that line back; nil when there is none, for a line added as new
    /// text.
    /// The text can't hold a line feed, unless `mayHoldLineBreaks`, for a row of a list in row mode (`LineList.scanner`),
    /// which the scanner reads as one row. It can't end in a carriage return either, which before an LF ending would join
    /// it, unless `mayEndInCR`, for a line whose ending is CRLF or that has none (`LineList.keepsCarriageReturn(ofLine:)`),
    /// such as undo putting back `x\r` from `x\r\r\n`.
    public mutating func replace(line: Int, with text: String, original: String?, mayEndInCR: Bool = false,
                                 mayHoldLineBreaks: Bool = false) {
        precondition(line >= 0, "Lines start at 0.")
        let origin = origin(ofLine: line)
        if text == original, let origin {
            splice(line..<line + 1, with: [Self.run(of: origin)])
            return
        }
        Self.checkLine(text, mayEndInCR: mayEndInCR, mayHoldLineBreaks: mayHoldLineBreaks)
        splice(line..<line + 1, with: [.text(text, origin: origin)])
    }

    /// Sets a line's text even when it equals the file's, such as the saved line of an expanded record in a save's
    /// snapshot, so it wins over the file. The line must exist. The text can't hold a line feed, unless
    /// `mayHoldLineBreaks`, as for `replace(line:with:original:mayEndInCR:mayHoldLineBreaks:)`; it may end in a
    /// carriage return.
    public mutating func set(line: Int, to text: String, mayHoldLineBreaks: Bool = false) {
        precondition(line >= 0, "Lines start at 0.")
        Self.checkLine(text, mayEndInCR: true, mayHoldLineBreaks: mayHoldLineBreaks)
        splice(line..<line + 1, with: [.text(text, origin: origin(ofLine: line))])
    }

    /// Deletes lines.
    public mutating func delete(_ range: Range<Int>) {
        precondition(range.lowerBound >= 0, "Lines start at 0.")
        splice(range, with: [])
    }

    /// Adds lines of new text before `line`, which may be the line after the last. They can hold line feeds only when
    /// `mayHoldLineBreaks`, as for `replace(line:with:original:mayEndInCR:mayHoldLineBreaks:)`.
    public mutating func insert(_ texts: [String], at line: Int, mayHoldLineBreaks: Bool = false) {
        precondition(line >= 0, "Lines start at 0.")
        for text in texts { Self.checkLine(text, mayEndInCR: false, mayHoldLineBreaks: mayHoldLineBreaks) }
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
    /// the tail's included, and the file lines new text replaced, become lines of `lines`, which must be complete.
    /// For undo, which a save can outlive.
    public func absolute(in lines: LineList) -> LineEdits {
        precondition(lines.isComplete, "Keep changes once the file is scanned.")
        var edits = LineEdits()
        edits.runs = runs.map { run in
            switch run {
            case .base(let range): .list(lines, range)
            case .text(let text, .base(let line)?): .text(text, origin: .list(lines, line))
            case .text, .list: run
            }
        }
        if tail < lines.count { edits.runs.append(.list(lines, tail..<lines.count)) }
        edits.tail = lines.count
        edits.rebuildStarts()
        return edits
    }

    /// An `absolute(in:)` value as changes to `lines`, which must be complete: lines of `lines`' own file, read or
    /// replaced, are its lines again.
    public func relative(to lines: LineList) -> LineEdits {
        precondition(lines.isComplete, "Take changes back once the file is scanned.")
        var edits = LineEdits()
        edits.runs = runs.map { run in
            switch run {
            case .list(let other, let range) where other.file.id == lines.file.id: .base(range)
            case .text(let text, .list(let other, let line)?) where other.file.id == lines.file.id:
                .text(text, origin: .base(line))
            default: run
            }
        }
        edits.tail = lines.count
        edits.normalize()
        return edits
    }

    /// Lines taken out of a document, to put back later with `insert(_:at:in:)`, as undoing a delete does, which a
    /// save can outlive. Few lines that read back as they are are kept as their text, which keeps no file mapped;
    /// others as lines of the lists they read (as `absolute(in:)`), which stay mapped while this is kept.
    public struct Taken: Sendable {
        /// One line kept as text: the line of a file, by its id, it reads (`isRead`) or replaced, if any.
        fileprivate struct Line: Sendable {
            let text: String
            let file: UUID?
            let line: Int
            let isRead: Bool
        }
        fileprivate enum Lines: Sendable {
            case text([Line])
            /// Runs as `absolute(in:)` makes them: no `.base` run, and no `.base` origin.
            case runs([Run])
        }
        fileprivate let lines: Lines
        /// The number of lines.
        public let count: Int
        /// Whether a file stays mapped while this is kept: the lines are kept as lines of the lists they read.
        public var keepsFile: Bool {
            if case .runs = lines { true } else { false }
        }
    }

    /// The most lines, and bytes, `taken(_:in:maxTextLines:maxTextBytes:)` keeps as text, for all its ranges together.
    public static let takenTextLines = 10_000
    public static let takenTextBytes = 4 << 20

    /// The lines in `range`, kept apart from the file mapped now, which a save may replace before they are put back,
    /// as `taken(_:in:maxTextLines:maxTextBytes:)` for one range.
    public func taken(_ range: Range<Int>, in lines: LineList, maxTextLines: Int = takenTextLines,
                      maxTextBytes: Int = takenTextBytes) -> Taken {
        taken([range], in: lines, maxTextLines: maxTextLines, maxTextBytes: maxTextBytes)[0]
    }

    /// The lines in each of `ranges`, kept apart from the file mapped now, which a save may replace before they are put
    /// back. As their text while they come to at most `maxTextLines` of at most `maxTextBytes` in all, ranges in order,
    /// and each would be written back as it is: valid UTF-8, no carriage return of its own, and the line ending new
    /// text gets, in a file whose line breaks are all alike (`LineList.hasOneLineEnding`), so the file a save writes
    /// gives new text that ending too. Otherwise as lines of the lists they read. `lines` must be complete.
    public func taken(_ ranges: [Range<Int>], in lines: LineList, maxTextLines: Int = takenTextLines,
                      maxTextBytes: Int = takenTextBytes) -> [Taken] {
        precondition(lines.isComplete, "Take lines once the file is scanned.")
        var lineBudget = maxTextLines
        var byteBudget = maxTextBytes
        return ranges.map { range in
            precondition(range.lowerBound >= 0 && range.upperBound <= count(in: lines), "Take lines the document has.")
            var copy = self
            let start = copy.cut(at: range.lowerBound)
            let end = copy.cut(at: range.upperBound)
            let runs = Array(copy.runs[start..<end])
            if range.count <= lineBudget,
               let (text, bytes) = Self.textLines(of: runs, in: lines, maxBytes: byteBudget) {
                lineBudget -= range.count
                byteBudget -= bytes
                return Taken(lines: .text(text), count: range.count)
            }
            let absolute = runs.map { run -> Run in
                switch run {
                case .base(let range): .list(lines, range)
                case .text(let text, .base(let line)?): .text(text, origin: .list(lines, line))
                case .text, .list: run
                }
            }
            return Taken(lines: .runs(absolute), count: range.count)
        }
    }

    /// The lines of `runs` as text, and their bytes, or nil when there are more than `maxBytes` or one wouldn't be
    /// written back as it is.
    private static func textLines(of runs: [Run], in lines: LineList, maxBytes: Int) -> ([Taken.Line], Int)? {
        var result: [Taken.Line] = []
        var bytes = 0
        let ending = lines.defaultEnding
        // Text gets the ending of the first line of whichever file the document reads then.
        guard runs.allSatisfy({ if case .text = $0 { true } else { false } }) || lines.hasOneLineEnding else { return nil }
        for run in runs {
            switch run {
            case .base(let range), .list(_, let range):
                let list = if case .list(let other, _) = run { other } else { lines }
                guard list.file.id == lines.file.id || (list.defaultEnding == ending && list.hasOneLineEnding) else {
                    return nil
                }
                for line in range {
                    let byteRange = list.byteRange(ofLine: line)
                    bytes += byteRange.count
                    guard bytes <= maxBytes, list.ending(ofLine: line) == ending else { return nil }
                    let data = list.file.data[byteRange]
                    let text = String(decoding: data, as: UTF8.self)
                    guard text.utf8.last != 0x0D, text.utf8.elementsEqual(data) else { return nil }
                    result.append(Taken.Line(text: text, file: list.file.id, line: line, isRead: true))
                }
            case .text(let text, let origin):
                bytes += text.utf8.count
                guard bytes <= maxBytes, text.utf8.last != 0x0D else { return nil }
                let place = origin?.place(in: lines)
                result.append(Taken.Line(text: text, file: place?.list.file.id, line: place?.line ?? 0, isRead: false))
            }
        }
        return (result, bytes)
    }

    /// Puts lines taken back before `line`, which may be the line after the last. Lines of `lines`' own file, read or
    /// replaced, are its lines again; lines taken as text from another file are new text. `lines` must be complete.
    public mutating func insert(_ taken: Taken, at line: Int, in lines: LineList) {
        precondition(lines.isComplete, "Put lines back once the file is scanned.")
        precondition(line >= 0 && line <= count(in: lines), "Put lines back within the document.")
        let id = lines.file.id
        let new: [Run] = switch taken.lines {
        case .text(let taken):
            taken.map { line in
                let isOwn = line.file == id
                if line.isRead { return isOwn ? .base(line.line..<line.line + 1) : .text(line.text, origin: nil) }
                return .text(line.text, origin: isOwn ? .base(line.line) : nil)
            }
        case .runs(let runs):
            runs.map { run in
                switch run {
                case .list(let other, let range) where other.file.id == id: .base(range)
                case .text(let text, .list(let other, let line)?) where other.file.id == id: .text(text, origin: .base(line))
                default: run
                }
            }
        }
        splice(line..<line, with: new)
    }

    /// The changes left once a save of `written`, the document's changes when it started, over `old` wrote the file
    /// now listed as `new`, where `self` is the document now, also over `old`. A line whose text is as it was in
    /// `written` is as the save left it, even where the save wrote other text, such as an expanded record's saved line.
    /// Only for a save during which no line was added or deleted: the document's lines are where the save wrote them,
    /// so line N is line N of `new`, and only lines of new text can differ from it. Nil when lines moved during the
    /// save, which can't be lined up with `new`: keep the document reading `old` instead (`absolute(in:)`). The writer
    /// writes every line, so `new` has as many; changes past its end, which only a file changed since the write can
    /// leave, are dropped.
    public func left(afterWriting written: LineEdits, over old: LineList, to new: LineList) -> LineEdits? {
        guard pieces(over: old) == written.pieces(over: old) else { return nil }
        var left = LineEdits()
        for line in Set(changedLines).union(written.changedLines).sorted() where line < new.count {
            let now = text(ofLine: line, in: old)
            guard now != written.text(ofLine: line, in: old) else { continue }
            if now != new.text(ofLine: line) { left.set(line: line, to: now, mayHoldLineBreaks: new.scanner != nil) }
        }
        return left
    }

    /// Whether `other`, also over `lines`, has the same lines in the same places, whatever text replaced them: no line
    /// was deleted, added or read from another file between them.
    public func hasSameRows(as other: LineEdits, over lines: LineList) -> Bool {
        pieces(over: lines) == other.pieces(over: lines)
    }

    /// Whether every line is the file's line of the same number, or new text replacing it: lines only replaced, none
    /// deleted, added or read from another file. Only then is line N of the document line N of the file, and a list
    /// still being scanned can take them.
    public var isAligned: Bool {
        tail == runLines && runs.indices.allSatisfy { index in
            switch runs[index] {
            case .base(let range): range.lowerBound == starts[index]
            case .text(_, .base(let line)?): line == starts[index]
            default: false
            }
        }
    }

    /// Where each line comes from, a line of a file read or replaced, or new text, in runs: two values with the same
    /// pieces have the same lines in the same places, whatever text replaced them.
    private struct Piece: Equatable {
        enum Source: Equatable { case base, list(UUID), new }
        var source: Source
        var start: Int
        var count: Int
    }

    private func pieces(over lines: LineList) -> [Piece] {
        var result: [Piece] = []
        func add(_ source: Piece.Source, _ start: Int, _ count: Int) {
            guard count > 0 else { return }
            if let last = result.last, last.source == source, source == .new || last.start + last.count == start {
                result[result.count - 1].count += count
            } else {
                result.append(Piece(source: source, start: source == .new ? 0 : start, count: count))
            }
        }
        for run in runs {
            switch run {
            case .base(let range): add(.base, range.lowerBound, range.count)
            case .list(let other, let range): add(.list(other.file.id), range.lowerBound, range.count)
            case .text(_, .base(let line)?): add(.base, line, 1)
            case .text(_, .list(let other, let line)?): add(.list(other.file.id), line, 1)
            case .text(_, nil): add(.new, 0, 1)
            }
        }
        add(.base, tail, lines.count - tail)
        return result
    }

    // MARK: Runs

    /// The run of the one line an origin names.
    private static func run(of origin: LineOrigin) -> Run {
        switch origin {
        case .base(let line): .base(line..<line + 1)
        case .list(let other, let line): .list(other, line..<line + 1)
        }
    }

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

    private static func checkLine(_ text: String, mayEndInCR: Bool, mayHoldLineBreaks: Bool) {
        precondition(mayHoldLineBreaks || !text.utf8.contains(0x0A), "A line can't hold a line break.")
        precondition(mayEndInCR || text.utf8.last != 0x0D, "A line can't end in a carriage return.")
    }
}
