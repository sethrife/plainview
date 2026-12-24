import AppKit
import Observation
import PlainviewEditor
import PlainviewKit
import SwiftUI

/// Lets the status bar, which is created first, call the window controller.
@MainActor
private final class StatusActions {
    var showFirstProblem: (() -> Void)?
}

/// Shows one document: problem banner, editing area and status bar.
public final class DocumentWindowController: NSWindowController {
    /// Larger files use `LargeTextView`. TextKit 2 becomes very slow somewhere above 6 MB.
    static let largeFileLimit = 5_000_000

    public private(set) var surface: any TextSurface
    let status = WindowStatus()
    private let source: Document
    private let settings: AppSettings
    private let stack = NSStackView()
    private var isReloading = false
    private var editCount = 0
    private var validation: Task<Void, Never>?
    private var toolbar: WindowToolbar?
    /// Expanded records in the editor. Nil for the large-file view.
    private(set) var recordEditor: RecordEditor?

    /// The file text, when records are expanded.
    private var expandedFileText: FileText? {
        recordEditor.flatMap { $0.records.isEmpty ? nil : $0.fileText }
    }
    private let banner: NSView
    let statusBar: NSView

    init(document: Document, settings: AppSettings = .shared) {
        source = document
        self.settings = settings
        surface = Self.makeSurface(text: document.text)
        banner = NSHostingView(rootView: ProblemBanner(status: status, document: document))
        let actions = StatusActions()
        statusBar = NSHostingView(rootView: StatusBar(
            status: status, chooseType: { document.chooseType($0) }, showFirstProblem: { actions.showFirstProblem?() }))

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 760, height: 560),
            styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.tabbingMode = .preferred
        window.tabbingIdentifier = "PlainviewDocument"
        // Drafts reopen through `DocumentController`; saved files are not reopened.
        window.isRestorable = false
        window.center()
        super.init(window: window)
        shouldCascadeWindows = true

        stack.orientation = .vertical
        stack.spacing = 0
        stack.alignment = .leading
        stack.distribution = .fill
        stack.addArrangedSubview(banner)
        stack.addArrangedSubview(surface.scrollView)
        stack.addArrangedSubview(statusBar)
        for view in [banner, statusBar] { fillWidth(view) }
        banner.isHidden = true
        window.contentView = stack
        let toolbar = WindowToolbar(target: self)
        self.toolbar = toolbar
        window.toolbarStyle = .unifiedCompact
        window.toolbar = toolbar.toolbar

