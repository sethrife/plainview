import AppKit

/// The buttons in the title bar: Format, Collapse All and Expand All.
@MainActor
final class WindowToolbar: NSObject, NSToolbarDelegate {
    private struct Button {
        let label: String
        let symbol: String
        let help: String
        let action: Selector
    }

    private static let buttons: KeyValuePairs<NSToolbarItem.Identifier, Button> = [
        .init("format"): Button(
            label: "Format", symbol: "text.alignleft", help: "Format the document (⇧⌘F)",
            action: #selector(DocumentWindowController.formatDocument(_:))),
        .init("collapseAll"): Button(
            label: "Collapse All", symbol: "rectangle.compress.vertical", help: "Collapse all sections (⌥⇧⌘←)",
            action: #selector(DocumentWindowController.collapseAll(_:))),
        .init("expandAll"): Button(
            label: "Expand All", symbol: "rectangle.expand.vertical", help: "Expand all sections (⌥⇧⌘→)",
            action: #selector(DocumentWindowController.expandAll(_:))),
    ]

    let toolbar = NSToolbar(identifier: "PlainviewDocument")
    /// Explicit, so a button always acts on its own window.
    private weak var target: DocumentWindowController?

    init(target: DocumentWindowController) {
        self.target = target
        super.init()
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        let names = Self.buttons.map(\.key)
        return [.flexibleSpace, names[0], .space, names[1], names[2]]
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar)
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier identifier: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        guard let button = Self.buttons.first(where: { $0.key == identifier })?.value else { return nil }
        let item = NSToolbarItem(itemIdentifier: identifier)
        item.label = button.label
        item.toolTip = button.help
        item.image = NSImage(systemSymbolName: button.symbol, accessibilityDescription: button.label)
        item.isBordered = true
        item.target = target
        item.action = button.action
        return item
    }
}
