import Foundation

/// What Find looks for, and how: the one rule for the search of every line, the highlights, and expanded records.
public struct FindQuery: Sendable, Equatable {
    public var text: String
    /// Whether "ada" only finds "ada", not "Ada".
    public var matchesCase: Bool
    /// Whether "ada" only finds it as a word, not in "adapt". A word is letters, digits and "_", so an edge of the query
    /// that is anything else, such as the quotes of `"id"`, can have anything next to it.
    public var wholeWords: Bool

    public init(_ text: String, matchesCase: Bool = false, wholeWords: Bool = false) {
        self.text = text
        self.matchesCase = matchesCase
        self.wholeWords = wholeWords
    }

    /// The first place it is in `string`, at or after `start`.
    public func firstMatch(in string: String, from start: String.Index? = nil) -> Range<String.Index>? {
        guard !text.isEmpty else { return nil }
        var start = start ?? string.startIndex
        while start < string.endIndex,
              let match = string.range(of: text, options: matchesCase ? [] : .caseInsensitive, range: start..<string.endIndex),
              !match.isEmpty {
            if !wholeWords || Self.isWhole(match, in: string) { return match }
            start = string.index(after: match.lowerBound)
        }
        return nil
    }

    /// Every place it is in `string`, without overlaps.
    public func matches(in string: String) -> [Range<String.Index>] {
        var found: [Range<String.Index>] = []
        while let match = firstMatch(in: string, from: found.last?.upperBound) { found.append(match) }
        return found
    }

    private static func isWhole(_ match: Range<String.Index>, in string: String) -> Bool {
        let scalars = string.unicodeScalars
        let inside = scalars[match]
        if let first = inside.first, isWordPart(first) {
            // Past marks, such as accents, to what they are on.
            let before = scalars[..<match.lowerBound].last { !isMark($0) }
            if let before, isWordPart(before) { return false }
        }
        if let last = inside.last(where: { !isMark($0) }), isWordPart(last) {
            if let after = scalars[match.upperBound...].first, isWordPart(after) || isMark(after) { return false }
        }
        return true
    }

    private static func isWordPart(_ scalar: Unicode.Scalar) -> Bool {
        if scalar.isASCII { return isWordPart(UInt8(scalar.value)) }
        return scalar.properties.isAlphabetic || scalar.properties.numericType != nil
    }

    private static func isMark(_ scalar: Unicode.Scalar) -> Bool {
        guard !scalar.isASCII else { return false }
        switch scalar.properties.generalCategory {
        case .nonspacingMark, .spacingMark, .enclosingMark: return true
        default: return false
        }
    }

    /// The same for a byte, when it is ASCII: letters, digits and "_".
    static func isWordPart(_ byte: UInt8) -> Bool {
        (byte | 0x20) &- 0x61 < 26 || byte &- 0x30 < 10 || byte == 0x5F
    }
}
