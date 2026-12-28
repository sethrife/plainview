import Foundation
import Synchronization

/// A file of lines, mapped into memory instead of read. Its own line scan (`lineBreaks(in:)`) ends lines at `\n`, as
/// JSONL's are; a `RowScanner` finds rows that may also end at a lone `\r` and hold line breaks (`LineList`). Files must
/// be under 4 GB.
public struct LineFile: Sendable {
    /// How many bytes a scan reads at a time: `LineList.scanAll()`, and the record list's scan in the background.
    public static let chunkSize = 4 << 20

    public enum Failure: Error, Equatable {
        /// Line starts are kept in 4 bytes.
        case tooLarge
    }

    /// The whole file. Indices start at 0.
    public let data: Data
    /// Where the text starts, after a UTF-8 byte order mark.
    public let bodyStart: Int
    /// Tells this mapping apart from others, even of the same file, without comparing bytes. Copies share it.
    public let id = UUID()

    /// Maps a private clone of the file, so that another program writing over the file in place, rather than replacing
    /// it, leaves these bytes as they were. A clone shares the file's blocks on APFS, so it takes no time or room until
    /// either changes. The clone is deleted once mapped: its blocks stay until the mapping goes, and nothing is left
    /// behind after a crash. Maps the file itself where it can't be cloned, such as on other file systems.
    public init(cloneOf url: URL) throws {
        try self.init(data: Self.mappedClone(of: url) ?? Data(contentsOf: url, options: .alwaysMapped))
    }

    private static func mappedClone(of url: URL) -> Data? {
        let files = FileManager.default
        // On the file's volume, as a clone must be.
        guard let folder = try? files.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: url,
                                          create: true) else { return nil }
        defer { try? files.removeItem(at: folder) }
        let clone = folder.appending(path: url.lastPathComponent)
        guard clonefile(url.path, clone.path, 0) == 0 else { return nil }
        return try? Data(contentsOf: clone, options: .alwaysMapped)
    }

    public init(data: Data) throws {
        guard data.count < Int(UInt32.max) else { throw Failure.tooLarge }
        self.data = data.startIndex == 0 ? data : Data(data)
        bodyStart = self.data.starts(with: [0xEF, 0xBB, 0xBF]) ? 3 : 0
    }

    /// How the file is stored, when the record list can show it: UTF-8 or ASCII, with or without a byte order mark,
    /// with LF or CRLF line endings, judged from its first megabyte as `TextFile.decode` would judge the whole file:
    /// both kinds of line ending give `.mixed`, and no line break gives `.lf`. Nil otherwise, such as for UTF-16,
    /// Latin 1, CR line endings, or control characters that text files don't hold.
    ///
    /// Two known differences from `TextFile.decode`: a first line longer than the sample gives `.lf`, whatever line
    /// endings come later; and in a file that starts with two byte order marks, the second is read as text, U+FEFF at
    /// the start of the first line, where `TextFile.decode` drops it and so refuses the file.
    public var listFormat: TextFormat? {
        let utf16 = data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF])
        let utf32 = data.starts(with: [0x00, 0x00, 0xFE, 0xFF])
        guard !utf16, !utf32 else { return nil }
        var end = min(data.count, bodyStart + (1 << 20))
        // A character cut at the end of the sample isn't invalid: end the sample before it.
        if end < data.count {
            var back = 0
            while back < 3, end > bodyStart, data[end] & 0xC0 == 0x80 { end -= 1; back += 1 }
        }
        let sample = data[bodyStart..<end]
        guard String(validating: sample, as: UTF8.self) != nil else { return nil }
        var lf = 0, crlf = 0, cr = 0
        let isText = sample.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) -> Bool in
            var previousWasCR = false
            for byte in bytes {
                if byte < 0x20 {
                    switch byte {
                    case 0x0A: if previousWasCR { crlf += 1; cr -= 1 } else { lf += 1 }
                    case 0x0D: cr += 1
                    case 0x09, 0x0B, 0x0C, 0x1B: break
                    default: return false   // as in `TextFile.decode`, a control character means it isn't text
                    }
                }
                previousWasCR = byte == 0x0D
            }
            return true
        }
        guard isText else { return nil }
        // A carriage return last in a sample cut short may be half of a CRLF.
        if end < data.count, sample.last == 0x0D, data[end] == 0x0A { cr -= 1; crlf += 1 }
        let lineEnding: TextFormat.LineEnding
        switch (lf > 0, crlf > 0, cr > 0) {
        case (_, false, false): lineEnding = .lf
        case (false, true, false): lineEnding = .crlf
        case (false, false, true): return nil   // CR line endings: the list splits lines at LF only
        default: lineEnding = .mixed
        }
        return TextFormat(encoding: .utf8, byteOrderMark: bodyStart == 3 ? [0xEF, 0xBB, 0xBF] : [], lineEnding: lineEnding)
    }

    /// The offset just after each `\n` in `range`, which is kept within the body.
    public func lineBreaks(in range: Range<Int>) -> [UInt32] {
        lineBreaksAndEndings(in: range).breaks
    }

    /// The line breaks in `range`, as `lineBreaks(in:)`, and the kinds of ending they are: CRLF where the byte before
    /// the `\n` is a `\r`, even one before `range`, and LF otherwise.
    public func lineBreaksAndEndings(in range: Range<Int>) -> (breaks: [UInt32], endings: LineEndings) {
        let lower = max(range.lowerBound, bodyStart)
        let upper = min(range.upperBound, data.count)
        guard lower < upper else { return ([], []) }
        var found: [UInt32] = []
        var endings: LineEndings = []
        data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            guard let base = raw.baseAddress else { return }
            var index = lower
            while index < upper, let hit = memchr(base + index, 0x0A, upper - index) {
                let offset = base.distance(to: UnsafeRawPointer(hit))
                found.append(UInt32(offset + 1))
                endings.insert(offset > 0 && raw[offset - 1] == 0x0D ? .crlf : .lf)
                index = offset + 1
            }
        }
        return (found, endings)
    }
}

