import Foundation

/// Writes a `LineList` with its `LineEdits` to a new file: the byte ranges between changed lines are copied
/// as they are, so line endings, a byte order mark and even invalid bytes survive; changed lines are written
/// as UTF-8 with the line ending they had.
public enum LineFileWriter {
    /// Small pieces are gathered up to this size before they are written; larger copies are written straight from the map.
    static let bufferSize = 1 << 20

    /// What `write(_:edits:to:)` wrote.
    public struct Output: Sendable, Equatable {
        /// The line starts of the new file, as a scan would find them.
        public let starts: ContiguousArray<UInt32>
        /// The new file's size in bytes. A file mapped later with another size has changed since.
        public let size: Int
    }

    /// Writes to `url`, replacing any file there, and returns the line starts and size of the new file, so it needs no scan.
    /// `lines` must be complete. Throws `LineFile.Failure.tooLarge` when the result would reach 4 GB.
    ///
    /// A write that fails may leave part of the file at `url`, so write to a temporary place and move it.
    ///
    /// A last line without a line break that is changed to "" leaves nothing behind it, so the new file has one line
    /// fewer: "a\nb" with line 1 emptied is written as "a\n", and the starts returned say so, as a scan would.
    public static func write(_ lines: LineList, edits: LineEdits, to url: URL) throws -> Output {
        precondition(lines.isComplete, "Write a list once it has been scanned.")
        // Until it writes through segments, it writes line N of the document as line N of the file.
        assert(edits.isAligned, "Write only replaced lines: none deleted, added or read from another file.")
        let data = lines.file.data
        guard FileManager.default.createFile(atPath: url.path, contents: nil) else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: url.path])
        }
        let handle = try FileHandle(forWritingTo: url)
        var isClosed = false
        defer { if !isClosed { try? handle.close() } }   // after an error

        var starts = ContiguousArray<UInt32>()
        starts.reserveCapacity(lines.starts.count)
        var written = 0   // bytes written so far, buffered ones included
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
            if bytes.count >= bufferSize {
                try flush()
                try handle.write(contentsOf: bytes)
            } else {
                if buffer.count + bytes.count > bufferSize { try flush() }
                buffer.append(contentsOf: bytes)
            }
        }
        /// Copies the lines in `range` unchanged, with their line endings, and records where they start.
        func copy(_ range: Range<Int>) throws {
            guard !range.isEmpty else { return }
            let from = Int(lines.starts[range.lowerBound])
            let to = range.upperBound < lines.starts.count ? Int(lines.starts[range.upperBound]) : data.count
            // Before working out the starts, which past 4 GB don't fit in 4 bytes.
            guard written + (to - from) < Int(UInt32.max) else { throw LineFile.Failure.tooLarge }
            let delta = written - from
            lines.starts.withUnsafeBufferPointer { old in
                for line in range { starts.append(UInt32(Int(old[line]) + delta)) }
            }
            if to > from { try put(data[from..<to]) }
        }

        try put(data[0..<lines.file.bodyStart])   // the byte order mark, if any
        var next = 0
        for line in edits.changedLines where line < lines.count {
            try copy(next..<line)
            starts.append(UInt32(written))
            let text = lines.byteRange(ofLine: line)
            let end = line + 1 < lines.starts.count ? Int(lines.starts[line + 1]) : data.count
            try put(Data(edits.replacement(ofLine: line)!.utf8))
            if end > text.upperBound { try put(data[text.upperBound..<end]) }   // its line ending
            next = line + 1
        }
        // The rest, including the start of the empty line after a final line break, which the list also keeps.
        try copy(next..<lines.starts.count)
        try flush()
        isClosed = true
        try handle.close()
        return Output(starts: starts, size: written)
    }
}
