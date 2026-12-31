import AppKit

/// Makes tabs not say what they are, for tests of finding them by their place.
@MainActor var tabsAreSilentForTesting = false

/// Naming a draft: a double-click on its tab or its title, or File > Rename…, shows a field for the name.
extension DocumentWindowController {
    /// Where a field for the name points: part of a view.
    typealias Anchor = (view: NSView, rect: NSRect)

    /// Where a double-click at a point of the window renames the draft from: its tab, or its title. Nil anywhere else,
    /// such as on a tab's X or the + button, and for a file. The tab clicked is this window's, as the first click
    /// selects it, unless it says it isn't selected.
    func renamingAnchor(at point: NSPoint) -> Anchor? {
        guard source.isPlainviewDraft, let window, window.attachedSheet == nil, let content = window.contentView,
              let frame = content.superview else { return nil }
        let strip = tabStrip
        var tab: NSView?
        var view = frame.hitTest(frame.superview?.convert(point, from: nil) ?? point)
        while let found = view, found !== content, found !== frame {
            if isTitle(found), !strip.contains(point) { return (found, found.bounds) }
            if let isSelected = isSelectedTab(found) { return isSelected ? (found, found.bounds) : nil }
            // The X and the + are small; a tab may be a button too.
            if found is NSButton, found.bounds.width < 40 { return nil }
            if strip.insetBy(dx: -1, dy: -1).contains(found.convert(found.bounds, to: nil)) { tab = found }
            view = found.superview
        }
        // A tab that doesn't say it is one, as on macOS 26, is told by its place.
        guard strip.contains(point) else { return nil }
        if let tab, tab.bounds.width < strip.width * 0.95 || (window.tabbedWindows?.count ?? 1) < 2 { return (tab, tab.bounds) }
        return (frame, frame.convert(NSRect(x: point.x - 1, y: strip.minY, width: 2, height: strip.height), from: nil))
    }

    /// Where the tabs are in the window: between the content and the title bar's own row, with the window's buttons.
    private var tabStrip: NSRect {
        guard let window, window.tabGroup?.isTabBarVisible == true, let content = window.contentView,
              let close = window.standardWindowButton(.closeButton) else { return .zero }
        let bottom = content.convert(content.bounds, to: nil).maxY
        let top = close.convert(close.bounds, to: nil).minY - 8
        return NSRect(x: 0, y: bottom, width: window.frame.width, height: max(0, top - bottom))
    }

    /// The ⌄ AppKit shows beside the title with the pointer over it, if a click at a point of the window is on it and
    /// this is a draft. AppKit's own popover would rename the draft's file, whose name is never shown, and which its
    /// name and type are kept by.
    func titleMenuButton(at point: NSPoint) -> NSView? {
        guard source.isPlainviewDraft, let window, window.attachedSheet == nil, let content = window.contentView,
              let frame = content.superview else { return nil }
        // Told by its place, after the title: `standardWindowButton(.documentVersionsButton)` isn't it with a toolbar.
        var view = frame.hitTest(frame.superview?.convert(point, from: nil) ?? point)
        while let found = view, found !== content {
            if found is NSButton {
                let title = found.superview?.subviews.first(where: isTitle)
                return title.map { $0.frame.maxX <= found.frame.midX } == true ? found : nil
            }
            view = found.superview
        }
        return nil
    }

    /// Whether a view is a tab, and if so the selected one, told by what VoiceOver hears. Nil for any other view, and
    /// for tabs that don't say.
    private func isSelectedTab(_ view: NSView) -> Bool? {
        guard !tabsAreSilentForTesting, view.accessibilityRole() == .radioButton else { return nil }
        return (view.accessibilityValue() as? NSNumber)?.boolValue
    }

    private func isTitle(_ view: NSView) -> Bool {
        guard let field = view as? NSTextField, !field.isEditable else { return false }
        return field.stringValue == window?.title
    }

    /// Shows the field for the draft's name under `anchor`, or under its tab.
    func renameDraft(from anchor: Anchor? = nil) {
        guard source.isPlainviewDraft, let window, window.attachedSheet == nil, let content = window.contentView,
              let frame = content.superview else { return }
        let popover = DraftNamePopover(name: source.nameToEdit, automaticName: source.automaticName) { [weak source] name in
            source?.setDraftName(name)
        }
        let tab = firstView(in: frame, outside: content) { isSelectedTab($0) == true }
        if let (view, rect) = anchor ?? tab.map({ ($0, $0.bounds) }) {
            popover.show(relativeTo: rect, of: view, preferredEdge: view.isFlipped ? .maxY : .minY)
        } else {
            let top = NSRect(x: content.bounds.midX, y: content.isFlipped ? 0 : content.bounds.maxY - 1, width: 1, height: 1)
            popover.show(relativeTo: top, of: content, preferredEdge: content.isFlipped ? .maxY : .minY)
        }
    }