/// The lines of a `LineFile` found so far. Scanning adds line breaks in chunks, here or elsewhere.
///
/// In row mode, with a `scanner`, such as for CSV, the list holds rows instead, which may span several file lines;
/// `spans` notes the rows that do, for `fileLine(ofRow:)` and `row(containingFileLine:)`. A row then may also end in a
/// lone `\r`.
public struct LineList: Sendable {
    public let file: LineFile
    /// Finds rows in row mode, such as for CSV; nil for JSONL, whose rows are lines.
    public let scanner: (any RowScanner)?
    /// The start of every line found so far. The first is the start of the body.
    public private(set) var starts: ContiguousArray<UInt32>
    /// How far scanning has got, in bytes.
    public private(set) var scanned: Int
    /// The kinds of line break found so far, noted while scanning, or nil when they aren't known, as for a list made
    /// from starts without them, or given breaks without them (`add(_:through:)`).
    public private(set) var endings: LineEndings?
    /// Rows that hold line breaks, sorted by row, in row mode, 8 bytes each. For the spans of some rows only, without
    /// going through them all, `spans(inRows:)`.
    public private(set) var spans: RowSpans = []
    /// In row mode, whether where some row ends depends on bytes after it (`RowScan.readsPastEnds`), such as a CSV
    /// quote never closed: those rows, copied elsewhere, may read otherwise, so a save then scans again
    /// (`LineFileWriter.Output.needsRescan`).
    public private(set) var readsPastEnds = false

    public init(file: LineFile) {
        self.init(file: file, scanner: nil)
    }

    /// An empty list to scan, in row mode when given a scanner.
    public init(file: LineFile, scanner: (any RowScanner)?) {
        self.file = file
        self.scanner = scanner
        starts = [UInt32(file.bodyStart)]
        scanned = file.bodyStart
        endings = []
    }

