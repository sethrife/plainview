import AppKit
import Observation
import PlainviewEditor
import PlainviewKit
import SwiftUI
import Synchronization

/// Lets the status bar, which is created first, call the window controller.
@MainActor
private final class StatusActions {
    var showFirstProblem: (() -> Void)?
    var stopWork: (() -> Void)?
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
    /// Whether unsaved changes in line mode are being saved so the record list can give way to the simplified view.
    private var isSavingToLeaveList = false
    /// The mapped file, by id, that couldn't be decoded to leave the record list, so leaving isn't tried again
    /// until the file changes (a save or a reload maps another).
    private var undecodableFile: UUID?
    /// The type choice the record list was made with, put back when leaving the list fails (see `leaveList()`).
    private var listType: String?
    /// Whether the window has closed. A save that ends afterwards, or a change of type, then changes nothing.
    private var isClosed = false
    /// Whether the window is expanding, collapsing or restoring records in the list, rather than the user typing in one.
    private var isChangingRecords = false
    /// Problems the list reported while collapsing several records, of which only the first is shown.
    private var heldProblems: [Diagnostic]?
    /// Lines of the list checked again since they changed, which a check of the file still under way doesn't know of.
    private var recheckedLines: Set<Int> = []
    /// After typing in a record, whether the document matches the disk again, worked out once typing pauses.
    private var diskComparison: Task<Void, Never>?
    /// Work under way on every line of the list, such as Format, which gives the lines to read instead.
    private var lineWork: Task<Result<(LineList, LineDigest), any Error>, Never>?
    /// Tells the run of `lineWork` under way apart from any before it, whose results and progress are dropped.
    private var lineWorkRun: UUID?
    /// After an undo, working out in the background whether to say it took out changes (`LineChangeNotice`).
    private var undoNoticeCheck: Task<Void, Never>?
    /// The undo and redo steps that keep a file mapped, oldest first (`keepFileStep(_:)`). Weak, so a step the undo
    /// manager drops goes from here too.
    private var fileSteps: [WeakTakenLines] = []
    #if DEBUG
    private(set) var releasedFileStepsForTesting = 0
    #endif

    /// The file text, when records are expanded.
    private var expandedFileText: FileText? {
        recordEditor.flatMap { $0.records.isEmpty ? nil : $0.fileText }
    }
    private let banner: NSView
    let statusBar: NSView
    private let statusActions: StatusActions

    init(document: Document, settings: AppSettings = .shared) {
        source = document
        self.settings = settings
        let text = document.text
        // A large file whose type makes a list goes into line mode first, such as a draft, whose type is only known
        // once it has been read, so it was decoded.
        if text.utf16.count > Self.largeFileLimit, Self.wantsList(document, unmappable: nil), !document.enterLineMode() {
            unmappableFile = FileVersion(document)
        }
        surface = Self.makeSurface(Self.surfaceKind(for: document, length: text.utf16.count), for: document,
                                   text: document.isLineMode ? "" : text, font: settings.font)
        banner = NSHostingView(rootView: ProblemBanner(status: status, document: document))
        let actions = StatusActions()
        statusBar = NSHostingView(rootView: StatusBar(
            status: status, chooseType: { document.chooseType($0) }, showFirstProblem: { actions.showFirstProblem?() },
            stopWork: { actions.stopWork?() }))
        statusActions = actions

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
        let center = NotificationCenter.default
        for name in [NSWindow.didEndLiveResizeNotification, NSWindow.willCloseNotification] {
            center.addObserver(self, selector: #selector(rememberSize(_:)), name: name, object: window)
        }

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
        actions.stopWork = { [weak self] in self?.stopLineWork(nil) }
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
        // Last, once the toolbar has made the window taller.
        if let size = settings.windowSize {
            window.setFrame(Self.frame(of: size, on: window.screen ?? NSScreen.main), display: false)
            window.center()
        }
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

    /// A document in line mode gets the record list, which shows its lines. Otherwise small files get the editor,
    /// and large ones the simplified view.
    private static func surfaceKind(for document: Document, length: Int) -> SurfaceKind {
        if document.isLineMode { return .list }
        return length > largeFileLimit ? .simplified : .editor
    }

    /// Whether a large file not in line mode should become a record list: its type has records, it's in UTF-8 or ASCII
    /// with LF or CRLF line endings, and it hasn't failed to map as it is (`unmappable`). The list reads the file, so it
    /// also needs the file to hold the text: no unsaved edits and no change on disk waiting, unless `ignoringEdits`.
    ///
    /// Only the simplified view becomes the list, and only the list the simplified view. Unlike in stage 1, a type
    /// change no longer turns a simplified view whose text has shrunk below the large file limit into the editor:
    /// it stays the simplified view until the file is opened again.
    private static func wantsList(_ document: Document, unmappable: FileVersion?, ignoringEdits: Bool = false) -> Bool {
        guard !document.isLineMode, document.bundle?.recordExpander != nil, canUseList(document),
              unmappable != FileVersion(document) else { return false }
        return ignoringEdits || (!document.hasUnautosavedChanges && document.problem != .changedOnDisk)
    }

    /// Whether the simplified view should become the record list, as `wantsList(_:unmappable:ignoringEdits:)`.
    private func wantsList(ignoringEdits: Bool = false) -> Bool {
        currentKind == .simplified && Self.wantsList(source, unmappable: unmappableFile, ignoringEdits: ignoringEdits)
    }

    /// Whether the record list should give way to the simplified view: the type has no records any more, and the file
    /// hasn't already failed to decode.
    private var wantsToLeaveList: Bool {
        currentKind == .list && source.bundle?.recordExpander == nil && source.lines?.file.id != undecodableFile
    }

    /// Whether the file can be read as a record list: saved, in UTF-8 or ASCII, with LF or CRLF line endings.
    private static func canUseList(_ document: Document) -> Bool {
        let format = document.format
        return document.fileURL != nil && format.encoding == .utf8 && (format.lineEnding == .lf || format.lineEnding == .crlf)
    }

    /// The surface of a kind. The list shows the document's lines.
    private static func makeSurface(_ kind: SurfaceKind, for document: Document, text: String, font: NSFont) -> any TextSurface {
        switch kind {
        case .editor:
            return EditorView(text: text)
        case .list:
            guard let lines = document.lines else { return LargeTextView(text: text) }
            return RecordListView(lines: lines, grammar: document.bundle?.grammar, font: font)
        case .simplified:
            return LargeTextView(text: text)
        }
    }

    private var currentKind: SurfaceKind {
        surface is EditorView ? .editor : surface is RecordListView ? .list : .simplified
    }

    /// Swaps in a new editing area for `text`, or the record list in line mode, such as after a reload or a change of
    /// type. Undo is cleared, as its actions belong to the old text view.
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
        surface = Self.makeSurface(Self.surfaceKind(for: source, length: text.utf16.count), for: source, text: text,
                                   font: settings.font)
        stack.insertArrangedSubview(surface.scrollView, at: index)
        connectSurface()
        source.undoManager?.removeAllActions()
    }

    /// Stops checking the text, and the record list scanning and searching.
    private func stopWork() {
        (surface as? RecordListView)?.close()
        validation?.cancel()
        validation = nil
        diskComparison?.cancel()
        diskComparison = nil
        endLineWork()
        undoNoticeCheck?.cancel()
        undoNoticeCheck = nil
        lineProblems = []
        recheckedLines = []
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
            records.onNotice = { [weak self] in self?.show(notice: $0) }
            recordEditor = records
        } else {
            recordEditor = nil
        }
        if let list = surface as? RecordListView {
            connectRecords(of: list)
            list.onSelectLine = { [weak self] _ in self?.refreshPosition() }
            list.onPendingLineChange = { [weak self] line in self?.status.goingToLine = line.map { $0 + 1 } }
            list.onScanned = { [weak self] lines in
                self?.source.linesScanned(lines)
                self?.checkLines(lines)
            }
            // Scanning comes first, then checking. Either way the lines aren't all checked yet.
            status.isChecking = true
            // The document holds the lines; the list's hidden text view is empty and never changes.
            source.textSource = nil
            source.textPrefixSource = nil
            source.onLinesSaved = { [weak self] in self?.linesSaved(writtenFromRecords: $0) }
            listType = source.chosenTypeID
        } else {
            source.onLinesSaved = nil
            source.expandedLinesSource = nil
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
        }
        surface.scrollView.setContentHuggingPriority(.defaultLow, for: .vertical)
        fillWidth(surface.scrollView)
        textView.setSelectedRange(NSRange(location: 0, length: 0))
        applySettings()
        window?.initialFirstResponder = surface.focusView
        window?.makeFirstResponder(surface.focusView)
    }

