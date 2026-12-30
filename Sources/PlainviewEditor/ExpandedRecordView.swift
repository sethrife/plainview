import AppKit
import PlainviewKit

/// One expanded record in the record list: an editor for its indented text, with its own undo for typing.
/// The list lays it over its line's row and the filler rows after it.
@MainActor
public final class ExpandedRecordView: NSView, NSTextViewDelegate {
    /// The record's line, zero-based: the document's line, which moves when lines before it are deleted or added
    /// (`RecordListView.move(_:edits:)`, through `move(toLine:fileLine:)`).
    public private(set) var line: Int
    /// The file line, zero-based, where the record's row starts: its line, except in row mode, where rows before it
    /// may span several file lines. Its VoiceOver label and its problem name it.
    public private(set) var fileLine: Int
    /// What the record was expanded with, from the rest of the file, such as CSV's header labels, with its original
    /// row: collapsing and checking it use this.
    public internal(set) var context: RecordContext
    /// The line as it was when the record was expanded: its text in the file, or its change. After a save, the
    /// line as saved (`RecordListView.replaceLines(_:edits:)`).
    public internal(set) var original: String
    public let editor: EditorView
    /// Whether the record would be saved as something other than `original`: its text was changed since it was
    /// expanded, or since the last save that wrote it. Text typed back to what it was expanded with is saved as the
    /// line it was expanded from (`opened`), which is a change only if a save wrote another line since.
    public internal(set) var isChanged: Bool
    /// The text the record was expanded with, and the line it was expanded from, kept across saves. Nil for a record
    /// that came back changed, as from undo, whose line before is not known.
    public private(set) var opened: (text: String, line: String)?
    /// The record's first problem, named with the file line its row starts on ("Line 4: …"), or nil when it has none.
    public internal(set) var problem: Diagnostic?
    private let ownUndo = BlockableUndoManager()
    private var focusObservation: NSKeyValueObservation?
    /// The check of the text waiting for a pause in typing, or running (`RecordListView`).
    var validation: Task<Void, Never>?
    /// The lengths of the collapsed parts of the text, to tell when collapsing in the record changed its height.
    private var hiddenLengths: [Int] = []
    /// Space between the border and the editor.
    static let inset: CGFloat = 1

    /// After every change to the text, typed or set.
    var onTextChange: (() -> Void)?
    /// Collapsing or expanding part of the text changed how tall it is.
    var onFoldChange: (() -> Void)?
    /// Escape in the record.
    var onEscape: (() -> Void)?
    /// The record's text view became the first responder, such as from a click in it.
    var onFocus: (() -> Void)?
    /// Find, Find Next and Find Previous in the record, which the list's find bar handles.
    var onFind: ((NSTextFinder.Action) -> Void)? {
        get { (editor.textView as? RecordTextView)?.onFind }
        set { (editor.textView as? RecordTextView)?.onFind = newValue }
    }
    /// Scrolling up or down that the record leaves to the list, as it shows all its text.
    var onScroll: ((RecordScroll) -> Void)? {
        get { (editor.textView as? RecordTextView)?.onScroll }
        set { (editor.textView as? RecordTextView)?.onScroll = newValue }
    }

    init(line: Int, fileLine: Int? = nil, original: String, text: String, isChanged: Bool, context: RecordContext = .none,
         grammar: Grammar?, tokenizer: (any Tokenizer)? = nil, font: NSFont, indentWidth: Int?) {
        self.line = line
        self.fileLine = fileLine ?? line
        self.context = context
        self.original = original
        self.isChanged = isChanged
        opened = isChanged ? nil : (text, original)
        editor = EditorView(text: text, grammar: grammar, textView: RecordTextView(usingTextLayoutManager: true),
                            scrollView: RecordScrollView())
        super.init(frame: NSRect(x: 0, y: 0, width: 400, height: 100))
        let textView = editor.textView
        textView.font = font
        // The list's undo manager holds expanding and collapsing; typing is undone here, while the record has focus.
        textView.delegate = self
        editor.controller.indentWidth = indentWidth
        // The gutter keeps its collapse controls and problem dots, without numbers: the list's row has the line's.
        editor.controller.lineLabel = { _ in nil }
        // Colored as one expanded record by a tokenizer, for a type without a grammar, such as CSV, now or once the
        // list gets one.
        if grammar == nil {
            editor.controller.expandedRanges = { [weak textView] in
                [NSRange(location: 0, length: (textView?.string as NSString?)?.length ?? 0)]
            }
            if let tokenizer { editor.controller.tokenizer = tokenizer }
        }
        // The gutter redraws on the controller's changes; collapsing a part also changes the record's height.
        let redrawGutter = editor.controller.onChange
        editor.controller.onChange = { [weak self] in
            redrawGutter?()
            self?.controllerChanged()
        }
        editor.gutter.ruleThickness = 28
        editor.scrollView.borderType = .noBorder
        editor.scrollView.autohidesScrollers = true
        editor.scrollView.horizontalScrollElasticity = .none
        editor.scrollView.frame = bounds.insetBy(dx: Self.inset, dy: Self.inset)
        editor.scrollView.autoresizingMask = [.width, .height]
        addSubview(editor.scrollView)
        wantsLayer = true
        layer?.borderWidth = 1
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Record on line \(self.fileLine + 1)")
    }

