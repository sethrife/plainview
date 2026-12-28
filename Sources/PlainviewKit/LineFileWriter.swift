import Foundation

/// Writes a `LineList` read through its `LineEdits` to a new file: runs of lines read from a file are copied as
/// they are, in one piece each, so line endings, a byte order mark and even invalid bytes survive; lines of new
/// text are written as UTF-8 with the line ending of the line they replaced, or the file's.
public enum LineFileWriter {
    /// Small pieces are gathered up to this size before they are written; larger copies are written straight from the map.
    static let bufferSize = 1 << 20

    /// What `write(_:edits:to:)` wrote.
    public struct Output: Sendable, Equatable {
        /// The line starts of the new file, as a scan would find them.
        public let starts: ContiguousArray<UInt32>
        /// The new file's size in bytes. A file mapped later with another size has changed since.
        public let size: Int
        /// The kinds of line break in the new file, as a scan would find them, if known.
        public let endings: LineEndings?
        /// The digest of the lines written, as `LineDocument.digest(isCancelled:)` reads them back, when the writer
        /// worked it out: `LineTransform` does, a save doesn't.
        public let digest: LineDigest?
        /// In row mode (`LineList.scanner`), the new file's rows that span several file lines, sorted, as a scan would
        /// find them when the scanner reads each row written as one; nil for a list without a scanner.
        public let spans: RowSpans?
        /// In row mode, whether `starts`, `endings` and `spans` may differ from what a scan of the new file finds, so
        /// the new file must be scanned again with the list's scanner before its list is used: when a row written
        /// may end where the bytes after it decide, being copied from a list some of whose rows do
        /// (`LineList.readsPastEnds`), such as a CSV quote never closed, which a quote written after it can close;
        /// when rows are copied from a list scanned by another scanner, or none (`LineList.scansAlike(_:)`); or
        /// when a row of new text doesn't read on its own as exactly one such row. False without a scanner.
        public let needsRescan: Bool

        public init(starts: ContiguousArray<UInt32>, size: Int, endings: LineEndings? = nil, digest: LineDigest? = nil,
                    spans: RowSpans? = nil, needsRescan: Bool = false) {
            self.starts = starts
            self.size = size
            self.endings = endings
            self.digest = digest
            self.spans = spans
            self.needsRescan = needsRescan
        }
    }