    /// Shows a notice from expanding records. A save problem matters more than a notice, so it stays.
    private func show(notice: String) {
        switch source.problem {
        case nil, .notice: source.show(notice: notice)
        default: NSSound.beep()
        }
    }

    /// Expanding and collapsing in the list go through the window, as undo steps; the document saves the changed
    /// records' lines.
    private func connectRecords(of list: RecordListView) {
        list.expander = typeBundle?.recordExpander
        list.options = { [settings] in FormatOptions(tabWidth: settings.tabWidth) }
        list.edits = source.lineEdits
        list.onProblem = { [weak self] in self?.showRecordProblem($0) }
        list.onNotice = { [weak self] in self?.show(notice: $0) }
        list.onLineChange = { [weak self] line, text in self?.lineChanged(line, to: text) }
        list.onRecordsChange = { [weak self] in self?.recordsChanged() }
        list.onExpandRequest = { [weak self] in self?.expandRecord(line: $0) }
        list.onCollapseRequest = { [weak self] in self?.collapseRecord(line: $0) }
        list.onDeleteRequest = { [weak self] in if self?.deleteLines($0) == false { NSSound.beep() } }
        list.onEscape = { [weak self] in
            guard let self, lineWork != nil else { return false }
            stopLineWork(nil)
            return true
        }
        source.expandedLinesSource = { [weak list] in list?.expandedSavedLines() ?? [:] }
    }

