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
    /// Expanded records in the editor. Nil for the record list and the simplified view.
    private(set) var recordEditor: RecordEditor?
    /// The record list's problems, in line order.
    private var lineProblems: [LineProblem] = []
    /// The file, as it was, that couldn't be mapped for the record list, so the list isn't tried again until it changes.
    private var unmappableFile: FileVersion?
    /// Whether unsaved edits are being saved so the record list can show.
    private var isSavingForList = false
    /// Whether the window has closed. A save that ends afterwards, or a change of type, then changes nothing.
    private var isClosed = false

    /// The file text, when records are expanded.
    private var expandedFileText: FileText? {
        recordEditor.flatMap { $0.records.isEmpty ? nil : $0.fileText }
    }
    private let banner: NSView
    let statusBar: NSView

    init(document: Document, settings: AppSettings = .shared) {
        source = document
        self.settings = settings
        let text = document.text
        (surface, unmappableFile) = Self.makeSurface(
            Self.surfaceKind(for: document, length: text.utf16.count), for: document, text: text, font: settings.font)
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
        document.onStateChange = { [weak self] in self?.stateChanged() }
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

    private enum SurfaceKind { case editor, list, simplified }

    /// A file at one moment, told apart by its modification date.
    private struct FileVersion: Equatable {
        let url: URL?
        let date: Date?

        @MainActor init(_ document: Document) {
            url = document.fileURL
            date = document.fileModificationDate
        }
    }

    /// Small files get the editor. Large JSONL in UTF-8 or ASCII with LF or CRLF gets the record list,
    /// and other large files the simplified view. The list reads its rows from the file, so it also needs
    /// the file to hold the text: no unsaved edits, no change on disk waiting, unless `ignoringEdits`,
    /// and a file that can be mapped. A document in line mode gets the list while its type has records.
    private static func surfaceKind(for document: Document, length: Int, unmappable: FileVersion? = nil,
                                    ignoringEdits: Bool = false) -> SurfaceKind {
        if document.isLineMode { return document.bundle?.recordExpander != nil ? .list : .simplified }
        guard length > largeFileLimit else { return .editor }
        guard document.bundle?.recordExpander != nil, canUseList(document) else { return .simplified }
        let fileIsCurrent = ignoringEdits || (!document.hasUnautosavedChanges && document.problem != .changedOnDisk)
        return fileIsCurrent && unmappable != FileVersion(document) ? .list : .simplified
    }

    private func surfaceKind(ignoringEdits: Bool = false) -> SurfaceKind {
        Self.surfaceKind(for: source, length: surface.textView.string.utf16.count, unmappable: unmappableFile,
                         ignoringEdits: ignoringEdits)
    }

    /// Whether the file can be read as a record list: saved, in UTF-8 or ASCII, with LF or CRLF line endings.
    private static func canUseList(_ document: Document) -> Bool {
        let format = document.format
        return document.fileURL != nil && format.encoding == .utf8 && (format.lineEnding == .lf || format.lineEnding == .crlf)
    }

    /// The surface of a kind, and the file if it couldn't be mapped for the list, which then gives the simplified view.
    /// The list puts the document in line mode, if it isn't already.
    private static func makeSurface(_ kind: SurfaceKind, for document: Document, text: String,
                                    font: NSFont) -> (any TextSurface, unmappable: FileVersion?) {
        switch kind {
        case .editor:
            return (EditorView(text: text), nil)
        case .list:
            if document.isLineMode || document.enterLineMode(), let lines = document.lines {
                return (RecordListView(file: lines.file, text: "", grammar: document.bundle?.grammar, font: font), nil)
            }
            return (LargeTextView(text: text), FileVersion(document))
        case .simplified:
            return (LargeTextView(text: text), nil)
        }
    }

    private var currentKind: SurfaceKind {
        surface is EditorView ? .editor : surface is RecordListView ? .list : .simplified
    }

    /// Swaps in a new editing area for `text`, such as after a reload or a change of type.
    /// Undo is cleared, as its actions belong to the old text view.
    private func replaceSurface(text: String) {
        NotificationCenter.default.removeObserver(self, name: nil, object: surface.textView)
        NotificationCenter.default.removeObserver(self, name: nil, object: surface.textView.textStorage)
        stopWork()
        status.diagnostics = nil
        status.totalProblems = nil
        let index = stack.arrangedSubviews.firstIndex(of: surface.scrollView) ?? 1
        // Resign the old text view first, so nothing such as Writing Tools keeps working on it once it's gone.
        window?.makeFirstResponder(nil)
        surface.scrollView.removeFromSuperview()
        let kind = Self.surfaceKind(for: source, length: text.utf16.count, unmappable: unmappableFile)
        let (made, unmappable) = Self.makeSurface(kind, for: source, text: text, font: settings.font)
        surface = made
        if let unmappable { unmappableFile = unmappable }
        stack.insertArrangedSubview(surface.scrollView, at: index)
        connectSurface()
        source.undoManager?.removeAllActions()
    }

    /// Stops checking the text, and the record list scanning and searching.
    private func stopWork() {
        (surface as? RecordListView)?.close()
        validation?.cancel()
        validation = nil
        lineProblems = []
        status.isChecking = false
        status.goingToLine = nil
    }

    /// Settings for the text view, or just the font for the record list, whose rows never wrap
    /// and whose hidden text view is never shown.
    private func applySettings() {
        if let list = surface as? RecordListView {
            list.font = settings.font
        } else {
            settings.apply(to: surface.textView, in: surface.scrollView)
        }
    }

    public override func close() {
        isClosed = true
        stopWork()
        super.close()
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
        if let list = surface as? RecordListView {
            list.onSelectLine = { [weak self] _ in self?.refreshPosition() }
            list.onPendingLineChange = { [weak self] line in self?.status.goingToLine = line.map { $0 + 1 } }
            list.onScanned = { [weak self] lines in
                self?.source.linesScanned(lines)
                self?.checkLines(lines)
            }
            // Scanning comes first, then checking. Either way the lines aren't all checked yet.
            status.isChecking = true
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
        applySettings()
        window?.initialFirstResponder = surface.focusView
        window?.makeFirstResponder(surface.focusView)
    }

    /// Replaces the text after the file was reloaded, keeping the caret where possible.
    private func reload() {
        isReloading = true
        defer { isReloading = false }
        let text = source.reloadedText
        let caret = min(surface.textView.selectedRange().location, text.utf16.count)
        let kind = Self.surfaceKind(for: source, length: text.utf16.count, unmappable: unmappableFile)
        if kind == currentKind, !(surface is RecordListView) {
            surface.textView.string = text
            recordEditor?.reset()
        } else {
            // The record list maps the file, so it starts again from the new file.
            replaceSurface(text: text)
        }
        surface.textView.setSelectedRange(NSRange(location: caret, length: 0))
        applySettings()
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

    /// The bundle whose language features are in use. Large files have none, including in the record list.
    var bundle: (any LanguageBundle)? { surface is EditorView ? source.bundle : nil }

    /// The file type shown, including for the record list, which has none of the language features yet,
    /// and for the simplified view while it waits to become the list.
    var typeBundle: (any LanguageBundle)? { surface is LargeTextView && !isWaitingForList ? nil : source.bundle }

    /// Whether the simplified view shows only until the file holds the text: the type chosen makes a record list,
    /// but unsaved edits or a change on disk keep it from reading the file.
    ///
    /// While it waits, the view becomes the list as soon as the file holds the text, when the document's state
    /// changes: after any save that works (the save for the list, Try Again, Keep Mine then saved, an autosave)
    /// or Use Their Version. Choosing the type again, or turning it back on in Settings, tries the save again.
    /// Nothing else switches it; other Settings changes only apply the settings.
    private var isWaitingForList: Bool {
        currentKind == .simplified && surfaceKind(ignoringEdits: true) == .list
    }

    /// After the document's problem changes, including after every save that works.
    private func stateChanged() {
        refreshStatus()
        if !isClosed, currentKind == .simplified, surfaceKind() == .list { applyType() }
    }

    private func applyType() {
        guard !isClosed else { return }
        // A large file switches between the record list and the simplified view when its type changes.
        let wanted = surfaceKind()
        if currentKind != .editor, wanted != currentKind {
            // The list holds no text: leaving it decodes the file.
            if currentKind == .list, !leaveLineMode() { return }
            replaceSurface(text: currentKind == .list ? source.reloadedText : surface.textView.string)
            refreshStatus()
        } else if currentKind == .simplified, surfaceKind(ignoringEdits: true) == .list {
            saveForList()
        }
        status.typeID = typeBundle?.info.id ?? Document.plainTextID
        status.canChooseType = !(surface is LargeTextView) || Self.canUseList(source)
        status.onlyListTypes = currentKind != .editor
        window?.toolbar?.validateVisibleItems()
        guard let editor = surface as? EditorView else {
            NotificationCenter.default.post(name: Self.typeDidChange, object: self)
            return
        }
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

    /// Takes the document out of line mode, for a type without records. Changes are saved first, then the type
    /// is applied again. False while that save runs, or when the file isn't text Plainview can decode, which is
    /// shown as a notice; the list stays then.
    private func leaveLineMode() -> Bool {
        guard source.isLineMode else { return true }
        if source.hasUnautosavedChanges {
            source.saveNow { [weak self] in
                guard let self, !isClosed, !source.hasUnautosavedChanges else { return }
                applyType()
            }
            return false
        }
        do {
            try source.leaveLineMode()
            return true
        } catch {
            source.show(notice: error.localizedDescription)
            return false
        }
    }

    /// Saves unsaved edits so the record list, which reads the file, can show them. Once only: a save that fails,
    /// or a change on disk, leaves the simplified view waiting for the file to hold the text (see `isWaitingForList`).
    private func saveForList() {
        guard !isSavingForList, source.hasUnautosavedChanges, source.problem != .changedOnDisk else { return }
        isSavingForList = true
        source.saveNow { [weak self] in
            guard let self, !isClosed else { return }
            isSavingForList = false
            if surfaceKind() == .list { applyType() }
        }
    }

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

    /// Checks every line of the record list in the background, showing problems as they are found.
    private func checkLines(_ lines: LineList) {
        validation?.cancel()
        guard let expander = typeBundle?.recordExpander, let list = surface as? RecordListView else {
            status.isChecking = false
            return
        }
        let checker = LineChecker(expander: expander)
        validation = Task { [weak self, weak list] in
            // Only the newest result matters. The final one is yielded last, so it is never dropped.
            let results = AsyncStream<(LineChecker.Result, isFinal: Bool)>(bufferingPolicy: .bufferingNewest(1)) { continuation in
                let work = Task.detached(priority: .utility) {
                    let final = checker.check(lines, isCancelled: { Task.isCancelled }) { continuation.yield(($0, false)) }
                    if !Task.isCancelled { continuation.yield((final, true)) }
                    continuation.finish()
                }
                continuation.onTermination = { _ in work.cancel() }
            }
            for await (result, isFinal) in results {
                guard let self, let list, !Task.isCancelled, surface === list else { return }
                show(result, in: list)
                if isFinal { status.isChecking = false }
            }
        }
    }

    /// The record list's checking, while it is the surface.
    var checkingForTesting: Task<Void, Never>? { surface is RecordListView ? validation : nil }

    private func show(_ result: LineChecker.Result, in list: RecordListView) {
        lineProblems = result.problems
        var byLine: [Int: Diagnostic] = [:]
        for problem in result.problems where byLine[problem.line]?.severity != .error {
            byLine[problem.line] = problem.diagnostic
        }
        list.problems = byLine
        status.diagnostics = result.problems.map(\.diagnostic)
        status.totalProblems = result.errors + result.warnings
    }

    private func show(_ diagnostics: [Diagnostic]) {
        status.diagnostics = diagnostics
        (surface as? EditorView)?.controller.diagnostics = diagnostics
    }

    private func showFirstProblem() {
        if let list = surface as? RecordListView {
            guard let first = lineProblems.first(where: { $0.diagnostic.severity == .error }) ?? lineProblems.first else { return }
            list.select(line: first.line)
            window?.makeFirstResponder(surface.focusView)
            return
        }
        guard let problems = status.diagnostics else { return }
        if let first = problems.first(where: { $0.severity == .error }) ?? problems.first { go(to: first) }
    }

    func showFirstProblemForTesting() { showFirstProblem() }

    private func go(to problem: Diagnostic) {
        let length = surface.textView.string.utf16.count
        let start = min(problem.range.location, length)
        let range = NSRange(location: start, length: min(problem.range.length, length - start))
        (surface as? EditorView)?.controller.reveal(range)
        surface.textView.setSelectedRange(range)
        surface.textView.scrollRangeToVisible(range)
        window?.makeFirstResponder(surface.focusView)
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
        case #selector(goToLine(_:)): !(surface is LargeTextView) && window?.attachedSheet == nil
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
        // The record list's text can't be changed yet; its menus and buttons are off.
        guard !(surface is RecordListView) else { return }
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

    // MARK: Go to Line

    @objc func goToLine(_ sender: Any?) {
        guard let window, window.attachedSheet == nil else { return }
        GoToLineSheet().begin(for: window) { [weak self] number in self?.go(toLine: number) }
    }

    /// Goes to a one-based file line: a row of the record list, or the start of a line in the editor,
    /// where expanded records take more than one line. Past the end, the last line.
    func go(toLine number: Int) {
        if let list = surface as? RecordListView {
            list.select(line: number - 1)
            window?.makeFirstResponder(list.focusView)
            return
        }
        guard let editor = surface as? EditorView else { return }
        let lines = editor.controller.lines
        // The first editor line at or past the file line. File lines only increase down the editor, so a binary search.
        var low = 0, high = lines.count - 1
        while low < high {
            let middle = (low + high) / 2
            if (recordEditor?.fileLine(ofEditorLine: middle) ?? middle + 1) >= number { high = middle } else { low = middle + 1 }
        }
        go(to: Diagnostic(range: NSRange(location: lines.starts[low], length: 0), message: ""))
    }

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
        if let list = surface as? RecordListView {
            status.position = nil
            status.line = list.selectedLine.map { $0 + 1 }
            return
        }
        status.line = nil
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
                self.applySettings()
                // Turning a type on or off can also switch a large file between the list and the simplified view.
                if self.status.typeID != (self.typeBundle?.info.id ?? Document.plainTextID)
                    || (self.currentKind != .editor && self.surfaceKind() != self.currentKind) {
                    self.applyType()
                }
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