    /// Moves the record to another line, whose row starts on `fileLine`, as when lines before it are deleted or added,
    /// or change how many file lines they span. Its problem's file line moves as far as its row's start did.
    func move(toLine line: Int, fileLine: Int) {
        guard line != self.line || fileLine != self.fileLine else { return }
        let old = (line: self.line, fileLine: self.fileLine)
        self.line = line
        self.fileLine = fileLine
        if fileLine != old.fileLine { setAccessibilityLabel("Record on line \(fileLine + 1)") }
        problem = problem.map {
            LineProblem(line: old.line, diagnostic: $0).moved(to: line, fileLine: old.fileLine, newFileLine: fileLine).diagnostic
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not supported") }

    /// The record's text. Setting it counts as a change, as typing does.
    public var text: String {
        get { editor.textView.string }
        set {
            editor.textView.string = newValue
            textDidChange(Notification(name: NSText.didChangeNotification, object: editor.textView))
        }
    }

    public override var undoManager: UndoManager? { ownUndo }

    /// Whether the text can't be changed: not by typing, nor by undo and redo of the typing before, which stay for when
    /// it can again (`RecordListView.isReadOnly`).
    var isReadOnly: Bool {
        get { ownUndo.isBlocked }
        set {
            ownUndo.isBlocked = newValue
            editor.textView.isEditable = !newValue
        }
    }

    public override var wantsUpdateLayer: Bool { true }

    public override func updateLayer() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.borderColor = NSColor.separatorColor.cgColor
            layer?.backgroundColor = NSColor.textBackgroundColor.cgColor
        }
    }

    /// Where the longest line laid out by `contentHeight(upTo:)` ends, in the text container.
    private var longestLine: CGFloat = 0