    /// A complete list from line starts already known, such as those `LineFileWriter` returns, with the kinds of line
    /// break, if known, and in row mode the rows that span several file lines, and whether some row's end depends
    /// on bytes after it (none in a file written without `LineFileWriter.Output.needsRescan`).
    public init(file: LineFile, starts: ContiguousArray<UInt32>, endings: LineEndings? = nil, spans: RowSpans = [],
                scanner: (any RowScanner)? = nil, readsPastEnds: Bool = false) {
        precondition(starts.first.map { Int($0) == file.bodyStart } ?? false, "Line starts must begin at the body.")
        precondition(Int(starts[starts.count - 1]) <= file.data.count, "Line starts must be within the file.")
        self.file = file
        self.scanner = scanner
        self.starts = starts
        scanned = file.data.count
        self.endings = endings
        self.spans = spans
        self.readsPastEnds = readsPastEnds
    }

    /// Whether the whole file has been scanned, so `count` includes a last line without a break.
    public var isComplete: Bool { scanned >= file.data.count }

    /// Adds line breaks found up to `end`, such as by a scan in the background.
    /// The breaks must be in order, after the lines already found, and no later than `end`.
    public mutating func add(_ breaks: [UInt32], through end: Int) {
        add(breaks, endings: nil, through: end)
    }

    /// Adds line breaks found up to `end` and the kinds of ending they are (`LineFile.lineBreaksAndEndings(in:)`), or
    /// nil when not known, which leaves the list's unknown.
    public mutating func add(_ breaks: [UInt32], endings: LineEndings?, through end: Int) {
        if let endings { self.endings?.formUnion(endings) } else { self.endings = nil }
        precondition(zip(breaks, breaks.dropFirst()).allSatisfy { $0 < $1 }, "Line breaks must be in order.")
        precondition(breaks.first.map { $0 > starts[starts.count - 1] } ?? true, "Line breaks must follow the lines already found.")
        precondition(breaks.last.map { Int($0) <= end } ?? true, "Line breaks must be no later than the end of the scan.")
        starts.append(contentsOf: breaks)
        scanned = max(scanned, min(end, file.data.count))
    }

    /// Adds the rows a row scanner found from where scanning had got, the start of the last row found so far, which
    /// must be the scan's `start`.
    public mutating func add(_ scan: RowScan) {
        precondition(scan.start == Int(starts[starts.count - 1]), "A scan must start at the last row found so far.")
        precondition(zip(scan.starts, scan.starts.dropFirst()).allSatisfy { $0 < $1 }, "Line breaks must be in order.")
        precondition(scan.starts.first.map { $0 > starts[starts.count - 1] } ?? true,
                     "Line breaks must follow the lines already found.")
        precondition(scan.starts.last.map { Int($0) <= scan.end } ?? true,
                     "Line breaks must be no later than the end of the scan.")
        self.endings?.formUnion(scan.endings)
        readsPastEnds = readsPastEnds || scan.readsPastEnds
        let first = starts.count - 1   // the row the scan started at
        for span in scan.spans { spans.append(RowSpan(row: span.row + first, extraLines: span.extraLines)) }
        starts.append(contentsOf: scan.starts)
        scanned = max(scanned, min(scan.end, file.data.count))
    }

    /// Scans the next `length` bytes, on the calling thread. False when there was nothing left to scan. In row mode,
    /// reads past them to the end of the last row that starts in them.
    /// For synchronous callers, such as tests: the record list scans in the background, with
    /// `LineFile.lineBreaksAndEndings(in:)` and `add(_:endings:through:)`, or in row mode with the scanner and
    /// `add(_:)`.
    @discardableResult
    public mutating func scan(next length: Int) -> Bool {
        precondition(length > 0, "Scan at least one byte.")
        guard !isComplete else { return false }
        let end = min(scanned + length, file.data.count)
        if let scanner {
            let from = scanned
            let scan = file.data.withUnsafeBytes { scanner.scanRows(in: $0, from: from, until: end) }
            add(scan)
        } else {
            let (breaks, endings) = file.lineBreaksAndEndings(in: scanned..<end)
            add(breaks, endings: endings, through: end)
        }
        return true
    }

