import AppKit
import PlainviewKit

/// Draws line numbers, the − and + collapse controls, and the ▸ and ▾ record controls.
public final class GutterView: NSRulerView {
    private let controller: FoldingController
    private let font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)

    public init(scrollView: NSScrollView, controller: FoldingController) {
        self.controller = controller
        super.init(scrollView: scrollView, orientation: .verticalRuler)
        clientView = controller.textView
        ruleThickness = 56
        clipsToBounds = true
        controller.onChange = { [weak self] in self?.needsDisplay = true }
        scrollView.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(
            self, selector: #selector(scrolled),
            name: NSView.boundsDidChangeNotification, object: scrollView.contentView)
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError("not supported") }

    @objc private func scrolled() { needsDisplay = true }

    /// Visible lines with their vertical position and height in gutter coordinates.
    public func visibleLines() -> [(line: Int, y: CGFloat, height: CGFloat)] {
        let textView = controller.textView
        guard let layout = textView.textLayoutManager, let content = layout.textContentManager else { return [] }
        let visible = textView.visibleRect
        var result: [(line: Int, y: CGFloat, height: CGFloat)] = []
        let first = layout.textLayoutFragment(for: CGPoint(x: 0, y: max(0, visible.minY - textView.textContainerOrigin.y)))
        layout.enumerateTextLayoutFragments(
            from: first?.rangeInElement.location ?? layout.documentRange.location, options: [.ensuresLayout, .ensuresExtraLineFragment]
        ) { fragment in
            let frame = fragment.layoutFragmentFrame
            let top = frame.minY + textView.textContainerOrigin.y
            if top > visible.maxY { return false }
            let offset = content.offset(from: content.documentRange.location, to: fragment.rangeInElement.location)
            let height = fragment.textLineFragments.first?.typographicBounds.height ?? frame.height
            let y = self.convert(CGPoint(x: 0, y: top), from: textView).y
            result.append((self.controller.lines.line(at: offset), y, height))
            // The empty line after a final line break belongs to the last fragment.
            if let extra = fragment.textLineFragments.last, fragment.textLineFragments.count > 1,
               extra.characterRange.length == 0 {
                result.append((self.controller.lines.count - 1, y + extra.typographicBounds.minY,
                               extra.typographicBounds.height))
            }
            return true
        }
        if result.isEmpty, controller.lines.length == 0 {
            let y = convert(textView.textContainerOrigin, from: textView).y
            result.append((0, y, font.boundingRectForFont.height))
        }
        return result
    }

    public override func draw(_ dirtyRect: NSRect) {
        NSColor.textBackgroundColor.setFill()
        dirtyRect.fill()
        drawHashMarksAndLabels(in: dirtyRect)
    }

    public override func drawHashMarksAndLabels(in rect: NSRect) {
        var marks: [Int: Diagnostic.Severity] = [:]
        for problem in controller.diagnostics {
            let line = controller.lines.line(at: problem.range.location)
            if marks[line] != .error { marks[line] = problem.severity }
        }
        for (line, y, height) in visibleLines() {
            if let mark = marks[line] {
                (mark == .error ? NSColor.systemRed : NSColor.systemOrange).setFill()
                NSBezierPath(ovalIn: NSRect(x: 4, y: y + height / 2 - 3, width: 6, height: 6)).fill()
            }
            if let number = controller.number(ofLine: line) {
                drawText("\(number)", rightEdge: ruleThickness - 22, y: y, height: height, color: .tertiaryLabelColor)
            }
            if let record = controller.recordMark?(line) {
                let sign = record == .expanded ? "▾" : "▸"
                drawText(sign, rightEdge: ruleThickness - 8, y: y, height: height, color: .secondaryLabelColor)
            } else if let fold = controller.state.fold(atLine: line) {
                let sign = controller.state.isCollapsed(fold) ? "+" : "−"
                drawText(sign, rightEdge: ruleThickness - 8, y: y, height: height, color: .secondaryLabelColor)
            }
        }
    }

    private func drawText(_ text: String, rightEdge: CGFloat, y: CGFloat, height: CGFloat, color: NSColor) {
        let string = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: color])
        let size = string.size()
        string.draw(at: CGPoint(x: rightEdge - size.width, y: y + (height - size.height) / 2))
    }

    public override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard point.x >= ruleThickness - 22,
              let hit = visibleLines().first(where: { point.y >= $0.y && point.y < $0.y + $0.height }) else { return }
        clickControl(onLine: hit.line)
    }

    /// A record control toggles the record; otherwise the line's fold toggles.
    func clickControl(onLine line: Int) {
        if controller.recordMark?(line) != nil {
            controller.onRecordToggle?(line)
        } else {
            controller.toggle(line: line)
        }
    }
}
