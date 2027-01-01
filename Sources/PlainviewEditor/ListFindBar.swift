import AppKit

/// The record list's find bar: a search field, Match Case and Whole Word, how many lines match, Previous, Next and Done.
/// The standard find bar only works with text views. It takes Find, Find Next and Find Previous
/// from the menu while the field has focus.
@MainActor
final class ListFindBar: NSView, NSSearchFieldDelegate, NSMenuItemValidation {
    let field = FindField()
    let count = NSTextField(labelWithString: "")
    let steps = NSSegmentedControl()
    /// Match Case and Whole Word, each on or off.
    let options = NSSegmentedControl()
    private let done = NSButton(title: "Done", target: nil, action: nil)
    /// The query, or how to look for it, changed.
    var onChange: ((String) -> Void)?
    var onNext: (() -> Void)?
    var onPrevious: (() -> Void)?
    var onDone: (() -> Void)?
    /// Whether Shift is down, for Shift-Return. Set in tests.
    var shiftIsDown: () -> Bool = { NSApp.currentEvent?.modifierFlags.contains(.shift) == true }
    /// Has VoiceOver read a new count. Set in tests.
    var announce: (String) -> Void = { text in
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                             userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }
    private var announced = ""

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 700, height: 32))
        field.placeholderString = "Find"
        field.setAccessibilityLabel("Find in list")
        field.delegate = self
        count.textColor = .secondaryLabelColor
        count.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        steps.segmentCount = 2
        steps.trackingMode = .momentary
        steps.setImage(NSImage(systemSymbolName: "chevron.left", accessibilityDescription: "Previous"), forSegment: 0)
        steps.setImage(NSImage(systemSymbolName: "chevron.right", accessibilityDescription: "Next"), forSegment: 1)
        steps.setToolTip("Previous match", forSegment: 0)
        steps.setToolTip("Next match", forSegment: 1)
        steps.target = self
        steps.action = #selector(step(_:))
        options.segmentCount = 2
        options.trackingMode = .selectAny
        labelOptions(width: frame.width)
        options.setToolTip("Find only text with the same capital and small letters", forSegment: 0)
        options.setToolTip("Leave out matches inside longer words", forSegment: 1)
        options.controlSize = .small
        options.target = self
        options.action = #selector(changeOptions(_:))
        options.setAccessibilityLabel("Find options")
        done.bezelStyle = .push
        done.controlSize = .small
        done.target = self
        done.action = #selector(close(_:))
        let row = NSStackView(views: [field, options, count, steps, done])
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

    /// Shorter names in a narrow window, where the full ones would be cut off.
    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        labelOptions(width: newSize.width)
    }

    private func labelOptions(width: CGFloat) {
        let names = width < 620 ? ["Aa", "Word"] : ["Match Case", "Whole Word"]
        for (segment, name) in names.enumerated() where options.label(forSegment: segment) != name {
            options.setLabel(name, forSegment: segment)
        }
    }

    var matchesCase: Bool { options.isSelected(forSegment: 0) }
    var wholeWords: Bool { options.isSelected(forSegment: 1) }

    @objc private func changeOptions(_ sender: Any?) { onChange?(field.stringValue) }

    func controlTextDidChange(_ notification: Notification) { onChange?(field.stringValue) }

    /// Shows how many lines match, which VoiceOver reads when it changes. Empty to clear it.
    func show(count text: String) {
        count.stringValue = text
        guard text != announced else { return }
        announced = text
        if !text.isEmpty { announce(text) }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)): if shiftIsDown() { onPrevious?() } else { onNext?() }
        case #selector(NSResponder.cancelOperation(_:)): onDone?()
        default: return false
        }
        return true
    }

    @objc private func step(_ sender: NSSegmentedControl) {
        if sender.selectedSegment == 0 { onPrevious?() } else { onNext?() }
    }

    @objc private func close(_ sender: Any?) { onDone?() }

    // MARK: The Find menu

    static let findActions: [NSTextFinder.Action] = [.showFindInterface, .nextMatch, .previousMatch]

    /// NSResponder declares this. The responder chain reaches here from the field because its editor
    /// says it doesn't handle it.
    @objc override func performTextFinderAction(_ sender: Any?) {
        guard let item = sender as? NSValidatedUserInterfaceItem, let action = NSTextFinder.Action(rawValue: item.tag) else { return }
        switch action {
        case .nextMatch: onNext?()
        case .previousMatch: onPrevious?()
        case .showFindInterface: field.selectText(nil)   // to type over the query
        default: break
        }
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        guard item.action == #selector(performTextFinderAction(_:)) else { return true }
        return NSTextFinder.Action(rawValue: item.tag).map(Self.findActions.contains) == true
    }
}

/// The find bar's search field. Its editor leaves the Find menu to the bar.
final class FindField: NSSearchField {
    /// Kept by the field, not the cell: AppKit copies cells, and a copied cell doesn't retain what Swift stores in it.
    let editor: FindFieldEditor = {
        let editor = FindFieldEditor()
        editor.isFieldEditor = true
        return editor
    }()

    override class var cellClass: AnyClass? {
        get { FindFieldCell.self }
        set {}
    }
}

final class FindFieldCell: NSSearchFieldCell {
    override func fieldEditor(for controlView: NSView) -> NSTextView? {
        (controlView as? FindField)?.editor ?? super.fieldEditor(for: controlView)
    }
}

/// A field editor, which as a text view would take the Find menu and turn it off, as it has no find bar of its own.
/// Without it the menu goes on along the responder chain, to the find bar.
final class FindFieldEditor: NSTextView {
    override func responds(to selector: Selector!) -> Bool {
        selector == #selector(performTextFinderAction(_:)) ? false : super.responds(to: selector)
    }
}
