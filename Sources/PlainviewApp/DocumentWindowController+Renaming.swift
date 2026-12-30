import AppKit

/// Naming a draft: a double-click on its tab or its title, or File > Rename…, shows a field for the name.
extension DocumentWindowController {
    /// The view a double-click at a point of the window renames the draft from: the window's own tab, or its title.
    /// Nil anywhere else, such as on another tab or a tab's X, and for a file.
    func renamingAnchor(at point: NSPoint) -> NSView? {
        guard source.isPlainviewDraft, let window, window.attachedSheet == nil, let content = window.contentView,
              let frame = content.superview else { return nil }
        var view = frame.hitTest(frame.superview?.convert(point, from: nil) ?? point)
        while let found = view, found !== content {
            if isOwnTab(found) || isTitle(found) { return found }
            if found is NSButton { return nil }
            view = found.superview
        }
        return nil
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

    /// Whether a view is the selected tab, told by what VoiceOver hears, as AppKit has no other public way.
    private func isOwnTab(_ view: NSView) -> Bool {
        view.accessibilityRole() == .radioButton && (view.accessibilityValue() as? NSNumber)?.boolValue == true
    }

    private func isTitle(_ view: NSView) -> Bool {
        guard let field = view as? NSTextField, !field.isEditable else { return false }
        return field.stringValue == window?.title
    }

    /// Shows the field for the draft's name under `anchor`, or under its tab.
    func renameDraft(from anchor: NSView? = nil) {
        guard source.isPlainviewDraft, let window, window.attachedSheet == nil, let content = window.contentView,
              let frame = content.superview else { return }
        let popover = DraftNamePopover(name: source.nameToEdit, automaticName: source.automaticName) { [weak source] name in
            source?.setDraftName(name)
        }
        if let anchor = anchor ?? firstView(in: frame, outside: content, where: isOwnTab) {
            popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: anchor.isFlipped ? .maxY : .minY)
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
    private var last: (time: TimeInterval, place: NSPoint, window: Int)?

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
            controller.renameDraft(from: button)
            return true
        }
        let place = window.convertPoint(toScreen: event.locationInWindow)
        let isDouble = isDoubleClick(count: event.clickCount, time: event.timestamp, place: place, window: event.windowNumber)
        guard isDouble else { return false }
        // The second click may still go to the window of the tab selected before the first.
        for window in [window, window.tabGroup?.selectedWindow].compactMap({ $0 }) where window.isVisible {
            guard let controller = window.windowController as? DocumentWindowController,
                  let anchor = controller.renamingAnchor(at: window.convertPoint(fromScreen: place)) else { continue }
            controller.renameDraft(from: anchor)
            return true
        }
        return false
    }

    /// Whether a click is the second of two. The first may have been on another tab, which brought another window to the
    /// front, and clicks in different windows count from one again.
    func isDoubleClick(count: Int, time: TimeInterval, place: NSPoint, window: Int) -> Bool {
        defer { last = (time, place, window) }
        if count == 2 { return true }
        guard count == 1, let last, last.window != window else { return false }
        return time - last.time <= NSEvent.doubleClickInterval && hypot(place.x - last.place.x, place.y - last.place.y) < 5
    }
}
