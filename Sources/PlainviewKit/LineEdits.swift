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
    /// The text can't hold a line feed, nor end in a carriage return, which would join the line ending written
    /// after it; text equal to `original` may, as writing a line's own text back gives the same bytes.
    public mutating func replace(line: Int, with text: String, original: String) {
        precondition(line >= 0, "Lines start at 0.")
        if text == original {
            replaced[line] = nil
            return
        }
        Self.checkLine(text, mayEndInCR: false)
        replaced[line] = text
    }

    /// Records a replacement even when it equals the line's text in the file, such as the saved line of an expanded
    /// record in a save's snapshot, so it wins over the file. The text can't hold a line feed. It may end in a carriage
    /// return, as an unchanged record's own text can (`x\r` from `x\r\r\n`); before an LF ending it would read back
    /// without it.
    public mutating func set(line: Int, to text: String) {
        precondition(line >= 0, "Lines start at 0.")
        Self.checkLine(text, mayEndInCR: true)
        replaced[line] = text
    }

    /// Removes any change to a line, whatever its text, such as a change left behind once its text is on disk.
    public mutating func removeChange(line: Int) {
        replaced[line] = nil
    }

    private static func checkLine(_ text: String, mayEndInCR: Bool) {
        precondition(!text.utf8.contains(0x0A), "A line can't hold a line break.")
        precondition(mayEndInCR || text.utf8.last != 0x0D, "A line can't end in a carriage return.")
    }

    /// The changes left once `saved` has been written from `old`: those made or changed since. Changes are kept
    /// relative to the file, so a line the user changed back to `old`'s text during the save, which has no entry,
    /// gets `old`'s text as an entry: the new file holds the saved text instead.
    public func removing(_ saved: LineEdits, writtenFrom old: LineList) -> LineEdits {
        var left = self
        for (line, text) in saved.replaced {
            switch left.replaced[line] {
            case text?: left.replaced[line] = nil
            case nil:
                // Not for a line past the end, which wasn't written, nor one the file already held as saved.
                guard line < old.count else { break }
                let original = old.text(ofLine: line)
                if original != text { left.replaced[line] = original }
            default: break   // changed again during the save
            }
        }
        return left
    }
}
