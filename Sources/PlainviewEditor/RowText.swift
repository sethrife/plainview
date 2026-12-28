import AppKit
import PlainviewKit

/// Colors one row of the record list.
enum RowText {
    /// Longer lines are cut, as the row cuts them anyway; this keeps parsing a huge record cheap.
    static let maxLength = 2000
    /// What a line break inside a row shows as: `\n` and a lone `\r` as ↵, and a `\r` before `\n` as a zero-width
    /// space, so `\r\n` shows one arrow. One UTF-16 unit each, so the text keeps its length and ranges in it stay.
    static let lineBreakArrow: unichar = 0x21B5
    static let hiddenCarriageReturn: unichar = 0x200B

    /// Colors `line`, cut to `maxLength`. `isCut` says the line is already the start of a longer one,
    /// so it ends in "…" even when it is shorter than that. Without a grammar, `tokenizer` colors it, as the document's
    /// first row when `isFirstRow`. `showsLineBreaks`, for rows that can hold line breaks (row mode), shows them as
    /// arrows (`lineBreakArrow`), dimmed.
    static func attributed(_ line: String, isCut: Bool = false, grammar: Grammar?, tokenizer: (any Tokenizer)? = nil,
                           isFirstRow: Bool = false, showsLineBreaks: Bool = false, font: NSFont) -> NSAttributedString {
        let tooLong = line.utf16.count > maxLength
        let isCut = isCut || tooLong
        let text = tooLong ? String(decoding: Array(line.utf16.prefix(maxLength)), as: UTF16.self) : line
        let result = NSMutableAttributedString(string: text, attributes: [.font: font, .foregroundColor: NSColor.textColor])
        let length = result.length
        if let grammar {
            if let tree = SyntaxTree.parse(text, grammar: grammar) {
                for token in tree.tokens(in: NSRange(location: 0, length: length)) {
                    result.addAttribute(.foregroundColor, value: TokenColors.color(for: token.kind), range: token.range)
                }
            }
        } else if let tokenizer {
            for token in tokenizer.tokens(inRow: text, isFirst: isFirstRow) {
                let range = NSIntersectionRange(token.range, NSRange(location: 0, length: length))
                if range.length > 0 { result.addAttribute(.foregroundColor, value: TokenColors.color(for: token.kind), range: range) }
            }
        }
        if showsLineBreaks { showLineBreaks(in: result) }
        if isCut { result.append(NSAttributedString(string: "…", attributes: [.font: font, .foregroundColor: NSColor.secondaryLabelColor])) }
        return result
    }

    /// Every place `query` is in `text`, ignoring case, as Find finds it, without overlaps.
    static func matches(of query: String, in text: String) -> [NSRange] {
        guard !query.isEmpty else { return [] }
        var found: [NSRange] = []
        var start = text.startIndex
        while start < text.endIndex, let match = text.range(of: query, options: .caseInsensitive, range: start..<text.endIndex),
              !match.isEmpty {
            found.append(NSRange(match, in: text))
            start = match.upperBound
        }
        return found
    }

    /// What marks a match from Find. The find color is yellow in both appearances, so the match is black on it.
    static var matchAttributes: [NSAttributedString.Key: Any] {
        [.backgroundColor: NSColor.findHighlightColor, .foregroundColor: NSColor.black, .plainviewFindMatch: true]
    }

    /// The text of a row as VoiceOver reads it: each line break shown (`showLineBreaks`) as a space, `\r\n` as one.
    static func spoken(_ text: NSAttributedString) -> String {
        let string = text.string as NSString
        var spoken = ""
        text.enumerateAttribute(.plainviewLineBreak, in: NSRange(location: 0, length: text.length)) { mark, range, _ in
            guard mark != nil else { return spoken += string.substring(with: range) }
            let arrows = (range.location..<NSMaxRange(range)).count { string.character(at: $0) == lineBreakArrow }
            spoken += String(repeating: " ", count: arrows)
        }
        return spoken
    }

    /// Replaces the line breaks in `text` with what they show as, keeping its length, and marks them
    /// (`plainviewLineBreak`).
    private static func showLineBreaks(in text: NSMutableAttributedString) {
        let units = Array(text.string.utf16)
        guard units.contains(where: { $0 == 0x0A || $0 == 0x0D }) else { return }
        let dimmed = TokenColors.color(for: .comment)
        for (index, unit) in units.enumerated() where unit == 0x0A || unit == 0x0D {
            let shown = unit == 0x0D && index + 1 < units.count && units[index + 1] == 0x0A ? hiddenCarriageReturn : lineBreakArrow
            let range = NSRange(location: index, length: 1)
            text.replaceCharacters(in: range, with: String(utf16CodeUnits: [shown], count: 1))
            text.addAttributes([.foregroundColor: dimmed, .plainviewLineBreak: true], range: range)
        }
    }
}

extension NSAttributedString.Key {
    /// Marks what a line break inside a row shows as (`RowText.lineBreakArrow`, `RowText.hiddenCarriageReturn`).
    static let plainviewLineBreak = NSAttributedString.Key("PlainviewLineBreak")
}
