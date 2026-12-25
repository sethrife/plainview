import Foundation

/// A line that contains what was searched for, with the UTF-16 range of the first match in its text.
public struct LineMatch: Sendable, Equatable {
    public let line: Int
    public let range: NSRange

    public init(line: Int, range: NSRange) {
        self.line = line
        self.range = range
    }
}

/// Finds lines of a `LineList` containing a string, ignoring case.
public enum LineSearch {
    /// Matching lines in order, at most `limit` of them, reading changed lines from `edits`.
    /// `isCancelled` is asked every 1,000 lines.
    public static func lines(containing query: String, in lines: LineList, edits: LineEdits = LineEdits(),
                             limit: Int = 100_000, isCancelled: () -> Bool = { false }) -> [LineMatch] {
        guard !query.isEmpty, limit > 0 else { return [] }
        // Until it searches through segments, it reads line N of the document as line N of the file.
        assert(edits.isAligned, "Search only replaced lines: none deleted, added or read from another file.")
        // An ASCII query can only match a line that holds its bytes, ignoring the case of A–Z,
        // or one of the few letters that fold to ASCII.
        let folded: [UInt8]? = query.utf8.allSatisfy { $0 < 0x80 } ? query.utf8.map(fold) : nil
        var found: [LineMatch] = []
        // Changed lines in order, walked with a cursor, so unchanged lines pay one comparison.
        let changed = edits.changedLines
        var nextChanged = 0
        var nextChangedLine = changed.first ?? Int.max
        lines.file.data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            for line in 0..<lines.count {
                if line % 1000 == 0, isCancelled() { break }
                if line == nextChangedLine {
                    nextChanged += 1
                    nextChangedLine = nextChanged < changed.count ? changed[nextChanged] : Int.max
                    let text = edits.replacement(ofLine: line)!
                    guard let match = text.range(of: query, options: .caseInsensitive) else { continue }
                    found.append(LineMatch(line: line, range: NSRange(match, in: text)))
                    if found.count >= limit { break }
                    continue
                }
                let bytes = UnsafeRawBufferPointer(rebasing: raw[lines.byteRange(ofLine: line)])
                if let folded {
                    let start = firstIndex(of: folded, in: bytes)
                    if isASCII(bytes) {
                        // In ASCII a byte is a UTF-16 unit and a character, and only A–Z have another case,
                        // so the first place the bytes match is String's match.
                        guard let start else { continue }
                        found.append(LineMatch(line: line, range: NSRange(location: start, length: folded.count)))
                        if found.count >= limit { break }
                        continue
                    }
                    if start == nil, !mayFoldToASCII(bytes) { continue }
                }
                // String's search, not NSString's, though it is several times faster: they differ around marks
                // and joiners after ASCII, and for letters that fold to more than one, such as ᾳ, ﬆ and Å, even
                // without marks. The prefilter above is exact for String's.
                let text = String(decoding: bytes, as: UTF8.self)
                guard let match = text.range(of: query, options: .caseInsensitive) else { continue }
                found.append(LineMatch(line: line, range: NSRange(match, in: text)))
                if found.count >= limit { break }
            }
        }
        return found
    }

    /// Lowercases A–Z and leaves every other byte alone.
    private static func fold(_ byte: UInt8) -> UInt8 { byte &- 0x41 < 26 ? byte | 0x20 : byte }

    /// Where `bytes` first contain `query`, which is folded, ignoring the case of A–Z, or nil.
    private static func firstIndex(of query: [UInt8], in bytes: UnsafeRawBufferPointer) -> Int? {
        guard let base = bytes.baseAddress, bytes.count >= query.count else { return nil }
        let end = bytes.count - query.count + 1   // just after the last place a match can start
        let lower = query[0]
        let upper = lower &- 0x61 < 26 ? lower ^ 0x20 : lower
        /// The next `byte` at or after `start`, or `end`.
        func next(_ byte: UInt8, from start: Int) -> Int {
            guard start < end, let hit = memchr(base + start, Int32(byte), end - start) else { return end }
            return base.distance(to: UnsafeRawPointer(hit))
        }
        var (nextLower, nextUpper) = (next(lower, from: 0), lower == upper ? end : next(upper, from: 0))
        while true {
            let start = min(nextLower, nextUpper)
            guard start < end else { return nil }
            var index = 1
            while index < query.count, fold(bytes[start + index]) == query[index] { index += 1 }
            if index == query.count { return start }
            if start == nextLower { nextLower = next(lower, from: start + 1) }
            if start == nextUpper { nextUpper = next(upper, from: start + 1) }
        }
    }

    /// Whether every byte is ASCII, eight at a time.
    private static func isASCII(_ bytes: UnsafeRawBufferPointer) -> Bool {
        var index = 0
        while index + 8 <= bytes.count {
            if bytes.loadUnaligned(fromByteOffset: index, as: UInt64.self) & 0x8080_8080_8080_8080 != 0 { return false }
            index += 8
        }
        while index < bytes.count {
            if bytes[index] >= 0x80 { return false }
            index += 1
        }
        return true
    }

    /// Whether `bytes` hold a character that a case-insensitive search can match to ASCII without containing it:
    /// ß, İ, ŉ, ſ, ǰ, the Greek question mark, Ẋ to ẍ, ẖ to ẚ, ẞ, the Greek varia, the Kelvin sign and ﬀ to ﬆ.
    private static func mayFoldToASCII(_ bytes: UnsafeRawBufferPointer) -> Bool {
        var index = 0
        while index < bytes.count {
            let lead = bytes[index]
            index += 1
            guard lead >= 0xC3, index < bytes.count else { continue }
            let second = bytes[index]
            switch (lead, second) {
            case (0xC3, 0x9F), (0xC4, 0xB0), (0xC5, 0x89), (0xC5, 0xBF), (0xC7, 0xB0), (0xCD, 0xBE): return true
            case (0xE1, 0xBA), (0xE1, 0xBF), (0xE2, 0x84), (0xEF, 0xAC):
                guard index + 1 < bytes.count else { continue }
                switch (second, bytes[index + 1]) {
                case (0xBA, 0x8A...0x8D), (0xBA, 0x96...0x9A), (0xBA, 0x9E), (0xBF, 0xAF), (0x84, 0xAA), (0xAC, 0x80...0x86):
                    return true
                default: continue
                }
            default: continue
            }
        }
        return false
    }
}