        actions.showFirstProblem = { [weak self] in self?.showFirstProblem() }
        document.onTypeChange = { [weak self] in self?.applyType() }
        document.onStateChange = { [weak self] in self?.refreshStatus() }
        document.onReload = { [weak self] in self?.reload() }
        connectSurface()
        observeSettings()
        applyType()
        refreshStatus()
        // A tab dragged into its own window becomes key there, so this also covers new windows made that way.
        NotificationCenter.default.addObserver(self, selector: #selector(showTabBar),
                                               name: NSWindow.didBecomeKeyNotification, object: window)
    }

    /// A new window joins the frontmost Plainview window as a tab. AppKit does this by itself only while
    /// Plainview is the active app.
    public override func showWindow(_ sender: Any?) {
        if let window, !window.isVisible, (window.tabbedWindows?.count ?? 1) <= 1,
           let front = NSApp.orderedWindows.first(where: {
               $0 !== window && $0.isVisible && $0.windowController is DocumentWindowController
           }) {
            front.addTabbedWindow(window, ordered: .above)
        }
        super.showWindow(sender)
        showTabBar()
    }

    /// The tab bar always shows, with its + button, even with one tab. AppKit hides it for a single tab otherwise.
    @objc private func showTabBar() {
        guard let window, window.tabGroup?.isTabBarVisible == false else { return }
        window.toggleTabBar(nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not supported") }

    private static func makeSurface(text: String) -> any TextSurface {
        text.utf16.count > largeFileLimit ? LargeTextView(text: text) : EditorView(text: text)
    }

    private func fillWidth(_ view: NSView) {
        view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
    }

    // MARK: Connecting the text view

    private func connectSurface() {
        let textView = surface.textView
        if let editor = surface as? EditorView {
            let records = RecordEditor(controller: editor.controller)
            records.options = { [settings] in FormatOptions(tabWidth: settings.tabWidth) }
            records.onProblem = { [weak self] problem in
                guard let self else { return }
                NSSound.beep()
                // Added to the problems already shown, which stay. The record's own problem is usually among them.
                let shown = status.diagnostics ?? []
                if !shown.contains(where: { $0.range.location == problem.range.location }) {
                    show((shown + [problem]).sorted { $0.range.location < $1.range.location })
                }
                go(to: problem)
            }
            records.onNotice = { [weak self] notice in
                guard let self else { return }
                // A save problem matters more than a notice, so it stays.
                switch source.problem {
                case nil, .notice: source.show(notice: notice)
                default: NSSound.beep()
                }
            }
            recordEditor = records
        } else {
            recordEditor = nil
        }
        source.textSource = { [unowned textView, weak self] in self?.recordEditor?.savedText ?? textView.string }
        source.textPrefixSource = { [unowned textView, weak self] length in
            self?.recordEditor?.savedPrefix(length) ?? String(textView.string.prefix(length))
        }
        let center = NotificationCenter.default
        // The storage reports every change. The text view's own notification can miss undo.
        center.addObserver(self, selector: #selector(storageChanged(_:)),
                           name: NSTextStorage.didProcessEditingNotification, object: textView.textStorage)
        center.addObserver(self, selector: #selector(selectionChanged),
                           name: NSTextView.didChangeSelectionNotification, object: textView)
        surface.scrollView.setContentHuggingPriority(.defaultLow, for: .vertical)
        fillWidth(surface.scrollView)
        textView.setSelectedRange(NSRange(location: 0, length: 0))
        settings.apply(to: textView, in: surface.scrollView)
        window?.initialFirstResponder = textView
        window?.makeFirstResponder(textView)
    }

    /// Replaces the text after the file was reloaded, keeping the caret where possible.
    private func reload() {
        isReloading = true
        defer { isReloading = false }
        let text = source.reloadedText
        let caret = min(surface.textView.selectedRange().location, text.utf16.count)
        if (surface is LargeTextView) == (text.utf16.count > Self.largeFileLimit) {
            surface.textView.string = text
            recordEditor?.reset()
        } else {
            NotificationCenter.default.removeObserver(self, name: nil, object: surface.textView)
            NotificationCenter.default.removeObserver(self, name: nil, object: surface.textView.textStorage)
            let index = stack.arrangedSubviews.firstIndex(of: surface.scrollView) ?? 1
            // Resign the old text view first, so nothing such as Writing Tools keeps working on it once it's gone.
            window?.makeFirstResponder(nil)
            surface.scrollView.removeFromSuperview()
            surface = Self.makeSurface(text: text)
            stack.insertArrangedSubview(surface.scrollView, at: index)
            connectSurface()
        }
        surface.textView.setSelectedRange(NSRange(location: caret, length: 0))
        settings.apply(to: surface.textView, in: surface.scrollView)
        source.undoManager?.removeAllActions()
        applyType()
        refreshStatus()
    }

    @objc private func storageChanged(_ notification: Notification) {
        guard !isReloading, let storage = notification.object as? NSTextStorage,
              storage.editedMask.contains(.editedCharacters) else { return }
        source.textDidChange()
        editCount += 1
        scheduleValidation()
        // Expanding, collapsing and undo can leave the text to save as it is on disk. Typing never does,
        // so it isn't compared, which would work out the whole text on every key.
        let undo = surface.textView.undoManager
        let mayMatchDisk = recordEditor?.isChangingRecords == true || undo?.isUndoing == true || undo?.isRedoing == true
        // The text view is still in the middle of this edit, so the interface updates afterwards.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if mayMatchDisk { self.source.textMayMatchDisk() }
            self.refreshStatus()
            if self.source.isPlainviewDraft { self.synchronizeWindowTitleWithDocumentName() }
        }
    }

    // MARK: Language features

    /// The bundle in use. Large files have none.
    var bundle: (any LanguageBundle)? { surface is EditorView ? source.bundle : nil }

    private func applyType() {
        status.typeID = bundle?.info.id ?? Document.plainTextID
        window?.toolbar?.validateVisibleItems()
        guard let editor = surface as? EditorView else { return }
        // A type without records would save the expanded text as it is, so collapse it first.
        if let recordEditor, !recordEditor.records.isEmpty, bundle?.recordExpander == nil {
            recordEditor.replaceAll(with: recordEditor.fileText.text, actionName: "Change File Type")
        }
        recordEditor?.expander = bundle?.recordExpander
        editor.controller.grammar = bundle?.grammar
        editor.controller.indentWidth = bundle?.info.indentWidth
        editor.controller.diagnostics = []
        status.diagnostics = nil
        validate()
        NotificationCenter.default.post(name: Self.typeDidChange, object: self)
    }

    static let typeDidChange = Notification.Name("PlainviewTypeDidChange")

    private func scheduleValidation() {
        validation?.cancel()
        validation = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            if !Task.isCancelled { self?.validate() }
        }
    }

    private func validate() {
        validation?.cancel()
        guard let validator = bundle?.validator else { return }
        let file = expandedFileText
        let text = file?.text ?? surface.textView.string
        let count = editCount
        validation = Task { [weak self] in
            let found = await Task.detached(priority: .utility) { validator.validate(text) }.value
            guard let self, !Task.isCancelled, count == self.editCount else { return }
            self.show(file.flatMap { self.recordEditor?.editorDiagnostics(found, in: $0) } ?? found)
        }
    }

    private func show(_ diagnostics: [Diagnostic]) {
        status.diagnostics = diagnostics
        (surface as? EditorView)?.controller.diagnostics = diagnostics
    }

    private func showFirstProblem() {
        guard let problems = status.diagnostics else { return }
        if let first = problems.first(where: { $0.severity == .error }) ?? problems.first { go(to: first) }
    }

    private func go(to problem: Diagnostic) {
        let length = surface.textView.string.utf16.count
        let start = min(problem.range.location, length)
        let range = NSRange(location: start, length: min(problem.range.length, length - start))
        (surface as? EditorView)?.controller.reveal(range)
        surface.textView.setSelectedRange(range)
        surface.textView.scrollRangeToVisible(range)
        window?.makeFirstResponder(surface.textView)
    }

    /// Formats the document. Does nothing if the type has no formatter.
    func format() async {
        guard let formatter = bundle?.formatter else { return }
        await transform(actionName: "Format", keepsCharacters: true) { .replace(try formatter.format($0, options: $1)) }
    }

    @objc func formatDocument(_ sender: Any?) { Task { await format() } }

    @objc func collapseAll(_ sender: Any?) {
        // An invalid record stays expanded with its problem shown, so collapsing code would hide it.
        guard recordEditor?.collapseAll() != false else { return }
        (surface as? EditorView)?.controller.collapseAll()
    }

    @objc func expandAll(_ sender: Any?) { (surface as? EditorView)?.controller.expandAll() }

    @objc func expandRecord(_ sender: Any?) {
        recordEditor?.expandRecord(at: surface.textView.selectedRange().location)
    }

    @objc func collapseRecord(_ sender: Any?) {
        recordEditor?.collapseRecord(at: surface.textView.selectedRange().location)
    }

    /// Whether the caret is in an expanded record.
    private var caretIsInRecord: Bool {
        recordEditor?.records.record(containing: surface.textView.selectedRange().location) != nil
    }

    func isAvailable(_ action: Selector?) -> Bool {
        switch action {
        case #selector(formatDocument(_:)): bundle?.formatter != nil
        case #selector(collapseAll(_:)): bundle?.grammar != nil || recordEditor?.records.isEmpty == false
        case #selector(expandAll(_:)): bundle?.grammar != nil
        case #selector(expandRecord(_:)): bundle?.recordExpander != nil && !caretIsInRecord
        case #selector(collapseRecord(_:)): caretIsInRecord
        default: true
        }
    }

    func run(_ command: BundleCommand) async {
        await transform(actionName: command.title, selectionOnly: command.scope == .selection, command.run)
    }

    /// Runs `work` in the background, then applies the result as one undo step.
    /// An invalid document stays as it is, and the problem is shown instead.
    private func transform(
        actionName: String, selectionOnly: Bool = false, keepsCharacters: Bool = false,
        _ work: @escaping @Sendable (String, FormatOptions) throws -> BundleCommand.Result
    ) async {
        let textView = surface.textView
        let file = expandedFileText
        if file != nil, let problem = recordEditor?.firstProblem {
            NSSound.beep()
            show([problem])
            go(to: problem)
            return
        }
        let all = NSRange(location: 0, length: textView.string.utf16.count)
        let selected = textView.selectedRange()
        let target = file == nil && selectionOnly && selected.length > 0 ? selected : all
        let text = file?.text ?? (textView.string as NSString).substring(with: target)
        let options = FormatOptions(tabWidth: settings.tabWidth)
        let count = editCount
        let result = await Task.detached(priority: .userInitiated) { Result { try work(text, options) } }.value
        guard count == editCount else { return } // The text changed meanwhile.

        switch result {
        case .success(.replace(let new)):
            let fileCaret = file?.fileOffset(ofEditorOffset: selected.location) ?? selected.location
            let caret = keepsCharacters ? Self.matchingCaret(fileCaret, in: text, new) : fileCaret
            if file != nil, let recordEditor {
                recordEditor.replaceAll(with: new, actionName: actionName)
            } else {
                guard new != text, textView.shouldChangeText(in: target, replacementString: new) else { return }
                textView.textStorage?.replaceCharacters(in: target, with: new)
                textView.didChangeText()
                textView.undoManager?.setActionName(actionName)
            }
            textView.setSelectedRange(NSRange(location: min(caret, textView.string.utf16.count), length: 0))
            textView.scrollRangeToVisible(textView.selectedRange())
        case .success(.newDraft(let new, let bundleID, let notice)):
            guard let controller = NSDocumentController.shared as? DocumentController else { return }
            do {
                let draft = try controller.openDraft(text: new, type: bundleID, display: window?.isVisible == true)
                if let notice { draft.show(notice: notice) }
            } catch { controller.presentError(error) }
        case .failure(let problem as Diagnostic):
            NSSound.beep()
            let location = file?.editorOffset(ofFileOffset: problem.range.location) ?? problem.range.location + target.location
            let moved = Diagnostic(range: NSRange(location: location, length: problem.range.length),
                                   severity: problem.severity, message: problem.message)
            show([moved])
            go(to: moved)
        case .failure(let error):
            NSDocumentController.shared.presentError(error)
        }
    }

    /// Finds the same place after only spacing changed, by counting the other characters before it.
    static func matchingCaret(_ caret: Int, in old: String, _ new: String) -> Int {
        func isSpace(_ unit: UInt16) -> Bool { unit == 0x20 || (0x09...0x0D).contains(unit) }
        var remaining = old.utf16.prefix(caret).count { !isSpace($0) }
        if remaining == 0 { return 0 }
        for (offset, unit) in new.utf16.enumerated() where !isSpace(unit) {
            remaining -= 1
            if remaining == 0 { return offset + 1 }
        }
        return new.utf16.count
    }

    @objc private func selectionChanged() { refreshPosition() }

    // MARK: Status

    private func refreshStatus() {
        status.encoding = source.format.encodingName
        status.lineEnding = source.format.lineEnding.rawValue
        status.isLarge = surface is LargeTextView
        status.problem = source.problem
        status.canConvertToUTF8 = source.format.encoding == .windowsCP1252
        banner.isHidden = source.problem == nil
        refreshPosition()
    }

    private func refreshPosition() {
        guard let editor = surface as? EditorView else {
            status.position = nil
            return
        }
        let caret = editor.textView.selectedRange().location
        let lines = editor.controller.lines
        let line = lines.line(at: caret)
        let before = NSRange(location: lines.starts[line], length: caret - lines.starts[line])
        let column = (editor.textView.string as NSString).substring(with: before).count
        status.position = (recordEditor?.fileLine(ofEditorLine: line) ?? line + 1, column + 1)
    }

    private func observeSettings() {
        withObservationTracking {
            _ = (settings.fontName, settings.fontSize, settings.tabWidth, settings.wrapsLines, settings.disabledBundles)
        } onChange: { [weak self] in
            DispatchQueue.main.async {
                guard let self else { return }
                self.settings.apply(to: self.surface.textView, in: self.surface.scrollView)
                if self.status.typeID != (self.bundle?.info.id ?? Document.plainTextID) { self.applyType() }
                self.observeSettings()
            }
        }
    }

    /// The + button in the tab bar.
    public override func newWindowForTab(_ sender: Any?) {
        NSDocumentController.shared.newDocument(sender)
    }
}

extension DocumentWindowController: NSToolbarItemValidation, NSMenuItemValidation {
    public func validateToolbarItem(_ item: NSToolbarItem) -> Bool { isAvailable(item.action) }

    public func validateMenuItem(_ item: NSMenuItem) -> Bool { isAvailable(item.action) }
}