    /// The height the text needs at the record's width, in points, with the border. Only the text up to `limit` is
    /// laid out, so a long record costs no more than what fits: past it, the height is somewhere over `limit`.
    func contentHeight(upTo limit: CGFloat = .greatestFiniteMagnitude) -> CGFloat {
        let textView = editor.textView
        // A scroller that is always there takes its own space, under the text.
        let scroller = !wrapsLines && editor.scrollView.scrollerStyle == .legacy
            ? NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy) : 0
        let extra = textView.textContainerInset.height * 2 + Self.inset * 2 + scroller
        guard let layoutManager = textView.textLayoutManager else { return ceil(textView.intrinsicContentSize.height + extra) }
        var bottom: CGFloat = 0
        var right: CGFloat = 0
        defer { longestLine = right }
        layoutManager.enumerateTextLayoutFragments(from: layoutManager.documentRange.location,
                                                   options: [.ensuresLayout, .ensuresExtraLineFragment]) { fragment in
            bottom = max(bottom, fragment.layoutFragmentFrame.maxY)
            for line in fragment.textLineFragments {
                right = max(right, fragment.layoutFragmentFrame.minX + line.typographicBounds.maxX)
            }
            return bottom + extra <= limit
        }
        return ceil(bottom + extra)
    }

    /// Makes the text view as wide as its longest line when lines don't wrap, so it scrolls sideways. AppKit does this
    /// only for text that is about as tall as the window, not for a tall record shown whole. After `contentHeight(upTo:)`,
    /// which lays the text out.
    func fitWidth() {
        guard let textView = editor.textView as? RecordTextView else { return }
        guard !wrapsLines, !scrolls else {
            textView.fittedWidth = nil
            return
        }
        let insets = editor.scrollView.contentView.contentInsets
        let room = editor.scrollView.contentSize.width - insets.left - insets.right
        let width = max(room, ceil(longestLine + textView.textContainerInset.width * 2
                                   + (textView.textContainer?.lineFragmentPadding ?? 0)))
        textView.fittedWidth = width
        if textView.frame.width != width { textView.setFrameSize(NSSize(width: width, height: textView.frame.height)) }
    }

    private func controllerChanged() {
        let lengths = editor.controller.state.hiddenRanges.map(\.length)
        guard lengths != hiddenLengths else { return }
        hiddenLengths = lengths
        onFoldChange?()
    }

    /// Whether the text fits the record's height, or it scrolls. A record that fits has no scroller, so scrolling
    /// over it scrolls the list.
    var scrolls = true {
        didSet {
            guard scrolls != oldValue else { return }
            editor.scrollView.hasVerticalScroller = scrolls
            editor.scrollView.verticalScrollElasticity = scrolls ? .automatic : .none
        }
    }

    /// Whether long lines wrap to the record's width, or stay whole and scroll sideways.
    var wrapsLines = true {
        didSet {
            guard wrapsLines != oldValue else { return }
            (editor.textView as? RecordTextView)?.fittedWidth = nil
            setWrapping(wrapsLines, of: editor.textView, in: editor.scrollView)
            editor.scrollView.horizontalScrollElasticity = wrapsLines ? .none : .automatic
        }
    }

    /// Whether the record's text view has the focus.
    var hasFocus: Bool {
        guard let responder = window?.firstResponder as? NSView else { return false }
        return responder.isDescendant(of: self)
    }

    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        focusObservation = window?.observe(\.firstResponder, options: [.new]) { [weak self] window, _ in
            MainActor.assumeIsolated {
                guard let self, window.firstResponder === self.editor.textView else { return }
                self.onFocus?()
            }
        }
    }

    // MARK: Text view delegate

    public func undoManager(for view: NSTextView) -> UndoManager? { ownUndo }

    public func textDidChange(_ notification: Notification) {
        if let opened = openedLineForText { isChanged = opened != original } else { isChanged = true }
        onTextChange?()
    }

    /// The line the record was expanded from, when its text is what it was expanded with again; otherwise nil.
    public var openedLineForText: String? {
        guard let opened else { return nil }
        let text = editor.textView.string
        // Lengths first, which is cheap, as typing usually changes it.
        guard (text as NSString).length == (opened.text as NSString).length, text == opened.text else { return nil }
        return opened.line
    }

    // The editor's controller is the text view's delegate elsewhere: ask it as it would be asked.

    public func textView(_ textView: NSTextView, shouldChangeTextInRanges affectedRanges: [NSValue],
                         replacementStrings: [String]?) -> Bool {
        editor.controller.textView(textView, shouldChangeTextInRanges: affectedRanges, replacementStrings: replacementStrings)
    }

    public func textView(_ textView: NSTextView, willChangeSelectionFromCharacterRanges oldRanges: [NSValue],
                         toCharacterRanges newRanges: [NSValue]) -> [NSValue] {
        editor.controller.textView(textView, willChangeSelectionFromCharacterRanges: oldRanges, toCharacterRanges: newRanges)
    }

    public func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard selector == #selector(NSResponder.cancelOperation(_:)) else {
            return editor.controller.textView(textView, doCommandBy: selector)
        }
        onEscape?()
        return true
    }
}

/// An expanded record's scroll view. A gesture the record can't scroll by, such as up and down over a record that fits
/// its rows, scrolls the list instead, which a scroll view that scrolls the other way would keep to itself.
final class RecordScrollView: NSScrollView {
    /// Whether the gesture under way, and its momentum, goes to the list. Nil until it moves.
    private var passesOn: Bool?

    override func scrollWheel(with event: NSEvent) {
        if event.phase.contains(.began) || event.phase.contains(.mayBegin) || (event.phase.isEmpty && event.momentumPhase.isEmpty) {
            passesOn = nil
        }
        if passesOn == nil { passesOn = passesOn(dx: event.scrollingDeltaX, dy: event.scrollingDeltaY) }
        if passesOn == true { nextResponder?.scrollWheel(with: event) } else { super.scrollWheel(with: event) }
    }

    /// Whether the list scrolls by a movement instead of the record, or nil when there is none.
    func passesOn(dx: CGFloat, dy: CGFloat) -> Bool? {
        guard dx != 0 || dy != 0 else { return nil }
        guard abs(dx) > abs(dy) else { return !hasVerticalScroller }
        // Text that fits leaves sideways scrolling to the list's rows.
        let insets = contentView.contentInsets
        return !hasHorizontalScroller || (documentView?.frame.width ?? 0) <= contentSize.width - insets.left - insets.right
    }
}

