import Foundation

/// Writes a document's lines through a change to each, such as Format or Sort Keys, to a new file.
public enum LineTransform {
    /// The first line `change` refused: its line in the document, and the problem, its message starting "Line N: ".
    public struct Failure: Error, Sendable, Equatable {
        public let line: Int
        public let diagnostic: Diagnostic
    }

    /// The longest a block of lines runs before `isCancelled` is asked again, however long its lines take.
    static let blockTime = Duration.milliseconds(50)
    /// Progress is reported at least this often when lines are slow, and never more often than `progressFloor`.
    static let progressInterval = Duration.milliseconds(100)
    static let progressFloor = Duration.milliseconds(10)

    /// Writes every line of `document` that isn't blank (`isBlank`: `LineChecker.isBlank`, or the bundle's for CSV) as
    /// `change` makes it, to `url`, and returns the new file's line starts, size and the digest of its lines
    /// (`LineDigest`). Lines end with the file's ending (`LineList.defaultEnding`); the last ends with one when the
    /// document would as Save writes it
    /// (`LineDocument.endsWithBreak`). A line ending in a carriage return gets CRLF in place of an LF, which would join
    /// it, as `LineFileWriter` writes it. The byte order mark stays.
    ///
    /// Blocks the calling thread until done: call it off the main actor. The lines are changed in blocks on a large
    /// stack, each ending after `every` lines or 50 ms, whichever comes first. Between blocks, on the calling thread,
    /// `isCancelled` is asked, and `progress` gets the share done once `every` lines more are done or a tenth of a
    /// second has passed since it last did, but no more than a hundred times a second. Callers that update the window
    /// hop to the main actor themselves.
    ///
    /// Throws `Failure` for the first line that isn't valid UTF-8 ("Line N: Not valid UTF-8."), or that `change` throws
    /// a `Diagnostic` for or returns with a line feed,
    /// `CancellationError` once `isCancelled` says so, `LineFile.Failure.tooLarge` past 4 GB, and any other error
    /// `change` throws as it is. A write that fails or is cancelled deletes what it wrote to `url`.
    ///
    /// In row mode (`LineList.scanner`), rows may hold line breaks, before and after the change, which must keep each
    /// row one row as the scanner reads it. A row keeps the ending of the row it reads or replaced, a lone CR
    /// included; added rows, and a row without one that has a row after it, get the file's. An LF that would follow
    /// a CR written just before, such as an empty row's after a row ending in a lone CR, is written as CRLF, so the
    /// two don't read as one ending. The output carries the new file's spans (`LineFileWriter.Output.spans`), and a
    /// problem's "Line N" names the file line where its row starts. When a row written doesn't read on its own as
    /// exactly one row whose end depends on nothing after it, the output says to scan the new file again
    /// (`LineFileWriter.Output.needsRescan`); rows written as they were read from a list without such rows aren't
    /// read again.
    ///
    /// `scanner`, in row mode, is the one the new file's rows are found with, for its spans and whether a row written
    /// reads as one: the document's scanner when nil, as for Format; another for Convert Separator, whose rows are
    /// written with a new separator. A row is written as its list found it only when that list finds rows as
    /// `scanner` does. Without the document's scanner it is ignored.
    public static func write(_ document: LineDocument, to url: URL, every: Int = 20_000,
                             progress: ((Double) -> Void)? = nil, isCancelled: () -> Bool = { false },
                             isBlank: @escaping @Sendable (String) -> Bool = LineChecker.isBlank,
                             scanner: (any RowScanner)? = nil,
                             change: @escaping @Sendable (String) throws -> String) throws -> LineFileWriter.Output {
        precondition(document.lines.isComplete, "Change a list once it has been scanned.")
        precondition(every > 0, "Report progress every one line or more.")
        let count = document.count
        let state = try State(url: url, lines: document.lines, scanner: scanner, lineCount: count)
        do {
            try state.put(document.lines.file.data[0..<document.lines.file.bodyStart])   // the byte order mark, if any
            let clock = ContinuousClock()
            var reportedLine = 0
            var reportedAt: ContinuousClock.Instant?   // nil until progress is first reported
            let start = clock.now
            var line = 0
            while line < count {
                if isCancelled() { throw CancellationError() }
                if line > 0, let progress {
                    let now = clock.now
                    let since = now - (reportedAt ?? start)
                    let isDue = line / every > reportedLine / every || since >= progressInterval
                    if isDue, reportedAt == nil || since >= progressFloor {
                        progress(Double(line) / Double(count))
                        reportedLine = line
                        reportedAt = now
                    }
                }
                // Up to the next multiple of `every`, or until the block has run for `blockTime`.
                let first = line
                let end = min(count, (line / every + 1) * every)
                let deadline = clock.now + blockTime
                line = try withLargeStack {
                    try state.write(first..<end, until: deadline, of: document, isBlank: isBlank, change: change)
                }
            }
            return try state.finish(endsWithBreak: document.endsWithBreak)
        } catch {
            state.close()
            try? FileManager.default.removeItem(at: url)
            throw error
        }
    }

