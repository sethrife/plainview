import AppKit

/// The record list's find bar: a search field, how many lines match, Previous, Next and Done.
/// The standard find bar only works with text views.
@MainActor
final class ListFindBar: NSView, NSSearchFieldDelegate {
    let field = NSSearchField()
    let count = NSTextField(labelWithString: "")
    private let steps = NSSegmentedControl()
    private let done = NSButton(title: "Done", target: nil, action: nil)
    var onChange: ((String) -> Void)?
    var onNext: (() -> Void)?
    var onPrevious: (() -> Void)?
    var onDone: (() -> Void)?

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 700, height: 32))
        field.placeholderString = "Find"
        field.delegate = self
        count.textColor = .secondaryLabelColor
        count.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        steps.segmentCount = 2
        steps.trackingMode = .momentary
        steps.setImage(NSImage(systemSymbolName: "chevron.left", accessibilityDescription: "Previous"), forSegment: 0)
        steps.setImage(NSImage(systemSymbolName: "chevron.right", accessibilityDescription: "Next"), forSegment: 1)
        steps.target = self
        steps.action = #selector(step(_:))
        done.bezelStyle = .push
        done.controlSize = .small
        done.target = self
        done.action = #selector(close(_:))
        let row = NSStackView(views: [field, count, steps, done])
        row.edgeInsets = NSEdgeInsets(top: 4, left: 8, bottom: 4, right: 8)
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor), row.trailingAnchor.constraint(equalTo: trailingAnchor),
            row.topAnchor.constraint(equalTo: topAnchor), row.bottomAnchor.constraint(equalTo: bottomAnchor),
            field.widthAnchor.constraint(greaterThanOrEqualToConstant: 200),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not supported") }

    func controlTextDidChange(_ notification: Notification) { onChange?(field.stringValue) }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)): onNext?()
        case #selector(NSResponder.cancelOperation(_:)): onDone?()
        default: return false
        }
        return true
    }

    @objc private func step(_ sender: NSSegmentedControl) {
        if sender.selectedSegment == 0 { onPrevious?() } else { onNext?() }
    }

    @objc private func close(_ sender: Any?) { onDone?() }
}
