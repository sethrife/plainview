import AppKit
import PlainviewKit

/// Colors one row of the record list.
enum RowText {
    /// Longer lines are cut, as the row cuts them anyway; this keeps parsing a huge record cheap.
    static let maxLength = 2000

    /// Colors `line`, cut to `maxLength`. `isCut` says the line is already the start of a longer one,
    /// so it ends in "…" even when it is shorter than that.
    static func attributed(_ line: String, isCut: Bool = false, grammar: Grammar?, font: NSFont) -> NSAttributedString {
        let tooLong = line.utf16.count > maxLength
        let isCut = isCut || tooLong
        let text = tooLong ? String(decoding: Array(line.utf16.prefix(maxLength)), as: UTF16.self) : line
        let result = NSMutableAttributedString(string: text, attributes: [.font: font, .foregroundColor: NSColor.textColor])
        if let grammar, let tree = SyntaxTree.parse(text, grammar: grammar) {
            for token in tree.tokens(in: NSRange(location: 0, length: result.length)) {
                result.addAttribute(.foregroundColor, value: TokenColors.color(for: token.kind), range: token.range)
            }
        }
        if isCut { result.append(NSAttributedString(string: "…", attributes: [.font: font, .foregroundColor: NSColor.secondaryLabelColor])) }
        return result
    }
}
