import AppKit

/// Closing the only document. macOS leaves the X off a window's only tab, and closing it would leave no window, so a
/// draft or file that is all there is open gets an X of its own, and a new draft takes its place.
extension DocumentWindowController {
    /// Whether closing puts a new draft in this document's place: nothing else is open. An empty draft is already what
    /// would take its place, so closing that closes the window.
    var closesToNewDraft: Bool {
        !(source.isPlainviewDraft && source.isEmptyNow) && NSDocumentController.shared.documents.allSatisfy { $0 === source }
    }

    /// Shows the X on the tab while it is needed.
    func updateCloseButton() {
        guard let tab = window?.tab else { return }
        guard !isClosed, closesToNewDraft else {
            if tab.accessoryView != nil { tab.accessoryView = nil }
            return
        }
        let button = tab.accessoryView as? TabCloseButton ?? TabCloseButton(target: self, action: #selector(closeTab(_:)))
        // Again each time, as a draft can become a file.
        button.isForDraft = source.isPlainviewDraft
        if tab.accessoryView !== button { tab.accessoryView = button }
    }

    /// File > Close, and the X on the only tab.
    @objc func closeTab(_ sender: Any?) {
        guard let window, window.attachedSheet == nil else { return }
        if closesToNewDraft, let controller = NSDocumentController.shared as? DocumentController {
            controller.replaceOnlyDocument(source)
        } else {
            window.performClose(sender)
        }
    }

    /// Called for every change of a draft's text, and when a draft becomes a file.
    public override func synchronizeWindowTitleWithDocumentName() {
        super.synchronizeWindowTitleWithDocumentName()
        updateCloseButton()
    }
}

/// An X for a tab, where macOS puts its own once there are two: at the start of the tab. The place macOS gives for a
/// view on a tab is at the end, so this view takes that place, empty, and puts its button as far from the other end. The
/// button is beside this view, not in it: outside its parent it would show, but ignore clicks.
final class TabCloseButton: NSView {
    /// The size of the X macOS shows.
    private static let size: CGFloat = 16
    let button: NSButton
    /// Whether the tab is a draft's or a file's, which the button's name and help say.
    var isForDraft = true {
        didSet { if isForDraft != oldValue { nameButton() } }
    }

    init(target: AnyObject, action: Selector) {
        let image = NSImage(systemSymbolName: "xmark", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 9, weight: .semibold))
        button = NSButton(image: image ?? NSImage(), target: target, action: action)
        super.init(frame: .zero)
        button.isBordered = false
        button.contentTintColor = .secondaryLabelColor
        nameButton()
        button.translatesAutoresizingMaskIntoConstraints = false
        for view in [self, button] {
            view.widthAnchor.constraint(equalToConstant: Self.size).isActive = true
            view.heightAnchor.constraint(equalToConstant: Self.size).isActive = true
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not supported") }

    private func nameButton() {
        button.setAccessibilityLabel(isForDraft ? "Close Draft" : "Close File")
        button.toolTip = isForDraft ? "Close this draft and start a new one (⌘W)" : "Close this file and start a new draft (⌘W)"
    }

    override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        button.removeFromSuperview()
        guard let tab = superview else { return }
        tab.addSubview(button)
        NSLayoutConstraint.activate([
            button.centerYAnchor.constraint(equalTo: centerYAnchor),
            tab.leadingAnchor.anchorWithOffset(to: button.leadingAnchor)
                .constraint(equalTo: trailingAnchor.anchorWithOffset(to: tab.trailingAnchor)),
        ])
    }
}
