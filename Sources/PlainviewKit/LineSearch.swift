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
    /// Matching lines in order. `isCancelled` is asked every 1,000 lines.
    public static func lines(containing query: String, in lines: LineList,
                             isCancelled: () -> Bool = { false }) -> [LineMatch] {
        guard !query.isEmpty else { return [] }
        var found: [LineMatch] = []
        for line in 0..<lines.count {
            if line % 1000 == 0, isCancelled() { break }
            let text = lines.text(ofLine: line)
            if let match = text.range(of: query, options: .caseInsensitive) {
                found.append(LineMatch(line: line, range: NSRange(match, in: text)))
            }
        }
        return found
    }
}
