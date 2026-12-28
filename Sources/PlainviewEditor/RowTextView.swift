import AppKit

/// One line of colored text, drawn from a line laid out once. Rows up to `RowText.maxLength` long with many matches
/// from Find scroll sideways smoothly this way, where a label lays out all of the text for each part it draws.
final class RowTextView: NSView {
    /// The text, which may have colors and `plainviewFindMatch` backgrounds, in one font.
    var attributedStringValue = NSAttributedString() {
        didSet { if !attributedStringValue.isEqual(to: oldValue) { layOut() } }
    }

    var stringValue: String {
        get { attributedStringValue.string }
        set { attributedStringValue = NSAttributedString(string: newValue, attributes: [.font: font, .foregroundColor: NSColor.textColor]) }
    }

    /// The laid out text's pieces, each in one color, from left to right, and where each starts and ends.
    private var runs: [(start: CGFloat, end: CGFloat, run: CTRun)] = []
    private var width: CGFloat = 0
    /// Where the backgrounds go, from left to right.
    private var backgrounds: [(start: CGFloat, end: CGFloat, color: NSColor)] = []

    private var font: NSFont {
        guard attributedStringValue.length > 0,
              let font = attributedStringValue.attribute(.font, at: 0, effectiveRange: nil) as? NSFont else {
            return .monospacedSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        }
        return font
    }

    override var isFlipped: Bool { true }
    override var intrinsicContentSize: NSSize { NSSize(width: ceil(width), height: ceil(font.ascender - font.descender)) }
    // Clicks are the row's.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        layOut()
    }

    /// Core Text draws `CGColor`s, so the colors are those of the current appearance.
    private func layOut() {
        needsDisplay = true
        invalidateIntrinsicContentSize()
        backgrounds = []
        guard attributedStringValue.length > 0 else {
            runs = []
            width = 0
            return
        }
        let text = NSMutableAttributedString(attributedString: attributedStringValue)
        let all = NSRange(location: 0, length: text.length)
        effectiveAppearance.performAsCurrentDrawingAppearance {
            attributedStringValue.enumerateAttribute(.foregroundColor, in: all) { color, range, _ in
                guard let color = color as? NSColor else { return }
                text.addAttribute(NSAttributedString.Key(kCTForegroundColorAttributeName as String), value: color.cgColor, range: range)
            }
        }
        let line = CTLineCreateWithAttributedString(text)
        var start: CGFloat = 0
        runs = (CTLineGetGlyphRuns(line) as! [CTRun]).map { run in
            let end = start + CTRunGetTypographicBounds(run, CFRange(location: 0, length: 0), nil, nil, nil)
            defer { start = end }
            return (start, end, run)
        }
        width = CTLineGetTypographicBounds(line, nil, nil, nil)
        attributedStringValue.enumerateAttribute(.backgroundColor, in: all) { color, range, _ in
            guard let color = color as? NSColor else { return }
            let start = CTLineGetOffsetForStringIndex(line, range.location, nil)
            let end = CTLineGetOffsetForStringIndex(line, NSMaxRange(range), nil)
            backgrounds.append((min(start, end), max(start, end), color))
        }
    }

    /// Draws the glyphs of a run that are in `rect`.
    private func draw(_ run: CTRun, in rect: NSRect, _ context: CGContext) {
        let count = CTRunGetGlyphCount(run)
        guard count > 0 else { return }
        let positions = CTRunGetPositionsPtr(run)
        // Glyphs out of order, such as in some right-to-left text, are drawn whole.
        guard let positions, CTRunGetStatus(run).isEmpty else { return CTRunDraw(run, context, CFRange(location: 0, length: 0)) }
        /// The first glyph that starts at or after `x`.
        func first(from x: CGFloat) -> Int {
            var low = 0, high = count
            while low < high {
                let middle = (low + high) / 2
                if positions[middle].x < x { low = middle + 1 } else { high = middle }
            }
            return low
        }
        let start = max(0, first(from: rect.minX) - 1)
        let end = first(from: rect.maxX)
        if end > start { CTRunDraw(run, context, CFRange(location: start, length: end - start)) }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard !runs.isEmpty, let context = NSGraphicsContext.current?.cgContext else { return }
        for background in backgrounds where background.end > dirtyRect.minX && background.start < dirtyRect.maxX {
            background.color.setFill()
            NSRect(x: background.start, y: 0, width: background.end - background.start, height: bounds.height).fill()
        }
        context.saveGState()
        context.clip(to: dirtyRect)
        context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        context.textPosition = CGPoint(x: 0, y: (bounds.height - font.ascender + font.descender) / 2 + font.ascender)
        // Some glyphs are drawn past their own space.
        let reach = dirtyRect.insetBy(dx: -font.pointSize * 2, dy: 0)
        for piece in runs where piece.end >= reach.minX && piece.start <= reach.maxX { draw(piece.run, in: reach, context) }
        context.restoreGState()
    }
}