    /// Writes the document to `url`, replacing any file there, and returns the line starts and size of the new file,
    /// as a scan would find them, so it needs no scan. `lines` must be complete. Throws `LineFile.Failure.tooLarge` when
    /// the result would reach 4 GB. A write that fails may leave part of the file at `url`: write somewhere temporary.
    ///
    /// Line endings: lines read from a file are copied with theirs, byte for byte. A changed line gets the ending of
    /// the file line it replaced. A line that ends up with none but has a line after it gets the file's ending
    /// (`LineList.defaultEnding`), and so do added lines, the last one included; CRLF where such a line ends in a
    /// carriage return, which an LF would turn into the line's ending, so `x\r` is written as `x\r\r\n` and reads
    /// back as `x\r`, and the same for a changed line ending in one before an LF ending of its own, which
    /// `LineEdits.set(line:to:)` allows. A changed last line without a break keeps none, unless it is empty, which
    /// without an ending would be no line at all: it gets the file's ending, so the file keeps every line of the
    /// document, and "a\nb" with line 1 emptied is written as "a\n\n".
    ///
    /// In row mode (`LineList.scanner`), rows may hold line breaks and end in a lone CR, and the output carries the new
    /// file's spans: those of rows copied, and the line breaks inside new text as the scanner reads it. An LF that would
    /// follow a CR written just before, such as an empty row's after a row ending in a lone CR, is written as CRLF, so
    /// the two don't read as one ending; where it begins rows copied, a CR goes before it. Where rows may not read
    /// back as written, the output says to scan the new file again (`Output.needsRescan`).
    public static func write(_ lines: LineList, edits: LineEdits, to url: URL) throws -> Output {
        precondition(lines.isComplete, "Write a list once it has been scanned.")
        guard FileManager.default.createFile(atPath: url.path, contents: nil) else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: url.path])
        }
        let handle = try FileHandle(forWritingTo: url)
        var isClosed = false
        defer { if !isClosed { try? handle.close() } }   // after an error

        let ending = lines.defaultEnding
        let crlf = Data("\r\n".utf8)
        var starts = ContiguousArray<UInt32>([UInt32(lines.file.bodyStart)])
        var endings: LineEndings = []
        starts.reserveCapacity(edits.count(in: lines) + 1)
        let scanner = lines.scanner
        let isRowMode = scanner != nil
        var spans = RowSpans()
        var needsRescan = false
        var written = 0   // bytes written so far, buffered ones included
        var lastIsCR = false   // whether the last byte written is a carriage return
        var buffer = Data()
        buffer.reserveCapacity(bufferSize)

        func flush() throws {
            guard !buffer.isEmpty else { return }
            try handle.write(contentsOf: buffer)
            buffer.removeAll(keepingCapacity: true)
        }
        /// Adds bytes, failing before the file would reach 4 GB. A slice of the map isn't copied unless it is small.
        func put<Bytes: DataProtocol>(_ bytes: Bytes) throws {
            guard written + bytes.count < Int(UInt32.max) else { throw LineFile.Failure.tooLarge }
            written += bytes.count
            if let last = bytes.last { lastIsCR = last == 0x0D }
            if bytes.count >= bufferSize {
                try flush()
                try handle.write(contentsOf: bytes)
            } else {
                if buffer.count + bytes.count > bufferSize { try flush() }
                buffer.append(contentsOf: bytes)
            }
        }
        /// Whether the last line written has no ending yet, and the ending it gets if it ends the file, if any.
        var isOpen = false
        var endingAtEnd: Data?
        /// Ends the open line with `lineEnding`, or CRLF after a carriage return, which would join an LF: the line's
        /// own, or in row mode, for an empty row, a lone CR ending the row before.
        func close(with lineEnding: Data) throws {
            let end = lastIsCR ? crlf : lineEnding
            try put(end)
            endings.insert(LineEndings(of: end))
            starts.append(UInt32(written))
            isOpen = false
        }
        /// Gives the last line written the file's ending, as a line follows it.
        func endOpenLine() throws {
            if isOpen { try close(with: ending) }
        }
        /// Adds the spans of `list`'s rows in `range`, the first of them written as row `first`.
        func appendSpans(of list: LineList, in range: Range<Int>, at first: Int) {
            for span in list.spans(inRows: range) {
                spans.append(RowSpan(row: span.row - range.lowerBound + first, extraLines: span.extraLines))
            }
        }

        try put(lines.file.data[0..<lines.file.bodyStart])   // the byte order mark, if any
        for segment in edits.segments(in: lines) {
            switch segment {
            case .lines(let list, let range):
                // Copied in one piece with their endings, a list keeping a start after every `\n`: the range's last
                // line has an ending when a start follows it.
                guard !range.isEmpty else { continue }
                try endOpenLine()
                let data = list.file.data
                let from = Int(list.starts[range.lowerBound])
                let hasEnding = range.upperBound < list.starts.count
                let to = hasEnding ? Int(list.starts[range.upperBound]) : data.count
                // Before working out the starts, which past 4 GB don't fit in 4 bytes.
                guard written + (to - from) < Int(UInt32.max) else { throw LineFile.Failure.tooLarge }
                // In row mode, an empty first row's LF after a lone CR would join it: a CR before makes it a CRLF.
                let joinsCR = lastIsCR && to > from && data[from] == 0x0A
                if joinsCR { try put(Data([0x0D])) }
                let delta = written - from
                if isRowMode {
                    appendSpans(of: list, in: range, at: starts.count - 1)   // before the copied starts
                    // Rows another scanner found may not be rows to this one, such as after a separator change.
                    if list.readsPastEnds || !list.scansAlike(lines) { needsRescan = true }
                }
                // The copied lines' endings: the byte before each line feed, which is the copied line's own, or the
                // line feed before for an empty one, here as there; in row mode, a lone CR.
                list.starts.withUnsafeBufferPointer { old in
                    data.withUnsafeBytes { bytes in
                        for line in range where line + 1 < old.count {
                            starts.append(UInt32(Int(old[line + 1]) + delta))
                            let newline = Int(old[line + 1]) - 1
                            endings.insert(line == range.lowerBound && joinsCR ? .crlf : bytes[newline] == 0x0D ? .cr
                                           : newline > 0 && bytes[newline - 1] == 0x0D ? .crlf : .lf)
                        }
                    }
                }
                if to > from { try put(data[from..<to]) }
                isOpen = !hasEnding
                endingAtEnd = nil
            case .text(let text, let origin):
                try endOpenLine()
                let bytes = Data(text.utf8)
                if let scanner {
                    let extra = bytes.withUnsafeBytes { scanner.lineBreaks(inOneRow: $0) } ?? {
                        needsRescan = true
                        return LineBreakCount.in(text)
                    }()
                    if extra > 0 { spans.append(RowSpan(row: starts.count - 1, extraLines: extra)) }
                }
                try put(bytes)
                let own = origin.map { let (list, at) = $0.place(in: lines); return list.ending(ofLine: at) } ?? Data()
                isOpen = true
                if own.isEmpty {
                    // An empty line needs an ending to be a line at all.
                    endingAtEnd = origin == nil || text.isEmpty ? ending : nil
                } else {
                    try close(with: own)
                }
            }
        }
        if isOpen, let endingAtEnd { try close(with: endingAtEnd) }
        try flush()
        isClosed = true
        try handle.close()
        return Output(starts: starts, size: written, endings: endings, spans: isRowMode ? spans : nil,
                      needsRescan: needsRescan)
    }
}