/// How a record asks the list to scroll up or down.
enum RecordScroll {
    /// Until this part of the record's text view is in sight.
    case to(NSRect)
    /// A page up or down.
    case page(down: Bool)
    /// As a drag that selects text goes past the window's edge.
    case drag(NSEvent)
}

/// An expanded record's text view. Find, Find Next and Find Previous go to the list's find bar, which also searches
/// the records, rather than to a find bar inside the record. Scrolling up and down also goes to the list, as the record
/// shows all its text: without that, the caret would leave the window.
final class RecordTextView: NSTextView {
    var onFind: ((NSTextFinder.Action) -> Void)?
    var onScroll: ((RecordScroll) -> Void)?
    /// The width of the longest line, which the view keeps while lines don't wrap: AppKit otherwise sets it back.
    var fittedWidth: CGFloat?

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(NSSize(width: fittedWidth ?? newSize.width, height: newSize.height))
    }

    /// AppKit calls this with the end of the selection that moves, after typing and after moving the caret.
    override func scrollRangeToVisible(_ range: NSRange) {
        super.scrollRangeToVisible(range)
        guard let onScroll, let rect = firstLineRect(of: range) else { return }
        onScroll(.to(rect))
    }

    /// Where a range's first line is in the view, in sight or not: `firstRect(forCharacterRange:actualRange:)` gives
    /// nothing for text out of sight.
    private func firstLineRect(of range: NSRange) -> NSRect? {
        guard let layout = textLayoutManager, let content = layout.textContentManager,
              let start = content.location(content.documentRange.location, offsetBy: range.location),
              let end = content.location(start, offsetBy: range.length),
              let textRange = NSTextRange(location: start, end: end) else { return nil }
        layout.ensureLayout(for: textRange)
        var found: NSRect?
        layout.enumerateTextSegments(in: textRange, type: .standard, options: []) { _, rect, _, _ in
            found = rect
            return false
        }
        return found?.offsetBy(dx: textContainerOrigin.x, dy: textContainerOrigin.y)
    }

    /// Whether the record scrolls its own text up and down, being taller than its rows.
    private var scrollsItself: Bool { enclosingScrollView?.hasVerticalScroller == true }

    override func scrollPageUp(_ sender: Any?) { page(down: false) { super.scrollPageUp(sender) } }
    override func scrollPageDown(_ sender: Any?) { page(down: true) { super.scrollPageDown(sender) } }
    override func pageUp(_ sender: Any?) { page(down: false) { super.pageUp(sender) } }
    override func pageDown(_ sender: Any?) { page(down: true) { super.pageDown(sender) } }

    private func page(down: Bool, itself: () -> Void) {
        if let onScroll, !scrollsItself { onScroll(.page(down: down)) } else { itself() }
    }

    override func scrollToBeginningOfDocument(_ sender: Any?) { scrollRangeToVisible(NSRange(location: 0, length: 0)) }
    override func scrollToEndOfDocument(_ sender: Any?) {
        scrollRangeToVisible(NSRange(location: (string as NSString).length, length: 0))
    }

    override func autoscroll(with event: NSEvent) -> Bool {
        let scrolled = super.autoscroll(with: event)
        onScroll?(.drag(event))
        return scrolled
    }

    private func listAction(_ item: NSValidatedUserInterfaceItem) -> NSTextFinder.Action? {
        guard onFind != nil, item.action == #selector(performTextFinderAction(_:)),
              let action = NSTextFinder.Action(rawValue: item.tag), RecordTable.findActions.contains(action) else { return nil }
        return action
    }

    override func performTextFinderAction(_ sender: Any?) {
        guard let item = sender as? NSValidatedUserInterfaceItem, let action = listAction(item) else {
            return super.performTextFinderAction(sender)
        }
        onFind?(action)
    }

    override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        listAction(item) != nil || super.validateUserInterfaceItem(item)
    }
}

/// Undo that does nothing, and offers nothing, while blocked: a record's own while it is read-only, and the document's
/// while work runs on every line of the record list (Format).
public final class BlockableUndoManager: UndoManager {
    public var isBlocked = false

    public override var canUndo: Bool { !isBlocked && super.canUndo }
    public override var canRedo: Bool { !isBlocked && super.canRedo }

    public override func undo() {
        guard !isBlocked else { return }
        super.undo()
    }

    public override func redo() {
        guard !isBlocked else { return }
        super.redo()
    }

    public override func undoNestedGroup() {
        guard !isBlocked else { return }
        super.undoNestedGroup()
    }
}
