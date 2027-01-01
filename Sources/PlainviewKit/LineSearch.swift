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

/// Finds lines of a `LineList`, read through its `LineEdits`, containing what Find looks for.
public enum LineSearch {
    /// Matching lines of the document, `lines` read through `edits`, in order, at most `limit` of them.
    /// `isCancelled` is asked every 1,000 lines.
    public static func lines(containing query: FindQuery, in lines: LineList, edits: LineEdits = LineEdits(),
                             limit: Int = 100_000, isCancelled: () -> Bool = { false }) -> [LineMatch] {
        guard !query.text.isEmpty, limit > 0 else { return [] }
        // An ASCII query can only match a line that holds its bytes, ignoring the case of A–Z unless it matches case,
        // or one of the few letters that fold to ASCII, of which some are also the same letter to String, such as "K".
        let ascii: [UInt8]? = query.text.utf8.allSatisfy { $0 < 0x80 }
            ? query.text.utf8.map { query.matchesCase ? $0 : fold($0) } : nil
        var found: [LineMatch] = []
        var line = 0   // the document's line
        var isDone = false
        func add(_ match: LineMatch) {
            found.append(match)
            if found.count >= limit { isDone = true }
        }
        for segment in edits.segments(in: lines) where !isDone {
            switch segment {
            case .text(let text, _):
                if line % 1000 == 0, isCancelled() { isDone = true; break }
                if let match = query.firstMatch(in: text) {
                    add(LineMatch(line: line, range: NSRange(match, in: text)))
                }
                line += 1
            case .lines(let list, let range):
                list.file.data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
                    for fileLine in range where !isDone {
                        let at = line + fileLine - range.lowerBound
                        if at % 1000 == 0, isCancelled() { isDone = true; return }
                        let bytes = UnsafeRawBufferPointer(rebasing: raw[list.byteRange(ofLine: fileLine)])
                        if let ascii {
                            let start = firstIndex(of: ascii, in: bytes, matchesCase: query.matchesCase, wholeWords: query.wholeWords)
                            if isASCII(bytes) {
                                // In ASCII a byte is a UTF-16 unit and a character, and only A–Z have another case,
                                // so the first place the bytes match is String's match.
                                if let start { add(LineMatch(line: at, range: NSRange(location: start, length: ascii.count))) }
                                continue
                            }
                            if start == nil, !mayFoldToASCII(bytes) { continue }
                        }
                        // String's search, not NSString's, though it is several times faster: they differ around marks
                        // and joiners after ASCII, and for letters that fold to more than one, such as ᾳ, ﬆ and Å, even
                        // without marks. The prefilter above is exact for String's.
                        let text = String(decoding: bytes, as: UTF8.self)
                        if let match = query.firstMatch(in: text) {
                            add(LineMatch(line: at, range: NSRange(match, in: text)))
                        }
                    }
                }
                line += range.count
            }
        }
        return found
    }

    /// The same for plain text, ignoring case.
    public static func lines(containing text: String, in lines: LineList, edits: LineEdits = LineEdits(),
                             limit: Int = 100_000, isCancelled: () -> Bool = { false }) -> [LineMatch] {
        self.lines(containing: FindQuery(text), in: lines, edits: edits, limit: limit, isCancelled: isCancelled)
    }

    /// Lowercases A–Z and leaves every other byte alone.
    private static func fold(_ byte: UInt8) -> UInt8 { byte &- 0x41 < 26 ? byte | 0x20 : byte }

    /// Where `bytes` first contain `query`, or nil: ignoring the case of A–Z, with `query` folded, unless `matchesCase`,
    /// and with `wholeWords` only without part of a word next to it, as far as ASCII tells.
    private static func firstIndex(of query: [UInt8], in bytes: UnsafeRawBufferPointer, matchesCase: Bool,
                                   wholeWords: Bool) -> Int? {
        guard let base = bytes.baseAddress, bytes.count >= query.count else { return nil }
        let end = bytes.count - query.count + 1   // just after the last place a match can start
        let lower = query[0]
        let upper = !matchesCase && lower &- 0x61 < 26 ? lower ^ 0x20 : lower
        let startsWord = wholeWords && FindQuery.isWordPart(lower), endsWord = wholeWords && FindQuery.isWordPart(query[query.count - 1])
        func isWhole(_ start: Int) -> Bool {
            if startsWord, start > 0, FindQuery.isWordPart(bytes[start - 1]) { return false }
            let after = start + query.count
            return !(endsWord && after < bytes.count && FindQuery.isWordPart(bytes[after]))
        }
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
            while index < query.count, (matchesCase ? bytes[start + index] : fold(bytes[start + index])) == query[index] { index += 1 }
            if index == query.count, isWhole(start) { return start }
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
