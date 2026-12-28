import AppKit

/// A key the list handles in its table.
public enum ListKey: Sendable {
    /// Return or Enter, and →: expand the selected line.
    case `return`, right
    /// ←: collapse the selected line.
    case left
    /// Tab: move into the selected line's expanded record.
    case tab
    /// Delete or Forward Delete: delete the selected rows.
    case delete
    /// Escape: whatever `RecordListView.onEscape` does, such as stopping Format.
    case escape
}

/// The table, which copies whole lines and handles the Find menu and the keys for the list.
public final class RecordTable: NSTableView, NSMenuItemValidation {
    /// The text to copy, or nil when there is too much of it.
    var copiedText: (() -> String?)?
    /// Find, Find Next and Find Previous, handled by the list.
    var onFind: ((NSTextFinder.Action) -> Void)?
    /// Handles a key, returning false to leave it to the table.
    var onKey: ((ListKey) -> Bool)?
    /// The frame changed, and whether its width did.
    var onFrameChange: ((_ widthChanged: Bool) -> Void)?
    /// A live resize of the window ended.
    var onLiveResizeEnd: (() -> Void)?
    /// Whether the window is being resized live.
    private(set) var isResizingLive = false
    /// The table laid itself out.
    var onLayout: (() -> Void)?
    static let findActions: [NSTextFinder.Action] = [.showFindInterface, .nextMatch, .previousMatch]

    /// Whether the list handled the key.
    @discardableResult
    public func handle(key: ListKey) -> Bool { onKey?(key) ?? false }

    public override func keyDown(with event: NSEvent) {
        let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
        let key: ListKey? = switch event.keyCode {
        case 36, 76: .return
        case 124: .right
        case 123: .left
        case 48: .tab
        case 51, 117: .delete
        case 53: .escape
        default: nil
        }
        if modifiers.isEmpty, let key, handle(key: key) { return }
        super.keyDown(with: event)
    }

    /// The column's width, which the table keeps: AppKit otherwise changes its width along with the window's.
    var fittedWidth: CGFloat?

    public override func setFrameSize(_ newSize: NSSize) {
        let newSize = NSSize(width: fittedWidth ?? newSize.width, height: newSize.height)
        let widthChanged = newSize.width != frame.width
        super.setFrameSize(newSize)
        onFrameChange?(widthChanged)
    }

    public override func setFrameOrigin(_ newOrigin: NSPoint) {
        super.setFrameOrigin(newOrigin)
        onFrameChange?(false)
    }

    public override func layout() {
        super.layout()
        onLayout?()
    }

    public override func viewWillStartLiveResize() {
        super.viewWillStartLiveResize()
        isResizingLive = true
    }

    public override func viewDidEndLiveResize() {
        super.viewDidEndLiveResize()
        isResizingLive = false
        onLiveResizeEnd?()
    }

    @objc func copy(_ sender: Any?) {
        guard !selectedRowIndexes.isEmpty else { return }
        guard let text = copiedText?() else {
            NSSound.beep()
            return
        }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    /// Hands Find, Find Next and Find Previous to the list. NSResponder declares this; text views handle it themselves.
    public override func performTextFinderAction(_ sender: Any?) {
        guard let item = sender as? NSValidatedUserInterfaceItem, let action = NSTextFinder.Action(rawValue: item.tag),
              Self.findActions.contains(action) else { return }
        onFind?(action)
    }

    /// Copy needs a selected row; the Find items need the list.
    public func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(copy(_:)): !selectedRowIndexes.isEmpty
        case #selector(performTextFinderAction(_:)):
            onFind != nil && NSTextFinder.Action(rawValue: item.tag).map(Self.findActions.contains) == true
        default: super.validateUserInterfaceItem(item)
        }
    }
}
