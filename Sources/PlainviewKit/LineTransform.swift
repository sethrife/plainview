import Foundation

/// Writes a document's lines through a change to each, such as Format or Sort Keys, to a new file.
public enum LineTransform {
    /// The first line `change` refused: its line in the document, and the problem, its message starting "Line N: ".
    public struct Failure: Error, Sendable, Equatable {
        public let line: Int
        public let diagnostic: Diagnostic
    }

    /// Writes every line of `document` that isn't blank (`LineChecker.isBlank`) as `change` makes it, to `url`, and
    /// returns the new file's line starts and size. Lines end with the file's ending (`LineList.defaultEnding`); the
    /// last ends with one when the file did. A line ending in a carriage return gets CRLF in place of an LF, which
    /// would join it, as `LineFileWriter` writes it. The byte order mark stays. `change` must not return a line feed.
    ///
    /// Throws `Failure` for the first line `change` throws a `Diagnostic` for, `CancellationError` once `isCancelled`
    /// says so (asked every 1,000 lines), and `LineFile.Failure.tooLarge` past 4 GB. `progress` gets the share done,
    /// every `every` lines. Both are called on the calling thread; the lines between are changed on a large stack.
    /// A write that fails or is cancelled deletes what it wrote to `url`.
    public static func write(_ document: LineDocument, to url: URL, every: Int = 20_000,
                             progress: ((Double) -> Void)? = nil, isCancelled: () -> Bool = { false },
                             change: @escaping @Sendable (String) throws -> String) throws -> LineFileWriter.Output {
        precondition(document.lines.isComplete, "Change a list once it has been scanned.")
        precondition(every > 0, "Report progress every one line or more.")
        let count = document.count
        let state = try State(url: url, lines: document.lines, lineCount: count)
        do {
            var line = 0
            while line < count {
                if line % 1000 == 0, isCancelled() { throw CancellationError() }
                if line > 0, line % every == 0 { progress?(Double(line) / Double(count)) }
                // Up to the next line where one of the above is due.
                let first = line
                let end = min(count, (line / 1000 + 1) * 1000, (line / every + 1) * every)
                try withLargeStack { try state.write(first..<end, of: document, change: change) }
                line = end
            }
            return try state.finish(endsWithBreak: document.lines.endsWithBreak)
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
        let crlf = Data("\r\n".utf8)
        var starts: ContiguousArray<UInt32>
        /// Bytes written so far, buffered ones included.
        var written = 0
        var buffer = Data()
        /// Whether a line has been written, which the next one needs an ending before, and whether it ends in a
        /// carriage return, which an LF would join.
        var hasLine = false
        var lastEndsInCR = false
        var isClosed = false

        init(url: URL, lines: LineList, lineCount: Int) throws {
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
            starts = [UInt32(lines.file.bodyStart)]
            starts.reserveCapacity(lineCount + 1)   // at most, as blank lines go
            buffer.reserveCapacity(LineFileWriter.bufferSize)
            try put(lines.file.data[0..<lines.file.bodyStart])   // the byte order mark, if any
        }

        /// Adds bytes, failing before the file would reach 4 GB.
        func put(_ bytes: UnsafeBufferPointer<UInt8>) throws {
            guard written + bytes.count < Int(UInt32.max) else { throw LineFile.Failure.tooLarge }
            written += bytes.count
            if buffer.count + bytes.count > LineFileWriter.bufferSize { try flush() }
            buffer.append(bytes)
        }

        func put(_ bytes: Data) throws {
            try bytes.withUnsafeBytes { try put($0.bindMemory(to: UInt8.self)) }
        }

        func flush() throws {
            guard !buffer.isEmpty else { return }
            try handle.write(contentsOf: buffer)
            buffer.removeAll(keepingCapacity: true)
        }

        /// Ends the last line written with the file's ending, or CRLF after a carriage return.
        func endLine() throws {
            try put(lastEndsInCR ? crlf : ending)
            starts.append(UInt32(written))
        }

        func write(_ range: Range<Int>, of document: LineDocument, change: (String) throws -> String) throws {
            for line in range {
                let text = document.text(ofLine: line)
                guard !LineChecker.isBlank(text) else { continue }
                var new: String
                do {
                    new = try change(text)
                } catch let problem as Diagnostic {
                    throw Failure(line: line, diagnostic: Diagnostic(range: problem.range, severity: problem.severity,
                                                                    message: "Line \(line + 1): \(problem.message)"))
                }
                precondition(!new.utf8.contains(0x0A), "A changed line can't hold a line feed.")
                if hasLine { try endLine() }
                try new.withUTF8 { try put($0) }
                hasLine = true
                lastEndsInCR = new.utf8.last == 0x0D
            }
        }

        func finish(endsWithBreak: Bool) throws -> LineFileWriter.Output {
            if hasLine, endsWithBreak { try endLine() }
            try flush()
            isClosed = true
            try handle.close()
            return LineFileWriter.Output(starts: starts, size: written)
        }

        func close() {
            if !isClosed { try? handle.close() }
        }
    }
}
