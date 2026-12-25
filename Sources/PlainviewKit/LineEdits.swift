import Foundation

/// Changes to a `LineList`, by line. In this stage a change replaces a line's text; the number of lines never changes.
/// A value type, so undo can keep the value before a change.
public struct LineEdits: Sendable, Equatable {
    /// Replaced lines: the new text, without a line ending.
    public private(set) var replaced: [Int: String] = [:]

    public init() {}

    public var isEmpty: Bool { replaced.isEmpty }

    public func isChanged(_ line: Int) -> Bool { replaced[line] != nil }

    /// The changed lines in order.
    public var changedLines: [Int] { replaced.keys.sorted() }

    /// A line's text: its replacement, or the line as it is in the file.
    public func text(ofLine line: Int, in lines: LineList) -> String {
        replaced[line] ?? lines.text(ofLine: line)
    }

    /// Replaces a line. Text equal to the line's `original` (its text in the file) removes the change.
    public mutating func replace(line: Int, with text: String, original: String) {
        precondition(!text.contains("\n"), "A line can't hold a line break.")
        replaced[line] = text == original ? nil : text
    }

    /// The changes left once `saved` has been written: those made or changed since.
    public func removing(_ saved: LineEdits) -> LineEdits {
        var left = self
        for (line, text) in saved.replaced where left.replaced[line] == text { left.replaced[line] = nil }
        return left
    }
}
