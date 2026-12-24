import Foundation

/// A file of lines, mapped into memory instead of read. Lines end at `\n`.
public struct LineFile: Sendable {
    public enum Failure: Error, Equatable {
        /// Line starts are kept in 4 bytes.
        case tooLarge
    }

    /// The whole file. Indices start at 0.
    public let data: Data
    /// Where the text starts, after a UTF-8 byte order mark.
    public let bodyStart: Int

    public init(contentsOf url: URL) throws {
        try self.init(data: Data(contentsOf: url, options: .alwaysMapped))
    }

    public init(data: Data) throws {
        guard data.count < Int(UInt32.max) else { throw Failure.tooLarge }
        self.data = data.startIndex == 0 ? data : Data(data)
        bodyStart = self.data.starts(with: [0xEF, 0xBB, 0xBF]) ? 3 : 0
    }

    /// The offset just after each `\n` in `range`, which is kept within the body.
    public func lineBreaks(in range: Range<Int>) -> [UInt32] {
        let lower = max(range.lowerBound, bodyStart)
        let upper = min(range.upperBound, data.count)
        guard lower < upper else { return [] }
        var found: [UInt32] = []
        data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            guard let base = raw.baseAddress else { return }
            var index = lower
            while index < upper, let hit = memchr(base + index, 0x0A, upper - index) {
                let offset = base.distance(to: UnsafeRawPointer(hit))
                found.append(UInt32(offset + 1))
                index = offset + 1
            }
        }
        return found
    }
}

/// The lines of a `LineFile` found so far. Scanning adds line breaks in chunks, here or elsewhere.
public struct LineList: Sendable {
    public let file: LineFile
    /// The start of every line found so far. The first is the start of the body.
    public private(set) var starts: ContiguousArray<UInt32>
    /// How far scanning has got, in bytes.
    public private(set) var scanned: Int

    public init(file: LineFile) {
        self.file = file
        starts = [UInt32(file.bodyStart)]
        scanned = file.bodyStart
    }

    public var isComplete: Bool { scanned >= file.data.count }

    /// Adds line breaks found up to `end`, such as by a scan in the background.
    public mutating func add(_ breaks: [UInt32], through end: Int) {
        starts.append(contentsOf: breaks)
        scanned = max(scanned, min(end, file.data.count))
    }

    /// Scans the next `length` bytes. False when there was nothing left to scan.
    @discardableResult
    public mutating func scan(next length: Int) -> Bool {
        guard !isComplete else { return false }
        let end = min(scanned + length, file.data.count)
        add(file.lineBreaks(in: scanned..<end), through: end)
        return true
    }

    public mutating func scanAll() {
        while scan(next: 4 << 20) {}
    }

    /// Rows: every line ended by a break. Once scanning is done, also a last line without one,
    /// but not the empty line after a final break.
    public var count: Int {
        guard isComplete else { return starts.count - 1 }
        return Int(starts[starts.count - 1]) == file.data.count ? starts.count - 1 : starts.count
    }

    /// The bytes of a row, without `\n` or a `\r` before it.
    public func byteRange(ofLine line: Int) -> Range<Int> {
        let start = Int(starts[line])
        var end = line + 1 < starts.count ? Int(starts[line + 1]) - 1 : file.data.count
        if end > start, file.data[end - 1] == 0x0D { end -= 1 }
        return start..<end
    }

    public func text(ofLine line: Int) -> String {
        String(decoding: file.data[byteRange(ofLine: line)], as: UTF8.self)
    }
}
