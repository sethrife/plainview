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
        controller.onChange = { [weak self] in
            self?.needsDisplay = true
            self?.controlsChanged()
        }
        scrollView.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(
            self, selector: #selector(scrolled),
            name: NSView.boundsDidChangeNotification, object: scrollView.contentView)
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError("not supported") }

    @objc private func scrolled() {
        needsDisplay = true
        controlsChanged()
    }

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

    // MARK: Accessibility

    /// The controls VoiceOver last saw. Kept until the text or the scroll position changes, so the element
    /// it holds is the one it presses.
    private var controls: [GutterControl]?

    /// Each visible control as a button, so VoiceOver can reach and press it.
    public override func accessibilityChildren() -> [Any]? { visibleControls() }

    private func visibleControls() -> [GutterControl] {
        if let controls { return controls }
        let made = visibleLines().compactMap { line, y, height -> GutterControl? in
            guard let label = controlLabel(onLine: line) else { return nil }
            let control = GutterControl(label: label, frame: NSRect(x: ruleThickness - 22, y: y, width: 22, height: height),
                                        in: self) { [weak self] in self?.clickControl(onLine: line) }
            control.setAccessibilityParent(self)
            return control
        }
        controls = made
        return made
    }

    // NSRulerView answers through the older accessibility methods, which would hide the controls.
    // Overriding the older method is the only way in, so its deprecation warning stays.
    // AppKit asks on the main thread, though the method isn't marked so.
    public nonisolated override func accessibilityAttributeValue(_ attribute: NSAccessibility.Attribute) -> Any? {
        guard attribute == .children else { return super.accessibilityAttributeValue(attribute) }
        nonisolated(unsafe) var children: [GutterControl] = []
        MainActor.assumeIsolated { children = visibleControls() }
        return children
    }

    public nonisolated override func accessibilityHitTest(_ point: NSPoint) -> Any? {
        nonisolated(unsafe) var hit: GutterControl?
        MainActor.assumeIsolated { hit = visibleControls().first { NSPointInRect(point, $0.accessibilityFrame()) } }
        return hit ?? self
    }

    /// Tells VoiceOver only when it has asked for the controls, so typing and scrolling cost nothing otherwise.
    private func controlsChanged() {
        guard controls != nil else { return }
        controls = nil
        NSAccessibility.post(element: self, notification: .layoutChanged)
    }

    /// NSRulerView answers a press with its sheet for adding a ruler marker, which means nothing here.
    public override func accessibilityPerformPress() -> Bool { false }
    public override func accessibilityActionNames() -> [NSAccessibility.Action] { [] }
    public override func accessibilityPerformAction(_ action: NSAccessibility.Action) {}

    private func controlLabel(onLine line: Int) -> String? {
        let number = controller.number(ofLine: line) ?? line + 1
        if let record = controller.recordMark?(line) {
            return "\(record == .expanded ? "Collapse" : "Expand") record on line \(number)"
        }
        guard let fold = controller.state.fold(atLine: line) else { return nil }
        return "\(controller.state.isCollapsed(fold) ? "Expand" : "Collapse") block on line \(number)"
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

/// A − + ▸ or ▾ control in the gutter, as VoiceOver sees it.
private final class GutterControl: NSAccessibilityElement {
    private let press: () -> Void
    /// In gutter coordinates, which are flipped, so the frame is worked out here rather than by AppKit.
    private let frame: NSRect
    private weak var gutter: NSView?

    init(label: String, frame: NSRect, in gutter: NSView, press: @escaping () -> Void) {
        self.press = press
        self.frame = frame
        self.gutter = gutter
        super.init()
        setAccessibilityRole(.button)
        setAccessibilityLabel(label)
    }

    // Accessibility asks on the main thread, though the method isn't marked so.
    override func accessibilityFrame() -> NSRect {
        let frame = frame
        let gutter = gutter
        return MainActor.assumeIsolated {
            guard let gutter, let window = gutter.window else { return .zero }
            return window.convertToScreen(gutter.convert(frame, to: nil))
        }
    }

    override func accessibilityPerformPress() -> Bool {
        press()
        return true
    }
}