    /// Replaces the text after the file was reloaded, keeping the caret where possible.
    private func reload() {
        isReloading = true
        defer { isReloading = false }
        // Format stops with the list it ran on. Only a change on disk, which reverts by itself, needs saying.
        let stopped = source.isRevertingForDiskChange ? status.workAction : nil
        let text = source.reloadedText
        let caret = min(surface.textView.selectedRange().location, text.utf16.count)
        let kind = Self.surfaceKind(for: source, length: text.utf16.count)
        if kind == currentKind, kind != .list {
            surface.textView.string = text
            recordEditor?.reset()
        } else {
            // In line mode, the record list starts again from the document's new lines.
            replaceSurface(text: text)
        }
        surface.textView.setSelectedRange(NSRange(location: caret, length: 0))
        applySettings()
        source.undoManager?.removeAllActions()
        applyType()
        refreshStatus()
        if let stopped { show(notice: "\(stopped) stopped because the file changed on disk.") }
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
    private var isWaitingForList: Bool { wantsList(ignoringEdits: true) }

    /// After the document's problem changes, including after every save that works. The simplified view waiting for
    /// the list becomes it once the file holds the text, and the list waiting to leave gives way once its changes are
    /// saved, such as after Try Again or Keep Mine, unless its own save for leaving is still under way.
    private func stateChanged() {
        refreshStatus()
        guard !isClosed else { return }
        if wantsList() || (wantsToLeaveList && !source.hasUnautosavedChanges && !isSavingToLeaveList) { applyType() }
    }

    private func applyType() {
        guard !isClosed else { return }
        // A large file switches between the record list and the simplified view when its type changes. Nothing else
        // changes the surface here: the editor and the simplified view stay as they are (see `wantsList`).
        if wantsToLeaveList {
            leaveList()
        } else if isStuckInList {
            // The file was found not to decode: the list stays, and so does its type, without saying so again.
            source.restoreType(listType)
        } else if wantsList() {
            enterList()
        } else if wantsList(ignoringEdits: true) {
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

    /// Whether the record list's type has no records but its file was found not to decode, so the list stays.
    private var isStuckInList: Bool {
        currentKind == .list && source.bundle?.recordExpander == nil && source.lines?.file.id == undecodableFile
    }

    /// Takes the document out of line mode for a type without records, decoding the file into the simplified view.
    /// Unsaved changes are saved first, then the type is applied again; a save that doesn't work leaves the list
    /// waiting, until a later save works (see `stateChanged()`). A file that isn't text Plainview can decode stays a
    /// list too, with the type it was made with put back, so the type menu and reading the file agree with it; a notice
    /// says so once: leaving isn't tried again until another file is mapped.
    private func leaveList() {
        // The list's undo goes with it, so Format can't finish on it.
        endLineWork()
        if source.hasUnautosavedChanges || !source.lineEdits.isEmpty {
            guard !isSavingToLeaveList else { return }
            isSavingToLeaveList = true
            source.saveNow { [weak self] in
                guard let self, !isClosed else { return }
                isSavingToLeaveList = false
                if !source.hasUnautosavedChanges, source.lineEdits.isEmpty, wantsToLeaveList { applyType() }
            }
            return
        }
        do {
            guard try source.leaveLineMode() else { return }
        } catch {
            undecodableFile = source.lines?.file.id
            source.restoreType(listType)
            source.show(notice: error.localizedDescription)
            return
        }
        replaceSurface(text: source.reloadedText)
        refreshStatus()
    }

    /// Puts the document in line mode and shows the record list. A file that can't be mapped as it is keeps the
    /// simplified view, and isn't tried again until it changes.
    private func enterList() {
        guard source.enterLineMode() else {
            unmappableFile = FileVersion(source)
            return
        }
        replaceSurface(text: "")
        refreshStatus()
    }

    /// After a save in line mode: the list shows the new file and the changes left. The document may have one line
    /// fewer, whose problems go; after a save during which lines moved, its lines may go past the new file's end. The
    /// lines the save wrote from expanded records (`written`), such as an invalid one's joined line, are checked again;
    /// the other lines changed were checked when they changed.
    private func linesSaved(writtenFromRecords written: [Int]) {
        guard !isClosed, let list = surface as? RecordListView, let lines = source.lines else { return }
        list.replaceLines(lines, edits: source.lineEdits)
        let count = source.lineEdits.count(in: lines)
        let removed = lineProblems.count { $0.line >= count }
        if removed > 0 {
            lineProblems.removeAll { $0.line >= count }
            recheckedLines = recheckedLines.filter { $0 < count }
            status.diagnostics = lineProblems.map(\.diagnostic)
            status.totalProblems = status.totalProblems.map { max(0, $0 - removed) }
        }
        recheck(lines: written)
        if source.isPlainviewDraft { synchronizeWindowTitleWithDocumentName() }
    }

    /// Saves unsaved edits so the record list, which reads the file, can show them. Once only: a save that fails,
    /// or a change on disk, leaves the simplified view waiting for the file to hold the text (see `isWaitingForList`).
    private func saveForList() {
        guard !isSavingForList, source.hasUnautosavedChanges, source.problem != .changedOnDisk else { return }
        isSavingForList = true
        source.saveNow { [weak self] in
            guard let self, !isClosed else { return }
            isSavingForList = false
            if wantsList() { applyType() }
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
        status.isChecking = true
        let checker = LineChecker(expander: expander)
        // The document as it is now: lines changed later are checked again as they change (`recheck(lines:)`).
        let edits = source.lineEdits
        validation = Task { [weak self, weak list] in
            // Only the newest result matters. The final one is yielded last, so it is never dropped.
            let results = AsyncStream<(LineChecker.Result, isFinal: Bool)>(bufferingPolicy: .bufferingNewest(1)) { continuation in
                let work = Task.detached(priority: .utility) {
                    let document = LineDocument(lines: lines, edits: edits)
                    let final = checker.check(document, isCancelled: { Task.isCancelled }) { continuation.yield(($0, false)) }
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

    /// Shows a result of checking the record list's lines, as if it had just arrived.
    func showForTesting(_ result: LineChecker.Result) {
        if let list = surface as? RecordListView { show(result, in: list) }
    }

    /// Shows problems found, without those on lines the list no longer has, as after a save of a file another program
    /// changed while the check ran.
    private func show(_ result: LineChecker.Result, in list: RecordListView) {
        let count = source.lineEdits.count(in: list.lines)
        var result = result
        if let last = result.problems.last, last.line >= count {
            for problem in result.problems where problem.line >= count {
                if problem.diagnostic.severity == .error { result.errors -= 1 } else { result.warnings -= 1 }
            }
            result.problems.removeAll { $0.line >= count }
        }
        lineProblems = result.problems
        var byLine: [Int: Diagnostic] = [:]
        for problem in result.problems where byLine[problem.line]?.severity != .error {
            byLine[problem.line] = problem.diagnostic
        }
        list.problems = byLine
        status.diagnostics = result.problems.map(\.diagnostic)
        status.totalProblems = result.errors + result.warnings
        // The check reads the document as it was when it started: lines changed since, or saved from records after it
        // started, are checked again.
        recheck(lines: recheckedLines.sorted())
    }

    /// Checks changed lines of the list again, as they are now, replacing their problems and adjusting the count.
    /// A blank line gets the blank line warning when a record follows it, as in the check of the file. Only the changed
    /// lines are checked: blank lines before one that became blank or stopped being so keep what the check found.
    private func recheck(lines changed: [Int]) {
        guard !changed.isEmpty, let expander = typeBundle?.recordExpander, let list = surface as? RecordListView,
              let lines = source.lines else { return }
        recheckedLines.formUnion(changed)
        // Until the check has counted, its result brings these in (`show(_:in:)`).
        guard let total = status.totalProblems else { return }
        var problems = lineProblems
        var count = total
        var byLine = list.problems
        let lineCount = min(source.lineEdits.count(in: lines), source.lineEdits.count(in: list.lines))
        for line in changed where line < lineCount {
            let text = source.lineEdits.text(ofLine: line, in: lines)
            let diagnostics = if LineChecker.isBlank(text) {
                expander.blankLineWarning.flatMap { warning in
                    recordFollows(line, in: lines) ? [LineChecker.blankLineProblem(text, warning: warning)] : nil
                } ?? []
            } else {
                expander.validate(text)
            }
            let found = diagnostics.map {
                LineProblem(line: line, diagnostic: Diagnostic(range: $0.range, severity: $0.severity,
                                                               message: "Line \(line + 1): \($0.message)"))
            }
            // The problems are in line order.
            var start = 0, end = problems.count
            while start < end {
                let middle = (start + end) / 2
                if problems[middle].line < line { start = middle + 1 } else { end = middle }
            }
            end = problems[start...].firstIndex { $0.line > line } ?? problems.endIndex
            count += found.count - (end - start)
            problems.replaceSubrange(start..<end, with: found)
            byLine[line] = found.first { $0.diagnostic.severity == .error }?.diagnostic ?? found.first?.diagnostic
        }
        lineProblems = problems
        list.problems = byLine
        status.diagnostics = problems.map(\.diagnostic)
        status.totalProblems = max(0, count)
    }

    /// Whether a line that isn't blank comes after `line`, as the document has them now, or the lines found so far end
    /// before the file does.
    private func recordFollows(_ line: Int, in lines: LineList) -> Bool {
        var next = line + 1
        let count = source.lineEdits.count(in: lines)
        while next < count {
            if !LineChecker.isBlank(source.lineEdits.text(ofLine: next, in: lines)) { return true }
            next += 1
        }
        return !lines.isComplete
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

    /// Formats the document, or in the record list every line. Does nothing if the type has no formatter, or in the list,
    /// no records.
    func format() async {
        if surface is RecordListView {
            guard let expander = typeBundle?.recordExpander else { return }
            await changeEveryLine(actionName: "Format") { try expander.collapse($0) }
            return
        }
        guard let formatter = bundle?.formatter else { return }
        await transform(actionName: "Format", keepsCharacters: true) { .replace(try formatter.format($0, options: $1)) }
    }

    @objc func formatDocument(_ sender: Any?) { Task { await format() } }

    @objc func collapseAll(_ sender: Any?) {
        if let list = surface as? RecordListView {
            collapseRecords(list.expandedLines, actionName: "Collapse All Records")
            return
        }
        // An invalid record stays expanded with its problem shown, so collapsing code would hide it.
        guard recordEditor?.collapseAll() != false else { return }
        (surface as? EditorView)?.controller.collapseAll()
    }

    @objc func expandAll(_ sender: Any?) { (surface as? EditorView)?.controller.expandAll() }

    /// Expands the record at the caret, or in the list, the selected line's.
    @objc func expandRecord(_ sender: Any?) {
        if let list = surface as? RecordListView {
            if let line = list.selectedLine { expandRecord(line: line) }
            return
        }
        recordEditor?.expandRecord(at: surface.textView.selectedRange().location)
    }

    /// Collapses the record at the caret, or in the list, the selected line's.
    @objc func collapseRecord(_ sender: Any?) {
        if let list = surface as? RecordListView {
            if let line = list.selectedLine { collapseRecord(line: line) }
            return
        }
        recordEditor?.collapseRecord(at: surface.textView.selectedRange().location)
    }

    /// Whether the caret is in an expanded record.
    private var caretIsInRecord: Bool {
        recordEditor?.records.record(containing: surface.textView.selectedRange().location) != nil
    }

    func isAvailable(_ action: Selector?) -> Bool {
        if action == #selector(stopLineWork(_:)) { return lineWork != nil }
        if let list = surface as? RecordListView { return isAvailable(action, in: list) }
        switch action {
        case #selector(formatDocument(_:)): return bundle?.formatter != nil
        case #selector(collapseAll(_:)): return bundle?.grammar != nil || recordEditor?.records.isEmpty == false
        case #selector(expandAll(_:)): return bundle?.grammar != nil
        case #selector(expandRecord(_:)): return bundle?.recordExpander != nil && !caretIsInRecord
        case #selector(collapseRecord(_:)): return caretIsInRecord
        case #selector(goToLine(_:)): return !(surface is LargeTextView) && window?.attachedSheet == nil
        // A text view in the responder chain takes Delete first.
        case #selector(delete(_:)), #selector(addRecordBelow(_:)): return false
        default: return true
        }
    }

    /// In the list, the record commands work on the selected line when they would do something. Format, like the
    /// commands that work a line at a time (`canRun(_:)`), works on every line once they can all change. Expand All is
    /// off, as there is no `bundle`.
    private func isAvailable(_ action: Selector?, in list: RecordListView) -> Bool {
        switch action {
        case #selector(formatDocument(_:)): return canChangeLines(in: list) && typeBundle?.recordExpander != nil
        case #selector(expandAll(_:)): return false
        // Records don't change while work runs on every line.
        case #selector(collapseAll(_:)): return lineWork == nil && !list.expandedLines.isEmpty
        case #selector(expandRecord(_:)):
            // A blank line expands as an empty record.
            guard lineWork == nil, list.expander != nil, let line = list.selectedLine,
                  list.expandedRecord(ofLine: line) == nil else { return false }
            return hasLine(line, in: list)
        case #selector(collapseRecord(_:)):
            return lineWork == nil && list.selectedLine.flatMap(list.expandedRecord(ofLine:)) != nil
        case #selector(delete(_:)):
            return canChangeLines(in: list) && !list.tableView.selectedRowIndexes.isEmpty && window?.attachedSheet == nil
        case #selector(addRecordBelow(_:)):
            // Not while typing in a field, such as Find's, which ⌘Return is left to.
            return canChangeLines(in: list) && list.expander != nil && window?.attachedSheet == nil
                && (window?.firstResponder as? NSTextView)?.isFieldEditor != true
        case #selector(goToLine(_:)): return window?.attachedSheet == nil
        default: return true
        }
    }

    // MARK: Records in the list

    /// A record collapsed in the list: its line's text before, and the record as it was, to undo the collapse.
    private struct CollapsedRecord {
        let line: Int
        let lineText: String
        let original: String
        let text: String
        let isChanged: Bool
    }

    /// The text of a line of the list as the document has it now, with its changes; nil past the document's lines the
    /// list has found. The list's lines map the document's file, and may have been scanned further: the document's are
    /// only complete once the list's scan ends (`linesScanned`), and until then may not reach the line at all.
    private func lineText(_ line: Int, in list: RecordListView) -> String? {
        guard hasLine(line, in: list) else { return nil }
        return source.lineEdits.text(ofLine: line, in: list.lines)
    }

    /// Whether the document has a line, as `lineText(_:in:)` would read it, without reading it.
    private func hasLine(_ line: Int, in list: RecordListView) -> Bool {
        line >= 0 && list.lines.file.id == source.lines?.file.id && line < source.lineEdits.count(in: list.lines)
    }

    /// Expands a record in the list, as one undo step that collapses it again.
    ///
    /// Undoing it collapses the record as it is then, typing included: what was typed in it becomes the line's text,
    /// rather than going, and redo brings the record back as it was. Typing in a record has its own undo, in the record.
    func expandRecord(line: Int) {
        guard lineWork == nil, let list = surface as? RecordListView, changingRecords({ list.expand(line: line) }) else { return }
        source.undoManager?.registerUndo(withTarget: self) { $0.collapseRecords([line], actionName: "Expand Record") }
        source.undoManager?.setActionName("Expand Record")
        source.linesMayMatchDisk()
    }

    /// Collapses a record in the list, as one undo step that restores it, and the line's text before.
    func collapseRecord(line: Int) {
        collapseRecords([line], actionName: "Collapse Record")
    }

    /// Collapses the records that can, as one undo step that restores them, with their lines' text before. An invalid
    /// record stays expanded, and the first one's problem shows. Nothing collapsed makes no undo step.
    @discardableResult
    private func collapseRecords(_ lines: [Int], actionName: String) -> Bool {
        guard lineWork == nil, let list = surface as? RecordListView else { return false }
        var collapsed: [CollapsedRecord] = []
        heldProblems = []
        for line in lines {
            guard let record = list.expandedRecord(ofLine: line), let lineText = lineText(line, in: list) else { continue }
            let before = CollapsedRecord(line: line, lineText: lineText,
                                         original: record.original, text: record.text, isChanged: record.isChanged)
            if changingRecords({ list.collapse(line: line) }) { collapsed.append(before) }
        }
        let problem = heldProblems?.first
        heldProblems = nil
        if !collapsed.isEmpty {
            let undo = source.undoManager
            undo?.beginUndoGrouping()
            undo?.registerUndo(withTarget: self) { $0.restoreRecords(collapsed, actionName: actionName) }
            undo?.setActionName(actionName)
            undo?.endUndoGrouping()
            source.linesMayMatchDisk()
        }
        if let problem { showRecordProblem(problem) }
        return !collapsed.isEmpty
    }

    /// Undoes collapsing records: each line gets its text from before again, set against the file mapped now, which a
    /// save may have replaced since, and each record comes back as it was. Its undo collapses them again.
    ///
    /// A record that can't come back, as its line is expanded again or ten records are, leaves its line as it is too:
    /// the line holds what the collapse made of the record, which would otherwise be lost. The limit's notice says
    /// why, or a beep.
    private func restoreRecords(_ collapsed: [CollapsedRecord], actionName: String) {
        guard let list = surface as? RecordListView else { return }
        var restored: [Int] = []
        var changed = false
        var refused: (atLimit: Bool, any: Bool) = (false, false)
        for record in collapsed {
            guard let text = lineText(record.line, in: list) else { continue }
            guard list.canRestore(line: record.line) else {
                refused.any = true
                refused.atLimit = refused.atLimit || list.expandedRecord(ofLine: record.line) == nil
                continue
            }
            if text != record.lineText {
                source.replaceLine(record.line, with: record.lineText)
                changed = true
            }
            if changingRecords({ list.restore(line: record.line, original: record.original, text: record.text,
                                              isChanged: record.isChanged) }) {
                restored.append(record.line)
                changed = changed || record.isChanged
            }
        }
        if refused.atLimit { show(notice: RecordListView.limitNotice) } else if refused.any { NSSound.beep() }
        list.edits = source.lineEdits
        recheck(lines: collapsed.map(\.line))
        if !restored.isEmpty {
            let undo = source.undoManager
            undo?.beginUndoGrouping()
            undo?.registerUndo(withTarget: self) { $0.collapseRecords(restored, actionName: actionName) }
            undo?.setActionName(actionName)
            undo?.endUndoGrouping()
        }
        // A restored record that was changed is a change to save, unless it would be saved as its line is.
        if changed { source.textDidChange() }
        source.linesMayMatchDisk()
        if source.isPlainviewDraft { synchronizeWindowTitleWithDocumentName() }
    }

    /// Runs the window's own expanding, collapsing or restoring, which isn't typing (`recordsChanged()`).
    private func changingRecords(_ change: () -> Bool) -> Bool {
        isChangingRecords = true
        defer { isChangingRecords = false }
        return change()
    }

    /// A record was expanded, collapsed or restored, or its text changed. Only typing is an edit: expanding and
    /// collapsing an unchanged record leave the document as it was, and a collapse that changes the line is an edit
    /// through `lineChanged(_:to:)`. Typing that leaves every record to be saved as its line is no change to save,
    /// which is worked out once typing pauses, as it collapses every changed record.
    private func recordsChanged() {
        guard !isChangingRecords else { return }
        source.textDidChange()
        diskComparison?.cancel()
        diskComparison = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            self?.source.linesMayMatchDisk()
        }
    }

    /// A collapse changed a line: the document keeps the change, and the line is checked again.
    private func lineChanged(_ line: Int, to text: String) {
        source.replaceLine(line, with: text)
        (surface as? RecordListView)?.edits = source.lineEdits
        recheck(lines: [line])
        if source.isPlainviewDraft { synchronizeWindowTitleWithDocumentName() }
    }

    /// A problem from expanding or collapsing a record in the list: held while collapsing several, otherwise shown
    /// on its line, or in its record when it is expanded.
    private func showRecordProblem(_ problem: Diagnostic) {
        if heldProblems != nil {
            heldProblems?.append(problem)
            return
        }
        NSSound.beep()
        guard let list = surface as? RecordListView, let number = Self.lineNumber(in: problem.message) else { return }
        list.select(line: number - 1)
        guard let record = list.expandedRecord(ofLine: number - 1) else {
            window?.makeFirstResponder(list.focusView)
            return
        }
        let textView = record.editor.textView
        let length = (textView.string as NSString).length
        let start = min(problem.range.location, length)
        let range = NSRange(location: start, length: min(problem.range.length, length - start))
        window?.makeFirstResponder(textView)
        textView.setSelectedRange(range)
        textView.scrollRangeToVisible(range)
    }

    // MARK: Deleting and adding lines in the list

    /// Whether the list's lines can be deleted, added or all replaced: once its scan has found every line, and while
    /// no Format or command is running on it.
    private func canChangeLines(in list: RecordListView) -> Bool {
        !isClosed && !list.isReadOnly && list.lines.isComplete && source.lines?.isComplete == true
            && list.lines.file.id == source.lines?.file.id && lineWork == nil
    }

    /// An expanded record taken off a line that went, to bring back when the change is undone: as it was, or when ten
    /// records are open, as what it would be saved as, in its line.
    private struct RemovedRecord {
        let line: Int
        let original: String
        let text: String
        let isChanged: Bool
        /// The line it would be saved as, when that isn't its original (`RecordListView.expandedSavedLines()`).
        let saved: String?
    }

    /// Changes the list's lines as one undo step: `move` says which lines go and come, and `make` gives the new changes
    /// from the document's, or nil to change nothing. Records of removed lines go, kept in the undo step with what was
    /// typed in them; `restoring` are such records to bring back, on the lines they come back to, with their text in
    /// their lines instead for those there is no room for. False when nothing changed.
    ///
    /// Undo takes out the lines that came and puts back those that went, kept apart from the mapped file, which a save
    /// may replace before then, with their records; every other line stays as it is then, with what was typed or
    /// collapsed into it since. Its redo does the same the other way. Undo steps run in order, so the lines are where
    /// the step left them; if something else moved them, the undo does nothing and every undo step goes, with a notice
    /// (`undoUnavailable()`). `undoNotice`, asked just before the undo, gives a notice to show after it, such as when it
    /// takes out changes made since; `redoNotice` the same for its redo.
    @discardableResult
    private func changeLines(_ move: LineMove, actionName: String, restoring: [RemovedRecord] = [],
                             undoNotice: LineChangeNotice? = nil, redoNotice: LineChangeNotice? = nil,
                             make: (LineEdits) -> LineEdits?) -> Bool {
        guard let list = surface as? RecordListView, let lines = source.lines, lines.isComplete,
              list.lines.file.id == lines.file.id else { return false }
        let before = source.lineEdits
        guard var after = make(before) else { return false }
        // What went, for undo: only the lines removed, not the whole document.
        let held = TakenLines(before.taken(move.removed, in: lines))
        let saved = list.expandedSavedLines()
        let removed = list.expandedLines.filter { move.line(for: $0) == nil }.compactMap { line in
            list.expandedRecord(ofLine: line).map {
                RemovedRecord(line: line, original: $0.original, text: $0.text, isChanged: $0.isChanged, saved: saved[line])
            }
        }
        let room = max(0, ListRows.limit - (list.expandedLines.count - removed.count))
        let restored = restoring.prefix(room)
        for record in restoring.dropFirst(room) {
            if let saved = record.saved { after.set(line: record.line, to: saved) }
        }
        for record in removed { list.removeRecord(ofLine: record.line) }
        let count = after.count(in: lines)
        apply(after, move: move, in: list)
        restore(restored, in: list, notice: restored.count < restoring.count)
        let undo = source.undoManager
        if held.keepsFile { keepFileStep(held) }
        undo?.registerUndo(withTarget: self) { window in
            // A check after the step before is answered by this one.
            window.undoNoticeCheck?.cancel()
            window.undoNoticeCheck = nil
            // This step is done with now: its undo or redo, registered below, keeps what it needs itself.
            window.fileSteps.removeAll { $0.value === held }
            guard let taken = held.taken else {
                let verb = window.source.undoManager?.isRedoing == true ? "redo" : "undo"
                window.undoUnavailable("Can't \(verb) \(actionName): Plainview keeps only the last \(Self.maxFileSteps) "
                                       + "large changes, to save disk space.")
                return
            }
            let notice = undoNotice?(window)
            let selected = (window.surface as? RecordListView)?.selectedLine
            let changed = window.changeLines(move.inverse, actionName: actionName, restoring: removed,
                                             undoNotice: redoNotice, redoNotice: undoNotice) { edits in
                // The lines are as the step left them, but for lines changed in place.
                guard let lines = window.source.lines, edits.count(in: lines) == count else { return nil }
                var edits = edits
                for range in move.inserted.reversed() { edits.delete(range) }
                for (range, taken) in zip(move.removed, taken) { edits.insert(taken, at: range.lowerBound, in: lines) }
                return edits
            }
            guard changed else {
                // Undo steps run in order, so only a change outside them leaves the lines otherwise, such as another
                // program writing the file while a save reads it back. No step kept can be trusted then.
                window.undoUnavailable()
                return
            }
            if let list = window.surface as? RecordListView { window.select(after: move.inverse, in: list, keeping: selected) }
            if let notice { window.show(notice) }
        }
        undo?.setActionName(actionName)
        return true
    }

    /// An undo or redo found the lines other than its step left them: every undo step goes, and a notice says why. The
    /// steps are cleared once the undo or redo running now has finished, as the undo manager is in the middle of it.
    private func undoUnavailable(_ notice: String = "Undo isn't available because the file changed.") {
        show(notice: notice)
        Task { [weak self] in self?.source.undoManager?.removeAllActions() }
    }

    /// The most undo and redo steps, together, that keep a file mapped (`LineEdits.Taken.keepsFile`): with a save between
    /// each, each keeps a whole copy of a large file on disk.
    static let maxFileSteps = 3

    /// Keeps `step` with the steps that keep a file mapped, and lets the oldest go of their lines while there are more
    /// than `maxFileSteps`. Undoing or redoing one that let go clears undo, with a notice.
    private func keepFileStep(_ step: TakenLines) {
        fileSteps.removeAll { $0.value == nil }
        fileSteps.append(WeakTakenLines(value: step))
        while fileSteps.count > Self.maxFileSteps {
            fileSteps.removeFirst().value?.release()
            #if DEBUG
            releasedFileStepsForTesting += 1
            #endif
        }
    }

    #if DEBUG
    /// The steps that keep a file mapped now.
    var heldFileStepsForTesting: Int { fileSteps.count { $0.value != nil } }

    /// Lets every step that keeps a file mapped go of it, as the limit does to old ones.
    func releaseFileStepsForTesting() {
        for step in fileSteps { step.value?.release() }
        releasedFileStepsForTesting += fileSteps.count
        fileSteps = []
    }
    #endif

    /// Asked before undoing or redoing a change to the list's lines: a notice to show afterwards, or nil.
    private typealias LineChangeNotice = @MainActor (DocumentWindowController) -> Notice?

    /// A notice to show after an undo: known at once, or worked out in the background from what was read before it,
    /// such as by comparing every line, and nil for none.
    private enum Notice {
        case now(String)
        /// Worked out on a thread of its own, which stops once `isCancelled` says so.
        case later(@Sendable (_ isCancelled: @escaping @Sendable () -> Bool) -> String?)
    }

    /// Shows a notice after an undo. One worked out in the background shows once it is, unless the window has closed or
    /// the document changed since.
    private func show(_ notice: Notice) {
        switch notice {
        case .now(let text):
            show(notice: text)
        case .later(let work):
            let version = source.contentVersion
            undoNoticeCheck?.cancel()
            undoNoticeCheck = Task { [weak self] in
                let text = await Self.onOwnThread(work)
                guard let self, let text, !Task.isCancelled, !isClosed, source.contentVersion == version else { return }
                show(notice: text)
            }
        }
    }

    #if DEBUG
    /// The background check after an undo, if any (`show(_:)`).
    var undoNoticeCheckForTesting: Task<Void, Never>? { undoNoticeCheck }
    #endif

    /// After lines were deleted, the line now where the first one was; after lines came back or were added, those lines.
    /// Otherwise the selection moved with its lines, or when it went with them, as when every line was replaced, the
    /// line of the same number as `previous` is selected, or the last.
    private func select(after move: LineMove, in list: RecordListView, keeping previous: Int? = nil) {
        if move.inserted.isEmpty, let first = move.removed.first {
            list.select(line: min(first.lowerBound, max(0, list.lineCount - 1)))
        } else if move.removed.isEmpty, !move.inserted.isEmpty {
            var lines = IndexSet()
            for range in move.inserted { lines.insert(integersIn: range) }
            list.select(lines: lines)
        } else if list.selectedLine == nil, let previous, list.lineCount > 0 {
            list.select(line: min(previous, list.lineCount - 1))
        }
    }

    /// Sets the document's changes and moves the list, its problems and the checking with them.
    private func apply(_ edits: LineEdits, move: LineMove, in list: RecordListView) {
        source.setLineEdits(edits)
        list.move(move, edits: source.lineEdits)
        moveProblems(move)
        if source.isPlainviewDraft { synchronizeWindowTitleWithDocumentName() }
    }

    /// Brings back records of lines that came back. One that can't come back after all gets what it would be saved as
    /// in its line. `notice` says some had no room.
    private func restore(_ records: some Collection<RemovedRecord>, in list: RecordListView, notice: Bool) {
        var changed = false
        var refused = notice
        for record in records {
            if changingRecords({ list.restore(line: record.line, original: record.original, text: record.text,
                                              isChanged: record.isChanged) }) {
                changed = changed || record.isChanged
            } else if let saved = record.saved {
                source.replaceLine(record.line, with: saved)
                list.edits = source.lineEdits
                recheck(lines: [record.line])
                refused = true
            }
        }
        if refused { show(notice: RecordListView.limitNotice) }
        // A record that comes back changed is a change to save.
        if changed { source.textDidChange() }
        source.linesMayMatchDisk()
    }

    /// Moves the problems with their lines (the list moved its own), and checks again the lines added and those next to
    /// where lines went. When the problems kept aren't all the problems, a check is running, or many lines came,
    /// everything is checked again; until it reports, the problems moved stay.
    private func moveProblems(_ move: LineMove) {
        guard surface is RecordListView, let lines = source.lines else { return }
        let allKept = status.totalProblems == lineProblems.count
        let moved = move.move(lineProblems)
        lineProblems = moved.problems
        status.totalProblems = status.totalProblems.map { max(0, $0 - moved.errors - moved.warnings) }
        status.diagnostics = lineProblems.map(\.diagnostic)
        // Lines checked again before were counted before the move; a check that starts now reads the lines as they are.
        recheckedLines = []
        let added = move.inserted.reduce(0) { $0 + $1.count }
        if status.isChecking || !allKept || added > 1000 {
            checkLines(lines)
            return
        }
        // Added lines, and the lines either side of each change, whose blank line warnings may change.
        var near = Set<Int>()
        for range in move.inserted {
            near.formUnion(range)
            near.insert(range.lowerBound - 1)
            near.insert(range.upperBound)
        }
        for range in move.removed {
            if let line = move.line(for: range.upperBound) {
                near.insert(line)
                near.insert(line - 1)
            }
        }
        let count = source.lineEdits.count(in: lines)
        recheck(lines: near.filter { $0 >= 0 && $0 < count }.sorted())
    }

    /// Deletes lines of the list as one undo step, and selects the line now where the first one was. False when it
    /// can't.
    @discardableResult
    func deleteLines(_ lines: IndexSet) -> Bool {
        guard let list = surface as? RecordListView, canChangeLines(in: list), let last = lines.last,
              last < list.lineCount else { return false }
        let move = LineMove(removed: Array(lines.rangeView))
        let changed = changeLines(move, actionName: lines.count == 1 ? "Delete Record" : "Delete Records") { edits in
            var edits = edits
            for range in move.removed.reversed() { edits.delete(range) }
            return edits
        }
        if changed { select(after: move, in: list) }
        return changed
    }

    /// Edit > Delete: the selected rows of the list.
    @objc func delete(_ sender: Any?) {
        guard let list = surface as? RecordListView, window?.attachedSheet == nil else { return }
        if !deleteLines(list.selectedLines) { NSSound.beep() }
    }

    /// Adds an empty line after the selected one (or at the end), expanded to type a record in, as one undo step.
    /// The expanding isn't a step of its own: undo takes the line away with its record, typing and all, which redo
    /// brings back, rather than collapsing it first, which an invalid record would refuse.
    @objc func addRecordBelow(_ sender: Any?) {
        guard let list = surface as? RecordListView, canChangeLines(in: list), list.expander != nil,
              window?.attachedSheet == nil else { return }
        guard !list.rows.isFull else {
            show(notice: RecordListView.limitNotice)
            return
        }
        let line = list.selectedLine.map { $0 + 1 } ?? list.lineCount
        let added = changeLines(LineMove(inserted: [line..<line + 1]), actionName: "Add Record") { edits in
            var edits = edits
            edits.insert([""], at: line)
            return edits
        }
        // Only the line added expands, never the one that was there.
        guard added, changingRecords({ list.expand(line: line) }) else { return }
        list.select(line: line)
        if let record = list.expandedRecord(ofLine: line) { window?.makeFirstResponder(record.editor.textView) }
    }

    // MARK: Format and commands in the list

    #if DEBUG
    var isFormattingForTesting: Bool { lineWork != nil }

    /// Changes every line as Format would, with `change`, which a test may hold up.
    func changeEveryLineForTesting(actionName: String, _ change: @escaping @Sendable (String) throws -> String) async {
        await changeEveryLine(actionName: actionName, change)
    }
    #endif

    /// Rewrites every line of the list with `change` in the background, without blank lines, into a new file, which
    /// the document then reads every line from, as one undo step (`changeLines`). Expanded records go in as they would
    /// be saved, and go, kept in the undo step. While it runs the list is read-only, undo is off, and the status bar
    /// shows how far it has got, with a button to stop it. The first line `change` refuses, or that isn't valid UTF-8,
    /// is selected and its problem shown, and nothing changes; an expanded record that is changed and invalid stops it
    /// before it starts.
    ///
    /// The new file is written in `formatFolder`, mapped from a clone and deleted at once, so nothing is left on disk;
    /// its space is freed once nothing reads it: the document until its next save, which writes a file of its own, and
    /// the undo step's redo, which keeps the lines it takes out. The undo step keeps only their digest, to tell whether
    /// undoing takes out changes made since. Closing the window, reloading, changing the type and stopping it end the
    /// work (`endLineWork()`), and a result for a document changed since it started is dropped, with a notice.
    private func changeEveryLine(actionName: String, _ change: @escaping @Sendable (String) throws -> String) async {
        guard let list = surface as? RecordListView, canChangeLines(in: list), let lines = source.lines else { return }
        if let problem = firstRecordProblem(in: list) {
            showRecordProblem(problem)
            return
        }
        let before = source.lineEdits
        var edits = before
        for (line, saved) in list.expandedSavedLines() { edits.set(line: line, to: saved) }
        let document = LineDocument(lines: lines, edits: edits)
        let version = source.contentVersion
        if !Self.hasSweptFormatFolder {
            Self.hasSweptFormatFolder = true
            Self.sweepFormatFolder()
        }
        let folder = Self.formatFolder
        let url = folder.appending(path: "plainview-\(UUID().uuidString).jsonl")
        Self.formatFilesInFlight.insert(url)
        defer { Self.formatFilesInFlight.remove(url) }
        let run = UUID()
        lineWorkRun = run
        list.isReadOnly = true
        (source.undoManager as? BlockableUndoManager)?.isBlocked = true
        status.workAction = actionName
        status.workProgress = nil
        window?.toolbar?.validateVisibleItems()
        let task = Task { [weak self] () -> Result<(LineList, LineDigest), any Error> in
            // On a thread of its own, which it blocks until done: a large file takes minutes.
            await Self.onOwnThread { isCancelled in
                defer { try? FileManager.default.removeItem(at: url) }
                return Result {
                    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                    let output = try LineTransform.write(document, to: url, progress: { share in
                        // In order, before the result, which comes back on the main queue too.
                        DispatchQueue.main.async { MainActor.assumeIsolated { self?.showProgress(share, of: run) } }
                    }, isCancelled: isCancelled, change: change)
                    // Mapped from a clone, which is deleted, as `url` is, so the lines live only as long as they are read.
                    let file = try LineFile(cloneOf: url)
                    guard file.data.count == output.size, Int(output.starts[0]) == file.bodyStart,
                          let digest = output.digest else {
                        throw CocoaError(.fileReadCorruptFile, userInfo: [NSFilePathErrorKey: url.path])
                    }
                    return (LineList(file: file, starts: output.starts, endings: output.endings), digest)
                }
            }
        }
        lineWork = task
        let result = await task.value
        // Stopped since, as by closing the window, reloading, changing the type or the user, which ended the run.
        guard lineWorkRun == run else { return }
        endLineWork()
        // The document must be as it was: only a save may have happened since, which leaves the text as it was and
        // makes its changes relative to the file it wrote. Otherwise the result is dropped, and the user told.
        guard !isClosed, surface === list else { return }
        guard let now = source.lines, now.isComplete, list.lines.file.id == now.file.id, source.contentVersion == version,
              now.file.id != lines.file.id || source.lineEdits == before else {
            if case .failure(let error) = result, error is CancellationError {} else {
                show(notice: "\(actionName) stopped because the document changed while it ran. Choose \(actionName) again.")
            }
            return
        }
        switch result {
        case .success(let (new, digest)):
            let count = source.lineEdits.count(in: now)
            let selected = list.selectedLine
            let notice = "Undoing \(actionName) also removed changes made after it. Choose Redo to bring them back."
            let changed = changeLines(LineMove(removed: [0..<count], inserted: [0..<new.count]), actionName: actionName,
                                      undoNotice: { $0.notice(ifUndoingRemovesChangesTo: digest, notice) }) { _ in
                LineEdits.lines(of: new, replacing: now)
            }
            #if DEBUG
            lastChangeDigest = digest
            #endif
            if changed, let selected, new.count > 0 { list.select(line: min(selected, new.count - 1)) }
        case .failure(let failure as LineTransform.Failure):
            var problem = failure.diagnostic
            // An expanded record left as it was reads its line, whose range doesn't fit the record's indented text.
            if list.expandedRecord(ofLine: failure.line) != nil {
                problem = Diagnostic(range: NSRange(location: 0, length: 0), severity: problem.severity, message: problem.message)
            }
            showRecordProblem(problem)
            // The checker may not show it, as for a line that isn't valid UTF-8, which it reads as valid.
            show(notice: problem.message)
        case .failure(is CancellationError):
            break
        case .failure(let error):
            NSDocumentController.shared.presentError(error)
        }
    }

    #if DEBUG
    /// The digest the last Format or command kept for its undo step. For tests.
    private(set) var lastChangeDigest: LineDigest?
    #endif

    /// Runs `work` on a thread of its own, which it may block for a long time, rather than on one of the few threads
    /// Swift's tasks share. The thread has a large stack, so `withLargeStack` runs inline on it. Its `isCancelled`
    /// says once the calling task is cancelled.
    nonisolated static func onOwnThread<Value: Sendable>(
        _ work: @escaping @Sendable (_ isCancelled: @escaping @Sendable () -> Bool) -> Value
    ) async -> Value {
        let cancelled = CancelFlag()
        return await withTaskCancellationHandler {
            await onLargeStackThread { work { cancelled.isSet } }
        } onCancel: {
            cancelled.set()
        }
    }

    /// Where Format writes its files, each deleted once mapped (`changeEveryLine`), and any left by a crash once swept.
    nonisolated static var formatFolder: URL {
        FileManager.default.temporaryDirectory.appending(path: "plainview-format", directoryHint: .isDirectory)
    }

    private static var hasSweptFormatFolder = false
    /// The files Format is writing now, in any window.
    private static var formatFilesInFlight: Set<URL> = []

    /// Deletes files in `formatFolder` last changed more than `age` ago, such as those left when Plainview quit or
    /// crashed while Format wrote them. Done at launch, and when Format first runs.
    nonisolated static func sweepFormatFolder(olderThan age: TimeInterval = 86_400) {
        let files = FileManager.default
        guard let urls = try? files.contentsOfDirectory(at: formatFolder, includingPropertiesForKeys: [.contentModificationDateKey])
        else { return }
        let cutoff = Date().addingTimeInterval(-age)
        for url in urls {
            guard let date = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                  date < cutoff else { continue }
            try? files.removeItem(at: url)
        }
    }

    /// Deletes the files Format is writing now, as Plainview quits, which doesn't wait for the work to stop.
    static func removeFormatFilesInFlight() {
        for url in formatFilesInFlight { try? FileManager.default.removeItem(at: url) }
    }

    /// The status bar's stop button, ⌘. and Escape in the table: stops the work on every line, changing nothing.
    @objc func stopLineWork(_ sender: Any?) {
        guard lineWork != nil else { return }
        endLineWork()
    }

    #if DEBUG
    func pressStopButtonForTesting() { statusActions.stopWork?() }
    #endif

    /// Shows how far the work on every line has got, unless it is no longer the run under way: a report can arrive
    /// after the work ended.
    private func showProgress(_ share: Double, of run: UUID) {
        guard lineWorkRun == run else { return }
        status.workProgress = share
    }

    /// Stops the work on every line, if any, and makes the list and undo work again.
    private func endLineWork() {
        guard lineWork != nil || lineWorkRun != nil else { return }
        lineWork?.cancel()
        lineWork = nil
        lineWorkRun = nil
        status.workAction = nil
        status.workProgress = nil
        (source.undoManager as? BlockableUndoManager)?.isBlocked = false
        (surface as? RecordListView)?.isReadOnly = false
        window?.toolbar?.validateVisibleItems()
    }

    /// The problem of the first expanded record that was changed and can't be collapsed, named with its line, as
    /// collapsing it would show it.
    private func firstRecordProblem(in list: RecordListView) -> Diagnostic? {
        guard let expander = list.expander else { return nil }
        for line in list.expandedLines {
            guard let record = list.expandedRecord(ofLine: line), record.isChanged,
                  !RecordListView.isEmptyRecord(record.text) else { continue }
            do {
                _ = try expander.collapse(record.text)
            } catch let problem as Diagnostic {
                return Diagnostic(range: problem.range, severity: problem.severity, message: "Line \(line + 1): \(problem.message)")
            } catch {
                return Diagnostic(range: NSRange(location: 0, length: (record.text as NSString).length),
                                  message: "Line \(line + 1): \(error.localizedDescription)")
            }
        }
        return nil
    }

    /// `notice` if undoing a change that made every line read as `digest` says would take out changes made since: an
    /// expanded record on them is changed, known at once, or the lines don't read as they did, which reads them as
    /// they are now, before the undo, in the background (`LineDocument.digest(isCancelled:)`).
    private func notice(ifUndoingRemovesChangesTo digest: LineDigest, _ notice: String) -> Notice? {
        guard let list = surface as? RecordListView, let lines = source.lines else { return nil }
        if !list.expandedSavedLines().isEmpty { return .now(notice) }
        let document = LineDocument(lines: lines, edits: source.lineEdits)
        return .later { isCancelled in
            guard let now = document.digest(isCancelled: isCancelled) else { return nil }
            return now == digest ? nil : notice
        }
    }

    /// The one-based line a problem from the list names ("Line 4: …").
    private static func lineNumber(in message: String) -> Int? {
        guard message.hasPrefix("Line "), let colon = message.firstIndex(of: ":") else { return nil }
        return Int(message[message.index(message.startIndex, offsetBy: 5)..<colon])
    }

    /// The commands the window offers: the bundle's, or in the record list, those that work a line at a time.
    var commands: [BundleCommand] {
        if surface is RecordListView { return typeBundle?.commands.filter { $0.lineChange != nil } ?? [] }
        return bundle?.commands ?? []
    }

    /// Whether a command can run now: in the record list, while its lines can all be changed.
    func canRun(_ command: BundleCommand) -> Bool {
        if let list = surface as? RecordListView { return command.lineChange != nil && canChangeLines(in: list) }
        return true
    }

    func run(_ command: BundleCommand) async {
        if surface is RecordListView {
            if let change = command.lineChange { await changeEveryLine(actionName: command.title, change) }
            return
        }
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
        // The banner showing or going resizes the list: the selected row stays in view if it was, as after Format
        // refused the last line, which it selects.
        let list = surface as? RecordListView
        let keepsSelection = list?.isSelectionVisible == true
        let wasHidden = banner.isHidden
        banner.isHidden = source.problem == nil
        if banner.isHidden != wasHidden, keepsSelection, let list {
            window?.contentView?.layoutSubtreeIfNeeded()
            list.scrollSelectionToVisible()
        }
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
                    || self.wantsToLeaveList || self.wantsList() {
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

    public func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(stopLineWork(_:)) { item.title = status.stopTitle }
        return isAvailable(item.action)
    }
}

// MARK: Window size

extension DocumentWindowController {
    /// The smallest size a remembered window size opens at.
    static let smallestSize = NSSize(width: 400, height: 300)

    /// A frame of `size`, kept within the screen's visible area and no smaller than `smallestSize`.
    static func frame(of size: NSSize, on screen: NSScreen?) -> NSRect {
        var size = NSSize(width: max(size.width, smallestSize.width), height: max(size.height, smallestSize.height))
        if let visible = screen?.visibleFrame {
            size = NSSize(width: min(size.width, visible.width), height: min(size.height, visible.height))
        }
        return NSRect(origin: .zero, size: size)
    }

    /// Remembers the window's size for new windows, after the user resizes it and when it closes; not in full screen.
    @objc func rememberSize(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, !window.styleMask.contains(.fullScreen) else { return }
        settings.windowSize = window.frame.size
    }
}

/// Set once, from any thread, as when a task is cancelled, and read from another.
private final class CancelFlag: Sendable {
    private let flag = Mutex(false)
    var isSet: Bool { flag.withLock { $0 } }
    func set() { flag.withLock { $0 = true } }
}

/// The lines an undo step keeps to put back, held apart so that an old step can let go of them, and of the file they
/// keep mapped, before the undo manager drops the step.
private final class TakenLines {
    private(set) var taken: [LineEdits.Taken]?
    let keepsFile: Bool

    init(_ taken: [LineEdits.Taken]) {
        self.taken = taken
        keepsFile = taken.contains { $0.keepsFile }
    }

    func release() { taken = nil }
}

private struct WeakTakenLines {
    weak var value: TakenLines?
}