    /// Scans the rest of the file, `LineFile.chunkSize` bytes at a time, on the calling thread.
    /// For synchronous callers; the record list scans in the background, as `scan(next:)` says.
    public mutating func scanAll() {
        while scan(next: LineFile.chunkSize) {}
    }

    /// Rows: every line ended by a break. Once scanning is done, also a last line without one,
    /// but not the empty line after a final break.
    public var count: Int {
        guard isComplete else { return starts.count - 1 }
        return Int(starts[starts.count - 1]) == file.data.count ? starts.count - 1 : starts.count
    }

    /// The bytes of a row, without its `\n` or a `\r` before that, or in row mode a lone `\r` that ends it. A `\r` at
    /// the end of a last line without a `\n` is kept.
    public func byteRange(ofLine line: Int) -> Range<Int> {
        let start = Int(starts[line])
        guard line + 1 < starts.count else { return start..<file.data.count }
        var end = Int(starts[line + 1])
        if end > start, file.data[end - 1] == 0x0A {
            end -= 1
            if end > start, file.data[end - 1] == 0x0D { end -= 1 }
        } else if end > start, file.data[end - 1] == 0x0D {
            end -= 1
        }
        return start..<end
    }

    /// Whether text ending in a carriage return, written in place of a row, reads back as it is: the row's line
    /// ending is CRLF, or it has none, being the last row. Before a bare LF the carriage return would join the ending.
    public func keepsCarriageReturn(ofLine line: Int) -> Bool {
        let end = line + 1 < starts.count ? Int(starts[line + 1]) : file.data.count
        let ending = end - byteRange(ofLine: line).upperBound
        return ending == 0 || ending == 2
    }

    /// The text of a row, as in `byteRange(ofLine:)`. Invalid UTF-8 becomes U+FFFD.
    public func text(ofLine line: Int) -> String {
        String(decoding: file.data[byteRange(ofLine: line)], as: UTF8.self)
    }

    /// The file line, from 0, where a row starts.
    public func fileLine(ofRow row: Int) -> Int {
        row + spans.lineBreaks(before: spans.firstIndex(atOrAfterRow: row))
    }

    /// The row holding a file line, from 0. Past the last row, the row it would be.
    public func row(containingFileLine line: Int) -> Int {
        let low = spans.count(startingAtOrBeforeFileLine: line)
        guard low > 0 else { return line }
        let span = spans[low - 1]
        let first = span.row + spans.lineBreaks(before: low - 1)
        if line <= first + span.extraLines { return span.row }
        return line - spans.lineBreaks(before: low)
    }

    /// The spans of rows in `range`, read in place.
    public func spans(inRows range: Range<Int>) -> Slice<RowSpans> {
        spans.spans(inRows: range)
    }

    /// The line breaks inside rows `range`.
    public func extraLines(inRows range: Range<Int>) -> Int {
        fileLine(ofRow: range.upperBound) - range.upperBound - (fileLine(ofRow: range.lowerBound) - range.lowerBound)
    }
}

extension LineList: Equatable {
    /// The same mapped file, scanned as far, by equal row scanners or neither, so into the same rows. Doesn't compare
    /// every start: the same file scanned as far with the same scanner finds the same ones.
    public static func == (a: LineList, b: LineList) -> Bool {
        guard a.file.id == b.file.id, a.starts.count == b.starts.count, a.scanned == b.scanned,
              a.starts[a.starts.count - 1] == b.starts[b.starts.count - 1] else { return false }
        return a.scansAlike(b)
    }

    /// Whether the two lists find rows alike: both with equal row scanners, or neither with one.
    public func scansAlike(_ other: LineList) -> Bool { scansAlike(scanner: other.scanner) }

