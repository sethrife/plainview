import Foundation

/// A collapsible region as a parser reports it, in UTF-16 offsets.
public struct FoldRange: Hashable, Sendable {
    /// Offset of the first character, such as `{`.
    public let start: Int
    /// Offset just past the last character, such as `}`.
    public let end: Int

    public init(start: Int, end: Int) {
        self.start = start
        self.end = end
    }
}

/// A collapsible region resolved to whole lines.
public struct Fold: Hashable, Sendable {
    /// Offset of the opening character. Identifies the fold.
    public internal(set) var id: Int
    public internal(set) var headerLine: Int
    /// The whole lines to hide when collapsed.
    public internal(set) var hiddenRange: NSRange
    /// Text drawn after the header line when collapsed, such as ` … },`.
    public let suffix: String

    /// Resolves parser ranges to folds, sorted by line, with at most one per header line.
    public static func resolve(_ ranges: [FoldRange], in text: String, lines: LineIndex) -> [Fold] {
        var longest: [Int: FoldRange] = [:]
        for range in ranges {
            let header = lines.line(at: range.start)
            guard lines.line(at: max(range.start, range.end - 1)) > header else { continue }
            if let known = longest[header], known.end >= range.end { continue }
            longest[header] = range
        }

        let string = text as NSString
        return longest.compactMap { header, range in
            let last = lines.line(at: range.end - 1)
            // A closing line that opens another fold, such as `}, {`, must stay visible.
            let keepsLastLine = longest[last] != nil
            let lastHidden = keepsLastLine ? last - 1 : last
            guard lastHidden > header else { return nil }

            let start = lines.range(ofLine: header + 1).location
            let hidden = NSRange(location: start, length: NSMaxRange(lines.range(ofLine: lastHidden)) - start)
            var suffix = " …"
            if !keepsLastLine {
                let closing = string.substring(with: lines.range(ofLine: last))
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if let first = closing.first, "}])".contains(first) { suffix += " " + closing }
            }
            return Fold(id: range.start, headerLine: header, hiddenRange: hidden, suffix: suffix)
        }
        .sorted { $0.headerLine < $1.headerLine }
    }
}
