import AppKit
import Observation
import PlainviewEditor
import PlainviewKit
import SwiftUI
import Synchronization

/// Lets the status bar, which is created first, call the window controller.
@MainActor
final class StatusActions {
    var showFirstProblem: (() -> Void)?
    var stopWork: (() -> Void)?
    /// A separator from the status bar's menu, or nil for Other….
    var chooseSeparator: ((Character?) -> Void)?
}

/// Shows one document: problem banner, editing area and status bar.
public final class DocumentWindowController: NSWindowController {
    /// Larger files use `LargeTextView`. TextKit 2 becomes very slow somewhere above 6 MB.
    static let largeFileLimit = 5_000_000

    public private(set) var surface: any TextSurface
    let status = WindowStatus()
    let source: Document
    let settings: AppSettings
    private let stack = NSStackView()
    private var isReloading = false
    var editCount = 0
    var validation: Task<Void, Never>?
    private var toolbar: WindowToolbar?
    /// Expanded records in the editor. Nil for the record list and the simplified view.
    private(set) var recordEditor: RecordEditor?
    /// The type and separator settings the editor's expanded records were made with, to know when they no longer fit.
    private var appliedType: AppliedType?
    /// True while the type the records being brought back by undo were made with is put back (see `RecordEditor.onRestore`).
    private var isRestoringRecordsType = false
    /// The types turned off in Settings when the window last looked, to tell which a change turns off.
    private var observedDisabledBundles: Set<String> = []
    /// The record list's problems, in line order.
    var lineProblems: [LineProblem] = []
    /// In the record list, the context rows after the first are checked and expanded with, such as CSV's header labels:
    /// read from the first row when the list finds it and whenever it changes (`RecordListView.onHeaderChanged`).
    var listHeader = RecordContext.none
    /// Whether the list's changes are being saved so its rows can be found again, as after a change of separator.
    var isSavingToRescan = false
    /// While the user's change of separator or type finds the list's rows again, which registers its own undo step:
    /// rows found again otherwise clear undo (`rescanList(_:)`).
    var isChangingListRows = false
    /// The list as it was before the user chose a type that finds its rows otherwise, for that change's undo step,
    /// from when the choice is allowed until it is applied (`mayChooseListType`).
    var listStateBeforeType: ListState?
    /// The attempt a change of type that waited for saves is on (`waitsForSave`), while it is chosen again.
    var rescanAttempt = 0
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
    var isClosed = false
    /// Whether the window is expanding, collapsing or restoring records in the list, rather than the user typing in one.
    var isChangingRecords = false
    /// Problems the list reported while collapsing several records, of which only the first is shown.
    var heldProblems: [Diagnostic]?
    /// Lines of the list checked again since they changed, which a check of the file still under way doesn't know of.
    var recheckedLines: Set<Int> = []
    /// After typing in a record, whether the document matches the disk again, worked out once typing pauses.
    var diskComparison: Task<Void, Never>?
    /// Work under way on every line of the list, such as Format, which gives the lines to read instead.
    var lineWork: Task<Result<(LineList, LineDigest), any Error>, Never>?
    /// Tells the run of `lineWork` under way apart from any before it, whose results and progress are dropped.
    var lineWorkRun: UUID?
    /// After an undo, working out in the background whether to say it took out changes (`LineChangeNotice`).
    var undoNoticeCheck: Task<Void, Never>?
    /// The undo and redo steps that keep a file mapped, oldest first (`keepFileStep(_:)`). Weak, so a step the undo
    /// manager drops goes from here too.
    var fileSteps: [WeakTakenLines] = []
    #if DEBUG
    var releasedFileStepsForTesting = 0
    /// The digest the last Format or command kept for its undo step. For tests.
    var lastChangeDigest: LineDigest?
    #endif