    /// Whether the list finds rows as `scanner` does: with an equal row scanner, or neither with one.
    func scansAlike(scanner other: (any RowScanner)?) -> Bool {
        switch (scanner, other) {
        case (nil, nil): return true
        case let (one?, other?): return one.isEqual(to: other)
        default: return false
        }
    }
}

extension LineList {
    /// The bytes that end a row: `\n`, `\r\n`, in row mode a lone `\r`, or none for a last row without a break.
    public func ending(ofLine line: Int) -> Data {
        let end = line + 1 < starts.count ? Int(starts[line + 1]) : file.data.count
        return file.data[byteRange(ofLine: line).upperBound..<end]
    }

    /// The kind of ending a row has, as `ending(ofLine:)` gives it, read in place: CRLF, LF, in row mode a lone CR, or
    /// nil for none.
    func endingKind(ofLine line: Int) -> LineEndings? {
        guard line + 1 < starts.count else { return nil }
        let start = Int(starts[line]), end = Int(starts[line + 1])
        let data = file.data
        guard end > start else { return nil }
        switch data[end - 1] {
        case 0x0D: return .cr
        case 0x0A: return end - 2 >= start && data[end - 2] == 0x0D ? .crlf : .lf
        default: return nil
        }
    }

    /// The line ending new lines get: the first row's, `\r\n`, `\n` or in row mode a lone `\r`, so that in a file whose
    /// rows all end alike (`hasOneLineEnding`) new rows end so too; `\n` when the first row has none.
    public var defaultEnding: Data {
        let first = count > 0 ? ending(ofLine: 0) : Data()
        return first.isEmpty ? Data("\n".utf8) : Data(first)
    }

    /// Whether the file ends with a line break, for a complete list.
    public var endsWithBreak: Bool { starts.count > 1 && Int(starts[starts.count - 1]) == file.data.count }
}

/// The kinds of line break a file holds: a `\n` alone, one after a `\r`, and in row mode a lone `\r`.
public struct LineEndings: OptionSet, Sendable, Hashable {
    public let rawValue: UInt8
    public init(rawValue: UInt8) { self.rawValue = rawValue }
    public static let lf = LineEndings(rawValue: 1)
    public static let crlf = LineEndings(rawValue: 2)
    public static let cr = LineEndings(rawValue: 4)

    /// The kind of an ending written: CRLF for `\r\n`, CR for a lone `\r`, LF for `\n` (and for none).
    init(of ending: Data) {
        if ending.count == 2 { self = .crlf } else if ending.count == 1, ending.first == 0x0D { self = .cr } else { self = .lf }
    }
}

/// Whether the line breaks of mapped files whose list doesn't know them are all alike, by file id, worked out once
/// (`LineList.hasOneLineEnding`).
private let oneLineEnding = Mutex<[UUID: Bool]>([:])

extension LineList {
    /// Whether every line break of the file is the same, all LF, all CRLF, or in row mode all lone CR, so that new
    /// text, which gets the ending of the first line (`defaultEnding`), is written as the file's lines are, and the
    /// first line of a file saved from it has that ending too. From the endings noted while scanning or writing; for a
    /// list made without them, read once per file. For a complete list.
    public var hasOneLineEnding: Bool {
        precondition(isComplete, "Read the line endings once the file is scanned.")
        if let endings { return endings.rawValue.nonzeroBitCount <= 1 }
        if let known = oneLineEnding.withLock({ $0[file.id] }) { return known }
        let found = file.data.withUnsafeBytes { raw -> Bool in
            var kind: LineEndings?
            for index in 1..<starts.count {
                let newline = Int(starts[index]) - 1
                let found: LineEndings = raw[newline] != 0x0A ? .cr   // in row mode, a row may end in a lone CR
                    : newline > 0 && raw[newline - 1] == 0x0D ? .crlf : .lf
                if let kind, kind != found { return false }
                kind = found
            }
            return true
        }
        oneLineEnding.withLock { $0[file.id] = found }
        return found
    }
}