    private func firstView(in view: NSView, outside content: NSView, where matches: (NSView) -> Bool) -> NSView? {
        if view === content { return nil }
        if matches(view) { return view }
        for child in view.subviews {
            if let found = firstView(in: child, outside: content, where: matches) { return found }
        }
        return nil
    }
}

/// A field for a draft's name. Return and clicking elsewhere set the name; Escape doesn't.
@MainActor
final class DraftNamePopover: NSPopover, NSPopoverDelegate, NSTextFieldDelegate {
    let field: NSTextField
    private let onName: (String) -> Void
    private var isCancelled = false

    init(name: String, automaticName: String, onName: @escaping (String) -> Void) {
        field = NSTextField(string: name)
        self.onName = onName
        super.init()
        field.placeholderString = automaticName
        field.setAccessibilityLabel("Draft name")
        field.delegate = self
        field.usesSingleLineMode = true
        field.cell?.isScrollable = true
        let hint = NSTextField(labelWithString: "Leave empty to use the first line.")
        hint.font = .preferredFont(forTextStyle: .subheadline)
        hint.textColor = .secondaryLabelColor
        let stack = NSStackView(views: [field, hint])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        stack.edgeInsets = NSEdgeInsets(top: 12, left: 12, bottom: 12, right: 12)
        field.widthAnchor.constraint(equalToConstant: 240).isActive = true
        let controller = NSViewController()
        controller.view = stack
        contentViewController = controller
        behavior = .transient
        delegate = self
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not supported") }

    func popoverDidShow(_ notification: Notification) {
        field.window?.makeFirstResponder(field)
        field.selectText(nil)
    }

    func popoverWillClose(_ notification: Notification) {
        guard !isCancelled else { return }
        isCancelled = true   // only once
        onName(field.stringValue)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)): close()
        case #selector(NSResponder.cancelOperation(_:)):
            isCancelled = true
            close()
        default: return false
        }
        return true
    }
}

/// Watches for double-clicks on a draft's tab or title, and clicks on the ⌄ beside the title, which AppKit doesn't report: it takes them for its own tabs and
/// title bar. The rest of the title bar still zooms the window.
@MainActor
final class DraftRenamer {
    private var last: (time: TimeInterval, place: NSPoint)?

    init() {
        NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
            // Monitors are called on the main thread.
            nonisolated(unsafe) let event = event
            let isHandled = MainActor.assumeIsolated { self?.handle(event) ?? false }
            return isHandled ? nil : event
        }
    }

    private func handle(_ event: NSEvent) -> Bool {
        guard let window = event.window, let controller = window.windowController as? DocumentWindowController else {
            last = nil
            return false
        }
        if let button = controller.titleMenuButton(at: event.locationInWindow) {
            controller.renameDraft(from: (button, button.bounds))
            return true
        }
        let place = window.convertPoint(toScreen: event.locationInWindow)
        let isDouble = isDoubleClick(count: event.clickCount, time: event.timestamp, place: place)
        guard isDouble else { return false }
        // The second click may still go to the window of the tab selected before the first.
        let shown = window.tabGroup?.selectedWindow ?? window
        guard let controller = shown.windowController as? DocumentWindowController,
              let anchor = controller.renamingAnchor(at: shown.convertPoint(fromScreen: place)) else { return false }
        controller.renameDraft(from: anchor)
        return true
    }

    /// Whether a click is the second of two, told by time and place as well as by AppKit's count, which starts from one
    /// again when the first click was on another tab and so brought another window to the front.
    func isDoubleClick(count: Int, time: TimeInterval, place: NSPoint) -> Bool {
        let previous = last
        last = (time, place)
        guard count <= 2 else { return false }
        let isSecond = previous.map {
            time - $0.time <= NSEvent.doubleClickInterval && hypot(place.x - $0.place.x, place.y - $0.place.y) < 8
        } ?? false
        guard count == 2 || isSecond else { return false }
        last = nil   // A third click starts over.
        return true
    }
}