    /// The file text, when records are expanded.
    var expandedFileText: FileText? {
        recordEditor.flatMap { $0.records.isEmpty ? nil : $0.fileText }
    }
    private let banner: NSView
    let statusBar: NSView
    let statusActions: StatusActions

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
            stopWork: { actions.stopWork?() }, chooseSeparator: { actions.chooseSeparator?($0) }))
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
        actions.chooseSeparator = { [weak self] separator in
            guard let self else { return }
            if let separator { setSeparator(separator) } else { chooseOtherSeparator(nil) }
        }
        document.onTypeChange = { [weak self] in self?.applyType() }
        document.mayChooseType = { [weak self] id, bundle in self?.mayChooseType(id, giving: bundle) ?? true }
        document.onStateChange = { [weak self] in self?.stateChanged() }
        document.onReload = { [weak self] in self?.reload() }
        connectSurface()
        observedDisabledBundles = settings.disabledBundles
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
        guard !document.isLineMode, document.bundle?.canUseRecordList == true, canUseList(document),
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
        currentKind == .list && source.bundle?.canUseRecordList != true && source.lines?.file.id != undecodableFile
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
    func stopWork() {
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

    /// Settings for the text view, or for the record list the font and whether its expanded records wrap; its rows never
    /// do, and its hidden text view is never shown.
    private func applySettings() {
        if let list = surface as? RecordListView {
            list.font = settings.font
            list.wrapsLines = settings.wrapsLines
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
            records.onRestore = { [weak self] in self?.restoreType(ofRecords: $0) }
            recordEditor = records
            // Read while the text storage processes an edit, after the records have moved with it.
            editor.controller.expandedRanges = { [weak records] in records?.records.records.map(\.range) ?? [] }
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
    func show(notice: String) {
        switch source.problem {
        case nil, .notice: source.show(notice: notice)
        default: NSSound.beep()
        }
    }

    /// Expanding and collapsing in the list go through the window, as undo steps; the document saves the changed
    /// records' lines.
    private func connectRecords(of list: RecordListView) {
        configureList(list)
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

    /// Gives the list what the type and its settings say: the expander, the colors and, for a type whose rows a
    /// scanner finds, such as CSV, the header row's context for the rows after it, read again when the header changes.
    /// JSONL's rows need no context.
    func configureList(_ list: RecordListView) {
        let bundle = typeBundle
        list.expander = bundle?.recordExpander
        if list.tokenizer != nil || bundle?.tokenizer != nil { list.tokenizer = bundle?.tokenizer }
        guard bundle?.recordFinder?.rowScanner != nil else {
            list.recordContext = nil
            list.onHeaderChanged = nil
            listHeader = .none
            return
        }
        list.recordContext = { [weak self] line in line == 0 ? .none : self?.listHeader ?? .none }
        list.onHeaderChanged = { [weak self, weak list] in
            guard let self, let list else { return }
            headerChanged(in: list)
        }
        listHeader = header(of: list)
    }

    /// The context of the rows after the first, from the first row as the document has it now, read by the list's
    /// expander, which keeps the type its rows were found with until they are found again (`applyType(to:)`).
    func header(of list: RecordListView) -> RecordContext {
        guard typeBundle?.recordExpander != nil, let expander = list.expander, list.lineCount > 0 else { return .none }
        return expander.context(forHeader: list.edits.text(ofLine: 0, in: list.lines))
    }

    /// The header row may have changed: its context is read again, and once every row is found, every row is checked
    /// again, as the field counts they are checked against may have changed.
    private func headerChanged(in list: RecordListView) {
        let header = header(of: list)
        guard header != listHeader else { return }
        listHeader = header
        if let lines = source.lines, lines.isComplete, list.lines.isComplete { checkLines(lines) }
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
        // Rows waiting to be found again with another separator, once a save left nothing to save.
        if let list = surface as? RecordListView, source.bundle?.canUseRecordList == true, !source.linesMatchScanner,
           !source.hasUnautosavedChanges, !isSavingToRescan {
            rescanList(list)
        }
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
        status.separator = separatorChoice?.separator
        // Not while the list waits to give way to a type without records, whose records it still saves.
        if let list = surface as? RecordListView, source.bundle?.canUseRecordList == true { applyType(to: list) }
        listStateBeforeType = nil
        window?.toolbar?.validateVisibleItems()
        guard let editor = surface as? EditorView else {
            NotificationCenter.default.post(name: Self.typeDidChange, object: self)
            return
        }
        // A type without records would save the expanded text as it is, and another type or separator would read it
        // with the wrong rules, so collapse it first.
        let current = bundle
        let applied = AppliedType(choice: source.typeChoice, bundleID: current?.info.id, key: Self.recordKey(current))
        let previous = appliedType
        // A type turned off in Settings can't come back with undo, so neither can the records made with it.
        let isTurnedOff = previous?.bundleID.map {
            $0 != applied.bundleID && settings.disabledBundles.contains($0)
                && BundleRegistry.builtIn.bundle(id: $0)?.recordExpander != nil
        } ?? false
        if isTurnedOff { surface.textView.undoManager?.removeAllActions() }
        if let recordEditor, !recordEditor.records.isEmpty, !isRestoringRecordsType,
           current?.recordExpander == nil || applied.key != previous?.key {
            collapseRecords(recordEditor, changingFrom: previous, to: applied, undoable: !isTurnedOff)
        } else if source.isChoosingType, !isTurnedOff, let previous, previous.choice.settings != applied.choice.settings {
            // Choosing another type dropped the separator chosen for the one before: undo puts both back.
            let undo = surface.textView.undoManager
            surface.textView.breakUndoCoalescing()
            undo?.beginUndoGrouping()
            registerTypeUndo(restoring: previous, redoing: applied)
            undo?.setActionName("Change File Type")
            undo?.endUndoGrouping()
        }
        appliedType = applied
        recordEditor?.tag = applied
        recordEditor?.expander = current?.recordExpander
        recordEditor?.finder = current?.recordFinder
        // The tokenizer first: with it already set, losing a grammar recolors everything with it.
        editor.controller.tokenizer = current?.tokenizer
        editor.controller.grammar = current?.grammar
        editor.controller.indentWidth = bundle?.info.indentWidth
        editor.controller.diagnostics = []
        status.diagnostics = nil
        validate()
        NotificationCenter.default.post(name: Self.typeDidChange, object: self)
    }

    static let typeDidChange = Notification.Name("PlainviewTypeDidChange")

    /// Whether the user may choose a type giving `bundle`. Not when that would collapse expanded records and one is
    /// invalid: its problem is shown and selected, and nothing changes, as for a change of separator.
    private func mayChooseType(_ id: String, giving bundle: (any LanguageBundle)?) -> Bool {
        if let list = surface as? RecordListView { return mayChooseListType(id, giving: bundle, in: list) }
        guard let recordEditor, !recordEditor.records.isEmpty,
              bundle?.recordExpander == nil || Self.recordKey(bundle) != appliedType?.key,
              let problem = recordEditor.firstProblem else { return true }
        NSSound.beep()
        show([problem])
        go(to: problem)
        return false
    }

    /// What expanded records are made with: the type chosen and its settings, the bundle they gave, and its `recordKey`.
    struct AppliedType: Hashable {
        let choice: Document.TypeChoice
        let bundleID: String?
        let key: String?
    }

    /// Collapses every expanded record because the type or its settings changed from `previous` to `applied`, as one
    /// "Change File Type" undo step that also puts `previous` back, before the records: undo never brings records back
    /// under a type they weren't made with. Redo collapses them again, then puts back `applied`.
    private func collapseRecords(_ recordEditor: RecordEditor, changingFrom previous: AppliedType?,
                                 to applied: AppliedType, undoable: Bool) {
        let undo = surface.textView.undoManager
        guard undoable else {
            undo?.disableUndoRegistration()
            recordEditor.replaceAll(with: recordEditor.fileText.text)
            undo?.enableUndoRegistration()
            return
        }
        undo?.beginUndoGrouping()
        recordEditor.replaceAll(with: recordEditor.fileText.text)
        // Registered after the collapse, so undo puts the type back first, while no record is expanded.
        if recordEditor.records.isEmpty, let previous { registerTypeUndo(restoring: previous, redoing: applied) }
        undo?.setActionName("Change File Type")
        undo?.endUndoGrouping()
    }

    /// Registers undo that puts back the type and settings of `previous`, and redo that puts back `next`.
    private func registerTypeUndo(restoring previous: AppliedType, redoing next: AppliedType) {
        surface.textView.undoManager?.registerUndo(withTarget: self) { controller in
            MainActor.assumeIsolated {
                controller.source.restoreTypeChoice(previous.choice, bundleID: previous.bundleID)
                controller.registerTypeUndo(restoring: next, redoing: previous)
            }
        }
    }

    /// Before undo or redo brings back records made with `tag`: puts back their type and settings if they changed
    /// since without collapsing them, such as after an undo step that collapsed them, then a change of type with no
    /// record expanded, which isn't an undo step. A type turned off in Settings isn't put back; turning it off took
    /// its records out of the undo history (see `observeSettings()`).
    ///
    /// This registers no undo of its own, so redo after it doesn't put back the type chosen later: redo takes the
    /// records out again and the type stays theirs. Nothing saves wrongly that way, while registering a type change
    /// from here, with undo or redo under way, crashes AppKit's redo of the text.
    private func restoreType(ofRecords tag: AnyHashable?) {
        guard let tag = tag as? AppliedType, tag.key != appliedType?.key,
              tag.bundleID.map(settings.disabledBundles.contains) != true else { return }
        isRestoringRecordsType = true
        defer { isRestoringRecordsType = false }
        source.restoreTypeChoice(tag.choice, bundleID: tag.bundleID)
        // Applying the type checked the text before the records came back: check it again once they have.
        scheduleValidation()
    }

    /// What decides how expanded records read: the type, and its separator and header setting if it has them.
    static func recordKey(_ bundle: (any LanguageBundle)?) -> String? {
        guard let bundle else { return nil }
        guard let choice = bundle.separatorChoice else { return bundle.info.id }
        return "\(bundle.info.id) \(choice.separator) \(choice.firstRowIsHeader)"
    }

    /// Whether the record list's type has no records but its file was found not to decode, so the list stays.
    private var isStuckInList: Bool {
        currentKind == .list && source.bundle?.canUseRecordList != true && source.lines?.file.id == undecodableFile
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
    ///
    /// After a save whose file reads into other rows than the document had (`Document.rowsMovedBySave`), such as when
    /// a quote typed in one row closes one left open before it: expanded records move with their rows, those of rows
    /// joined or split go (what they held was saved, or is in the document's new row), every row is checked again, and
    /// undo, whose steps name rows by number, is cleared with a notice.
    private func linesSaved(writtenFromRecords written: [Int]) {
        guard !isClosed, let list = surface as? RecordListView, let lines = source.lines else { return }
        if let move = source.rowsMovedBySave {
            list.replaceLines(lines, edits: source.lineEdits, moving: move)
            clearListUndo(notice: "Undo isn't available because saving changed where rows end, as a quote now opens "
                          + "or closes elsewhere.")
            checkEveryRow(in: list)
            if source.isPlainviewDraft { synchronizeWindowTitleWithDocumentName() }
            return
        }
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
    func checkLines(_ lines: LineList) {
        validation?.cancel()
        // With the list's expander, which keeps the type its rows were found with until they are found again.
        guard typeBundle?.recordExpander != nil, let list = surface as? RecordListView, let expander = list.expander else {
            status.isChecking = false
            return
        }
        status.isChecking = true
        let checker = LineChecker(expander: expander)
        // The document as it is now: lines changed later are checked again as they change (`recheck(lines:)`).
        let edits = source.lineEdits
        let document = LineDocument(lines: lines, edits: edits)
        // Rows after the first are checked against the header's context, such as CSV's field count; JSONL has none.
        let hasHeader = list.recordContext != nil
        let header: @Sendable (LineDocument) -> RecordContext = { document in
            guard hasHeader, document.count > 0 else { return RecordContext.none }
            return expander.context(forHeader: document.text(ofLine: 0))
        }
        validation = Task { [weak self, weak list] in
            // Only the newest result matters. The final one is yielded last, so it is never dropped.
            let results = AsyncStream<(LineChecker.Result, isFinal: Bool)>(bufferingPolicy: .bufferingNewest(1)) { continuation in
                let work = Task.detached(priority: .utility) {
                    let final = checker.check(document, header: header, isCancelled: { Task.isCancelled }) {
                        continuation.yield(($0, false))
                    }
                    if !Task.isCancelled { continuation.yield((final, true)) }
                    continuation.finish()
                }
                continuation.onTermination = { _ in work.cancel() }
            }
            for await (result, isFinal) in results {
                guard let self, let list, !Task.isCancelled, surface === list else { return }
                show(result, in: list, checked: document)
                if isFinal { status.isChecking = false }
            }
        }
    }

    /// The record list's checking, while it is the surface.
    var checkingForTesting: Task<Void, Never>? { surface is RecordListView ? validation : nil }

    /// Shows a result of checking the record list's lines, as if it had just arrived, from a check of `checked`.
    func showForTesting(_ result: LineChecker.Result, checked: LineDocument? = nil) {
        if let list = surface as? RecordListView { show(result, in: list, checked: checked) }
    }

    /// Shows problems found, without those on lines the list no longer has, as after a save of a file another program
    /// changed while the check ran. In row mode, problems found in `checked`, the document as it was when the check
    /// started, name its file lines: they are moved to the file lines their rows start on now, as a row changed since
    /// may hold more or fewer line breaks. Rows don't move while a check runs: deleting or adding rows starts another.
    func show(_ result: LineChecker.Result, in list: RecordListView, checked: LineDocument? = nil) {
        let count = source.lineEdits.count(in: list.lines)
        var result = result
        if let checked, checked.lines.scanner != nil, list.lines.scanner != nil,
           checked.lines != list.lines || checked.edits != list.edits {
            result.problems = LineMove().move(result.problems, from: FileLineIndex(checked), to: list.fileLines).problems
        }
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
    func recheck(lines changed: [Int]) {
        guard !changed.isEmpty, typeBundle?.recordExpander != nil, let list = surface as? RecordListView,
              let expander = list.expander,
              let lines = source.lines else { return }
        recheckedLines.formUnion(changed)
        // Until the check has counted, its result brings these in (`show(_:in:)`).
        guard let total = status.totalProblems else { return }
        var problems = lineProblems
        var count = total
        var byLine = list.problems
        let lineCount = min(source.lineEdits.count(in: lines), source.lineEdits.count(in: list.lines))
        let checker = LineChecker(expander: expander)
        let document = LineDocument(lines: lines, edits: source.lineEdits)
        // The list's file lines, when it shows this document, as it does but while a save or a scan catches up.
        let index = list.lines == lines && list.edits == source.lineEdits ? list.fileLines : nil
        for line in changed where line < lineCount {
            // As the check of the file finds them, against the header's context.
            let found = checker.problems(inLine: line, of: document, header: listHeader, index: index) {
                recordFollows(line, in: document, checker: checker)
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

    /// Whether a line that isn't blank, as the bundle says, comes after `line` in `document`, or the lines found so far
    /// end before the file does.
    private func recordFollows(_ line: Int, in document: LineDocument, checker: LineChecker) -> Bool {
        var next = line + 1
        let count = document.count
        while next < count {
            if !checker.isBlank(line: next, of: document) { return true }
            next += 1
        }
        return !document.lines.isComplete
    }

    func show(_ diagnostics: [Diagnostic]) {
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

    func go(to problem: Diagnostic) {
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
            // Rows as the bundle formats them, such as CSV's with quotes only where needed; JSONL's are collapsed.
            await changeEveryLine(actionName: "Format", isBlank: { expander.isBlankRow($0) },
                                  change: { try expander.formatRow($0) })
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
        case #selector(chooseSeparator(_:)), #selector(chooseOtherSeparator(_:)), #selector(toggleFirstRowIsHeader(_:)),
             #selector(convertSeparator(_:)):
            return separatorChoice != nil && window?.attachedSheet == nil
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
        // A separator finds rows again, and Convert rewrites them, once every row is found; the header only relabels.
        case #selector(chooseSeparator(_:)), #selector(chooseOtherSeparator(_:)), #selector(convertSeparator(_:)):
            return separatorChoice != nil && canChangeLines(in: list) && !isSavingToRescan && window?.attachedSheet == nil
        case #selector(toggleFirstRowIsHeader(_:)):
            return separatorChoice != nil && lineWork == nil && window?.attachedSheet == nil
        default: return true
        }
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
            // The row holding the line, for rows that span lines, such as CSV's.
            list.select(fileLine: number - 1)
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
            // The file line the row starts on: the row itself without a scanner.
            status.line = list.selectedLine.map { list.fileLine(ofLine: $0) + 1 }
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
                let turnedOff = self.settings.disabledBundles.subtracting(self.observedDisabledBundles)
                self.observedDisabledBundles = self.settings.disabledBundles
                // Records of a type turned off can't come back with undo or redo, whichever type shows now.
                if self.recordEditor != nil,
                   turnedOff.contains(where: { BundleRegistry.builtIn.bundle(id: $0)?.recordExpander != nil }) {
                    self.surface.textView.undoManager?.removeAllActions()
                }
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

    /// View > Wrap Lines, the same setting as in Settings, for every window.
    @objc func toggleWrapLines(_ sender: Any?) { settings.wrapsLines.toggle() }

    /// The + button in the tab bar.
    public override func newWindowForTab(_ sender: Any?) {
        NSDocumentController.shared.newDocument(sender)
    }
}

extension DocumentWindowController: NSToolbarItemValidation, NSMenuItemValidation {
    public func validateToolbarItem(_ item: NSToolbarItem) -> Bool { isAvailable(item.action) }

    public func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(stopLineWork(_:)) { item.title = status.stopTitle }
        if item.action == #selector(toggleWrapLines(_:)) { item.state = settings.wrapsLines ? .on : .off }
        if item.action == #selector(chooseSeparator(_:)) {
            item.state = (item.representedObject as? String)?.first.map(status.isChosen) == true ? .on : .off
        }
        if item.action == #selector(chooseOtherSeparator(_:)) { item.state = status.isChosen(nil) ? .on : .off }
        if item.action == #selector(toggleFirstRowIsHeader(_:)) {
            item.state = separatorChoice?.firstRowIsHeader == true ? .on : .off
        }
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