    /// The file being written. Safe to share because `withLargeStack` waits for the work it runs, so only one thread
    /// uses it at a time.
    private final class State: @unchecked Sendable {
        let handle: FileHandle
        let ending: Data
        let lf = Data("\n".utf8), crlf = Data("\r\n".utf8), cr = Data("\r".utf8)
        var starts: ContiguousArray<UInt32>
        var endings: LineEndings = []
        var digest = LineDigest()
        /// Bytes written so far, buffered ones included.
        var written = 0
        var buffer = Data()
        /// Whether a line has been written, which the next one needs an ending before, and whether the last byte
        /// written is a carriage return, which an LF would join: a line's own, or in row mode the lone CR ending the
        /// row before an empty one.
        var hasLine = false
        var lastIsCR = false
        var isClosed = false
        /// In row mode: the ending the last row written gets once a row follows it, or the file ends with one, and the
        /// spans of the rows written so far. `scanner` finds the new file's rows.
        let scanner: (any RowScanner)?
        let isRowMode: Bool
        var lastEnding: Data
        var spans = RowSpans()
        var needsRescan = false

        init(url: URL, lines: LineList, scanner newScanner: (any RowScanner)?, lineCount: Int) throws {
            guard FileManager.default.createFile(atPath: url.path, contents: nil) else {
                throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: url.path])
            }
            do {
                handle = try FileHandle(forWritingTo: url)
            } catch {
                try? FileManager.default.removeItem(at: url)
                throw error
            }
            ending = lines.defaultEnding
            lastEnding = ending
            isRowMode = lines.scanner != nil
            scanner = isRowMode ? newScanner ?? lines.scanner : nil
            starts = [UInt32(lines.file.bodyStart)]
            starts.reserveCapacity(lineCount + 1)   // at most, as blank lines go
            buffer.reserveCapacity(LineFileWriter.bufferSize)
        }

        /// Adds bytes, failing before the file would reach 4 GB. Pieces as large as the buffer are written as they
        /// are, so a huge line doesn't grow it for good.
        func put(_ bytes: UnsafeRawBufferPointer) throws {
            guard written + bytes.count < Int(UInt32.max) else { throw LineFile.Failure.tooLarge }
            written += bytes.count
            if let last = bytes.last { lastIsCR = last == 0x0D }
            if bytes.count >= LineFileWriter.bufferSize {
                try flush()
                try handle.write(contentsOf: bytes)
            } else {
                if buffer.count + bytes.count > LineFileWriter.bufferSize { try flush() }
                buffer.append(bytes.assumingMemoryBound(to: UInt8.self))
            }
        }

        func put(_ bytes: Data) throws {
            try bytes.withUnsafeBytes { try put($0) }
        }

        func flush() throws {
            guard !buffer.isEmpty else { return }
            try handle.write(contentsOf: buffer)
            buffer.removeAll(keepingCapacity: true)
        }

        /// Ends the last line written with the file's ending, or in row mode its own, or CRLF after a carriage return.
        func endLine() throws {
            let end = lastIsCR ? crlf : lastEnding
            try put(end)
            endings.insert(LineEndings(of: end))
            starts.append(UInt32(written))
        }

        /// Writes the lines in `range`, at least one, until `deadline`, and returns the line to go on from.
        func write(_ range: Range<Int>, until deadline: ContinuousClock.Instant, of document: LineDocument,
                   isBlank: (String) -> Bool, change: (String) throws -> String) throws -> Int {
            /// The number a problem names: the row's, or in row mode the file line where it starts, from 1.
            func number(_ line: Int) -> Int { (isRowMode ? document.fileLine(ofLine: line) : line) + 1 }
            for line in range {
                if line > range.lowerBound, ContinuousClock.now >= deadline { return line }
                // Changing a line whose bytes aren't valid UTF-8 would replace them with U+FFFD.
                guard var text = document.validText(ofLine: line) else {
                    throw Failure(line: line, diagnostic: Diagnostic(
                        range: NSRange(location: 0, length: document.text(ofLine: line).utf16.count),
                        message: "Line \(number(line)): Not valid UTF-8."))
                }
                guard !isBlank(text) else { continue }
                var new: String
                do {
                    new = try change(text)
                } catch let problem as Diagnostic {
                    throw Failure(line: line, diagnostic: Diagnostic(range: problem.range, severity: problem.severity,
                                                                    message: "Line \(number(line)): \(problem.message)"))
                }
                guard isRowMode || !new.utf8.contains(0x0A) else {
                    throw Failure(line: line, diagnostic: Diagnostic(
                        range: NSRange(location: 0, length: text.utf16.count),
                        message: "Line \(line + 1): The change made more than one line of it."))
                }
                if hasLine { try endLine() }
                // In row mode, a row read from a list and written as it was is the row the list found there.
                let place = isRowMode ? document.edits.place(ofLine: line, in: document.lines) : nil
                // Only where its list found rows as the new file's scanner does: not after a separator change.
                let kept = place.map { !$0.list.readsPastEnds && $0.list.scansAlike(scanner: scanner)
                    && Self.sameBytes(&new, &text) } ?? false
                if isRowMode { lastEnding = ownEnding(ofLine: line, at: place, in: document) ?? ending }
                try new.withUTF8 { bytes in
                    let bytes = UnsafeRawBufferPointer(bytes)
                    if let scanner {
                        let extra: Int
                        if kept, let place {
                            extra = place.list.extraLines(inRows: place.line..<place.line + 1)
                        } else if let inOne = scanner.lineBreaks(inOneRow: bytes) {
                            extra = inOne
                        } else {
                            needsRescan = true
                            extra = LineBreakCount.in(bytes)
                        }
                        if extra > 0 { spans.append(RowSpan(row: starts.count - 1, extraLines: extra)) }
                    }
                    try put(bytes)
                    digest.add(bytes)
                }
                hasLine = true
            }
            return range.upperBound
        }

        /// Whether two strings hold the same UTF-8 bytes, where `==` would also match canonically equivalent ones.
        static func sameBytes(_ a: inout String, _ b: inout String) -> Bool {
            a.withUTF8 { a in
                b.withUTF8 { b in a.count == b.count && (a.isEmpty || memcmp(a.baseAddress!, b.baseAddress!, a.count) == 0) }
            }
        }

        /// The ending of the file row a row reads (at `place`, if known) or replaced, or nil when it is new or that row
        /// has none: read in place, without copying it out of the file.
        func ownEnding(ofLine line: Int, at place: (list: LineList, line: Int)?, in document: LineDocument) -> Data? {
            let place = place ?? document.edits.place(ofLine: line, in: document.lines)
                ?? document.edits.origin(ofLine: line)?.place(in: document.lines)
            guard let place else { return nil }
            switch place.list.endingKind(ofLine: place.line) {
            case .crlf?: return crlf
            case .cr?: return cr
            case .lf?: return lf
            default: return nil
            }
        }

        func finish(endsWithBreak: Bool) throws -> LineFileWriter.Output {
            if hasLine, endsWithBreak { try endLine() }
            try flush()
            isClosed = true
            try handle.close()
            return LineFileWriter.Output(starts: starts, size: written, endings: endings, digest: digest,
                                         spans: isRowMode ? spans : nil, needsRescan: needsRescan)
        }

        func close() {
            if !isClosed { try? handle.close() }
        }
    }
}
