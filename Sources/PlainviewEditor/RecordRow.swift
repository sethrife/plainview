import AppKit
import PlainviewKit

/// One row: the problem dot, the line number, the button that expands or collapses the record, and the colored line,
/// laid out like the editor's gutter. A filler row, under an expanded record, shows nothing.
public final class RecordRow: NSTableCellView {
    static let identifier = NSUserInterfaceItemIdentifier("RecordRow")
    let number = NSTextField(labelWithString: "")
    let content = RowTextView()
    let dot = ProblemDot()
    /// ▸ or ▾, as in the editor's gutter.
    let toggle = NSButton()
    /// The button's state.
    enum Toggle { case none, collapsed, expanded }
    /// Called with the row's line when its button is clicked.
    var onToggle: ((Int) -> Void)?
    private var line = 0
    private var toggleStart: NSLayoutConstraint!
    /// The row's text with its token colors, shown unless the row is selected.
    private var coloredText = NSAttributedString()
    private var numberEdge: NSLayoutConstraint!
    private var numberStart: NSLayoutConstraint!
    private var dotStart: NSLayoutConstraint!
    private var textStart: NSLayoutConstraint!
    private var contentStart: NSLayoutConstraint!
    /// Holds `content`, cut off where the gutter ends, which text scrolled sideways goes under.
    private let textArea = NSView()
    private var gutter: CGFloat = 34
    /// How far the list is scrolled sideways: the gutter's parts move right by it, staying in sight.
    var scrolledX: CGFloat = 0 { didSet { if scrolledX != oldValue { place() } } }
    static let numberFont = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)
    static let expandedImage = NSImage(systemSymbolName: "chevron.down", accessibilityDescription: nil)
    static let collapsedImage = NSImage(systemSymbolName: "chevron.right", accessibilityDescription: nil)

    /// Where the line numbers end for a list of `count` rows: at 34 as in the editor's gutter,
    /// or further for numbers of more than three digits, which start at 10, after the dot.
    /// Measured without the label's inset, as the layout places the label by its alignment rect, which is the digits.
    static func gutter(forRowCount count: Int) -> CGFloat {
        let digits = String(repeating: "0", count: max(3, String(count).count)) as NSString
        return max(34, 10 + ceil(digits.size(withAttributes: [.font: numberFont]).width))
    }

    /// Where the rows' text starts, for numbers ending at `gutter`. Expanded records start here too.
    static func textStart(gutter: CGFloat) -> CGFloat { gutter + 22 }

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 700, height: 20))
        identifier = Self.identifier
        number.font = Self.numberFont
        number.textColor = .tertiaryLabelColor
        number.alignment = .right
        textArea.clipsToBounds = true
        textArea.translatesAutoresizingMaskIntoConstraints = false
        addSubview(textArea)
        for view in [number, content, dot] {
            view.translatesAutoresizingMaskIntoConstraints = false
            // VoiceOver reads the row as one, from its label.
            view.setAccessibilityElement(false)
            (view === content ? textArea : self).addSubview(view)
        }
        toggle.translatesAutoresizingMaskIntoConstraints = false
        toggle.isBordered = false
        toggle.bezelStyle = .inline
        toggle.imagePosition = .imageOnly
        toggle.imageScaling = .scaleProportionallyDown
        toggle.contentTintColor = .secondaryLabelColor
        toggle.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 9, weight: .semibold)
        toggle.target = self
        toggle.action = #selector(toggled)
        toggle.refusesFirstResponder = true
        addSubview(toggle)
        toggleStart = toggle.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Self.gutter(forRowCount: 0) + 4)
        // The same places as in the editor's gutter: dot at 4, numbers ending at 34, text from 56.
        // The numbers end further right when they have more than three digits.
        numberEdge = number.trailingAnchor.constraint(equalTo: leadingAnchor, constant: 34)
        numberStart = number.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10)
        dotStart = dot.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4)
        textStart = textArea.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 56)
        contentStart = content.leadingAnchor.constraint(equalTo: textArea.leadingAnchor)
        NSLayoutConstraint.activate([
            numberEdge, numberStart, dotStart, textStart, contentStart, toggleStart,
            textArea.trailingAnchor.constraint(equalTo: trailingAnchor),
            textArea.topAnchor.constraint(equalTo: topAnchor),
            textArea.bottomAnchor.constraint(equalTo: bottomAnchor),
            toggle.widthAnchor.constraint(equalToConstant: 14),
            toggle.heightAnchor.constraint(equalToConstant: 14),
            toggle.centerYAnchor.constraint(equalTo: centerYAnchor),
            dot.centerYAnchor.constraint(equalTo: centerYAnchor),
            dot.widthAnchor.constraint(equalToConstant: 6),
            dot.heightAnchor.constraint(equalToConstant: 6),
            number.centerYAnchor.constraint(equalTo: centerYAnchor),
            content.centerYAnchor.constraint(equalTo: textArea.centerYAnchor),
        ])
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not supported") }

    /// Shows a line: `number` is the line number shown, and named for VoiceOver, `line + 1` when nil.
    func show(line: Int, number shown: Int? = nil, text: NSAttributedString, problem: Diagnostic?, gutter: CGFloat,
              toggle state: Toggle = .none) {
        self.line = line
        let shown = shown ?? line + 1
        if self.gutter != gutter {
            self.gutter = gutter
            place()
        }
        number.stringValue = "\(shown)"
        coloredText = text
        showText()
        dot.isHidden = problem == nil
        if let problem { dot.severity = problem.severity }
        toggle.isHidden = state == .none
        if state != .none {
            let isExpanded = state == .expanded
            let label = "\(isExpanded ? "Collapse" : "Expand") record on line \(shown)"
            // The button's label names the line; the images are shared.
            toggle.image = isExpanded ? Self.expandedImage : Self.collapsedImage
            toggle.setAccessibilityLabel(label)
        }
        setAccessibilityElement(true)
        setAccessibilityLabel("Line \(shown): \(RowText.spoken(text))" + (problem.map { ". \($0.message)" } ?? ""))
    }

    /// Places the gutter's parts and the text for the gutter's width and how far the list is scrolled sideways.
    private func place() {
        numberEdge.constant = scrolledX + gutter
        numberStart.constant = scrolledX + 10
        dotStart.constant = scrolledX + 4
        toggleStart.constant = scrolledX + gutter + 4
        textStart.constant = scrolledX + Self.textStart(gutter: gutter)
        contentStart.constant = -scrolledX
    }

    /// Nothing, under an expanded record, and nothing for VoiceOver.
    func showFiller() {
        number.stringValue = ""
        coloredText = NSAttributedString()
        showText()
        dot.isHidden = true
        toggle.isHidden = true
        setAccessibilityElement(false)
        setAccessibilityLabel(nil)
    }

    @objc private func toggled() { onToggle?(line) }

    /// Emphasized in a selected row, which shows the text in one color.
    public override var backgroundStyle: NSView.BackgroundStyle {
        didSet { showText() }
    }

    /// The colored text, or on the accent color of a selected row, the text in one color that reads there.
    /// A match from Find stays black on its find color.
    private func showText() {
        guard backgroundStyle == .emphasized else {
            content.attributedStringValue = coloredText
            return
        }
        let plain = NSMutableAttributedString(attributedString: coloredText)
        let all = NSRange(location: 0, length: plain.length)
        plain.addAttribute(.foregroundColor, value: NSColor.alternateSelectedControlTextColor, range: all)
        coloredText.enumerateAttribute(.plainviewFindMatch, in: all) { match, range, _ in
            if match != nil { plain.addAttribute(.foregroundColor, value: NSColor.black, range: range) }
        }
        content.attributedStringValue = plain
    }
}

/// The dot for a problem, red for an error and orange for a warning, in the colors of the current appearance.
final class ProblemDot: NSView {
    var severity: Diagnostic.Severity = .error {
        didSet { if severity != oldValue { needsDisplay = true } }
    }

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 6, height: 6))
        wantsLayer = true
        layer?.cornerRadius = 3
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not supported") }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = (severity == .error ? NSColor.systemRed : NSColor.systemOrange).cgColor
        }
    }
}
