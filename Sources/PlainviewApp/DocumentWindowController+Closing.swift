import AppKit

/// Closing the only draft. macOS leaves the X off a window's only tab, and closing it would leave no window, so a draft
/// that is all there is open gets an X of its own, and a new draft takes its place.
extension DocumentWindowController {
    /// Whether closing puts a new draft in this one's place: it has text, and nothing else is open. An empty one is
    /// already what would take its place, so closing that closes the window.
    var isOnlyDraft: Bool {
        source.isPlainviewDraft && !source.isEmptyNow && NSDocumentController.shared.documents.allSatisfy { $0 === source }
    }

    /// Shows the X on the tab while it is needed.
    func updateCloseButton() {
        guard let tab = window?.tab else { return }
        guard !isClosed, isOnlyDraft else {
            if tab.accessoryView != nil { tab.accessoryView = nil }
            return
        }
        guard tab.accessoryView == nil else { return }
        let image = NSImage(systemSymbolName: "xmark", accessibilityDescription: "Close Draft")?
            .withSymbolConfiguration(.init(pointSize: 9, weight: .semibold))
        let button = NSButton(image: image ?? NSImage(), target: self, action: #selector(closeTab(_:)))
        button.isBordered = false
        button.contentTintColor = .secondaryLabelColor
        button.toolTip = "Close this draft and start a new one (⌘W)"
        button.widthAnchor.constraint(equalToConstant: 18).isActive = true
        button.heightAnchor.constraint(equalToConstant: 18).isActive = true
        tab.accessoryView = button
    }

    /// File > Close, and the X on the only draft's tab.
    @objc func closeTab(_ sender: Any?) {
        guard let window, window.attachedSheet == nil else { return }
        if isOnlyDraft, let controller = NSDocumentController.shared as? DocumentController {
            controller.replaceOnlyDraft(source)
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
