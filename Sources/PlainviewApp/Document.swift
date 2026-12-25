import AppKit
import PlainviewKit
import Synchronization

/// One open file or draft. Saves itself about a second after typing stops.
public final class Document: NSDocument {
    public enum Problem: Equatable {
        case saveFailed(String)
        case changedOnDisk
        /// Something to tell the user once, such as comments lost in a conversion.
        case notice(String)
    }

    static let saveDelay: Duration = .seconds(1)

    /// Text read from disk, or the text view's text once a window exists. Empty in line mode, where `lines` holds the file.
    public var text: String {
        get { textSource?() ?? loadedText }
        set { loadedText = newValue }
    }
    private var loadedText = ""
    var textSource: (() -> String)?
    /// The start of `text`, up to a length in UTF-16 units, without working out the rest.
    var textPrefixSource: ((Int) -> String)?
    public private(set) var format = TextFormat.standard
    /// The file as lines, in line mode: large JSONL is mapped rather than decoded into `text`, which is then empty.
    public private(set) var lines: LineList?
    /// Changes to `lines` not yet saved.
    public private(set) var lineEdits = LineEdits()
    public var isLineMode: Bool { lines != nil }
    public private(set) var problem: Problem? { didSet { onStateChange?() } }
    var onReload: (() -> Void)?
    /// Called whenever `problem` is set, including by every successful save.
    var onStateChange: (() -> Void)?

    private var drafts: DraftStore { (NSDocumentController.shared as? DocumentController)?.drafts ?? .standard }
    private var pendingSave: Task<Void, Never>?

    // AppKit notices edits through the undo manager, which is late (the end of the event) and can miss
    // edits after a reload. Counting edits here means no edit is ever mistaken for saved.
    // AppKit also asks for unsaved changes from its own queues while saving, so the counts are behind a lock.
    private struct EditCounts {
        var edits = 0
        var written = 0
        var saved = 0
    }
    private nonisolated let counts = Mutex(EditCounts())
    /// The text as it is on disk, once read or saved. Nil when unknown, such as after keeping this version
    /// over a change on disk: the disk then holds something else, so matching it says nothing.
    private var diskText: String?
    private var writtenText: String?

    public nonisolated override var hasUnautosavedChanges: Bool { counts.withLock { $0.edits != $0.saved } }
    public nonisolated override var isDocumentEdited: Bool { hasUnautosavedChanges }

    /// Counts the edit at once, so quitting right away still saves it. Telling AppKit redraws the title bar,
    /// which must wait: laying out a text view in the middle of an edit crashes.
    private func markEdited() {
        counts.withLock { $0.edits += 1 }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.hasUnautosavedChanges else { return }
            self.updateChangeCount(.changeDone)
        }
    }

    public override class var autosavesInPlace: Bool { true }
    /// Any file opens as text. Without this, AppKit finds no type it can read and turns off File > Open….
    public override class var readableTypes: [String] { ["public.data"] }
    public override class var writableTypes: [String] { ["public.data"] }
    public override class func isNativeType(_ type: String) -> Bool { type == "public.data" }
    public override class func canConcurrentlyReadDocuments(ofType typeName: String) -> Bool { false }

    public var isPlainviewDraft: Bool { drafts.contains(fileURL) }

    /// A draft is named after its first line. AppKit also reads and sets this from a background queue while saving.
    /// There the text can't be read, so the name comes from the file, and setting it waits for the main thread.
    public nonisolated override var displayName: String! {
        get {
            guard Thread.isMainThread else { return fileURL.map { FileManager.default.displayName(atPath: $0.path) } ?? "Untitled" }
            return MainActor.assumeIsolated { draftName ?? super.displayName }
        }
        set {
            if Thread.isMainThread {
                MainActor.assumeIsolated { super.displayName = newValue }
            } else {
                DispatchQueue.main.async { super.displayName = newValue }
            }
        }
    }

    private var draftName: String? {
        isPlainviewDraft ? DraftStore.name(for: textPrefixSource?(4096) ?? String(text.prefix(4096))) : nil
    }

    /// The text as last read from disk.
    var reloadedText: String { loadedText }

    public override func makeWindowControllers() {
        addWindowController(DocumentWindowController(document: self))
    }

    // MARK: File type

    /// Stands for plain text where a bundle id is expected.
    static let plainTextID = "plain"

    /// The type chosen in the status bar. Nil follows the file extension.
    private var chosenType: String?
    var onTypeChange: (() -> Void)?

    /// The bundle for this document, or nil for plain text.
    public var bundle: (any LanguageBundle)? {
        let registry = BundleRegistry.builtIn
        let found = if let chosenType { registry.bundle(id: chosenType) } else {
            registry.bundle(forExtension: fileURL?.pathExtension ?? "")
        }
        return found.flatMap { AppSettings.shared.disabledBundles.contains($0.info.id) ? nil : $0 }
    }

    /// Chooses a bundle by id. Drafts remember the choice.
    public func chooseType(_ id: String) {
        chosenType = id
        if isPlainviewDraft, let fileURL { try? drafts.setType(id, of: fileURL) }
        onTypeChange?()
    }

    /// AppKit sets this from a background queue while saving to a new place, so the change is handled on the main thread.
    public nonisolated override var fileURL: URL? {
        didSet {
            guard fileURL != oldValue else { return }
            if Thread.isMainThread {
                MainActor.assumeIsolated { fileURLDidChange() }
            } else {
                DispatchQueue.main.async { self.fileURLDidChange() }
            }
        }
    }

    private func fileURLDidChange() {
        if let fileURL, isPlainviewDraft { chosenType = drafts.type(of: fileURL) }
        onTypeChange?()
    }

    func show(notice: String) { problem = .notice(notice) }
    func dismissNotice() { if case .notice = problem { problem = nil } }

    // MARK: Reading and writing

    /// Reads large JSONL in line mode, mapping it; any other file is decoded by `read(from:ofType:)` for data.
    /// AppKit reads on the main thread, as `canConcurrentlyReadDocuments` is false: for opening, reverting and versions.
    public override nonisolated func read(from url: URL, ofType typeName: String) throws {
        let file = try? LineFile(contentsOf: url)
        let format = MainActor.assumeIsolated { file.flatMap { lineFormat(for: $0, at: url) } }
        guard let file, let format else {
            try super.read(from: url, ofType: typeName)   // calls read(from data:), which leaves line mode
            return
        }
        MainActor.assumeIsolated {
            self.lines = LineList(file: file)
            self.lineEdits = LineEdits()
            self.loadedText = ""
            self.format = format
            self.counts.withLock { $0.saved = $0.edits }
            self.diskText = nil
            self.onReload?()
        }
    }

    public override nonisolated func read(from data: Data, ofType typeName: String) throws {
        let (text, format) = try TextFile.decode(data)
        MainActor.assumeIsolated {
            self.lines = nil
            self.lineEdits = LineEdits()
            self.loadedText = text
            self.format = format
            self.counts.withLock { $0.saved = $0.edits }
            self.diskText = text
            self.onReload?()
        }
    }

    /// The format for line mode, when `file`, read from `url`, should be read that way: its type has a record expander,
    /// it's larger than the large file limit, and its bytes are UTF-8 with LF or CRLF line endings, or both.
    private func lineFormat(for file: LineFile, at url: URL) -> TextFormat? {
        let registry = BundleRegistry.builtIn
        let found = if let chosenType { registry.bundle(id: chosenType) } else { registry.bundle(forExtension: url.pathExtension) }
        let bundle = found.flatMap { AppSettings.shared.disabledBundles.contains($0.info.id) ? nil : $0 }
        guard bundle?.recordExpander != nil, file.data.count > DocumentWindowController.largeFileLimit else { return nil }
        return file.listFormat
    }

    /// Switches to line mode, such as after JSONL is chosen for a large file. False when the file doesn't hold
    /// the text (unsaved edits or a change on disk waiting) or can't be read as lines; nothing changes then.
    @discardableResult
    public func enterLineMode() -> Bool {
        guard !isLineMode, let url = fileURL, !hasUnautosavedChanges, problem != .changedOnDisk,
              let file = try? LineFile(contentsOf: url), let format = lineFormat(for: file, at: url) else { return false }
        lines = LineList(file: file)
        lineEdits = LineEdits()
        loadedText = ""
        self.format = format
        diskText = nil
        return true
    }

    /// Leaves line mode by decoding the file, such as after another type is chosen. The window saves first:
    /// this needs no unsaved changes. Throws, changing nothing, when the file isn't text Plainview can decode.
    public func leaveLineMode() throws {
        guard let lines else { return }
        precondition(!hasUnautosavedChanges, "Save before leaving line mode.")
        let (text, format) = try TextFile.decode(lines.file.data)
        self.lines = nil
        lineEdits = LineEdits()
        loadedText = text
        self.format = format
        diskText = text
    }

    /// The window's scan of `lines` has finished: keep the complete list, which saving needs.
    func linesScanned(_ scanned: LineList) {
        guard let lines, scanned.file.id == lines.file.id, scanned.isComplete else { return }
        self.lines = scanned
    }

    public override func data(ofType typeName: String) throws -> Data {
        counts.withLock { $0.written = $0.edits }
        let text = text
        writtenText = text
        return try TextFile.encode(text, as: format)
    }

    /// Called by the window after every change to the text, including undo.
    func textDidChange() {
        markEdited()
        pendingSave?.cancel()
        pendingSave = Task { [weak self] in
            try? await Task.sleep(for: Self.saveDelay)
            guard !Task.isCancelled else { return }
            self?.saveNow()
        }
    }

    /// After a change that may leave the text to save as it was, such as expanding a record or an undo:
    /// when the text matches the disk again, the document is no longer edited and needs no save.
    func textMayMatchDisk() {
        guard hasUnautosavedChanges, problem != .changedOnDisk, let diskText, text == diskText else { return }
        pendingSave?.cancel()
        counts.withLock { $0.saved = $0.edits }
        updateChangeCount(.changeCleared)
    }

    /// Saves pending edits without showing any alert. Failures appear in `problem`.
    public func saveNow(completion: (() -> Void)? = nil) {
        pendingSave?.cancel()
        guard hasUnautosavedChanges, fileURL != nil else { completion?(); return }
        if problem == .changedOnDisk || hasChangedOnDisk {
            problem = .changedOnDisk
            completion?()
            return
        }
        autosave(withImplicitCancellability: false) { _ in completion?() }
    }

    public override func save(
        to url: URL, ofType typeName: String, for operation: NSDocument.SaveOperationType,
        completionHandler: @escaping ((any Error)?) -> Void
    ) {
        let draft = isPlainviewDraft ? fileURL : nil
        super.save(to: url, ofType: typeName, for: operation) { error in
            if let error {
                self.problem = .saveFailed(error.localizedDescription)
            } else {
                // Saved first, so the window sees the saved state when the problem changes.
                self.counts.withLock { $0.saved = $0.written }
                self.diskText = self.writtenText
                // A notice stays until it is dismissed. Set even when it was already nil, so the window hears of the save.
                if case .notice = self.problem {} else { self.problem = nil }
                // The text now lives where the user chose, so the draft is no longer needed.
                if operation == .saveAsOperation, let draft, draft != url { try? FileManager.default.removeItem(at: draft) }
            }
            completionHandler(error)
        }
    }

    func retrySave() {
        diskText = nil
        markEdited()
        saveNow()
    }

    public func convertToUTF8() {
        format.encoding = .utf8
        format.byteOrderMark = []
        diskText = nil
        markEdited()
        problem = nil
        saveNow()
    }

    // MARK: Changes made by other programs

    private var diskDate: Date? {
        guard var url = fileURL else { return nil }
        url.removeAllCachedResourceValues()
        return try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
    }

    private var hasChangedOnDisk: Bool {
        guard let diskDate, let known = fileModificationDate else { return false }
        return diskDate != known
    }

    public override nonisolated func presentedItemDidChange() {
        DispatchQueue.main.async { self.checkDisk() }
    }

    func checkDisk() {
        guard hasChangedOnDisk, let url = fileURL else { return }
        if hasUnautosavedChanges {
            problem = .changedOnDisk
        } else {
            do { try revert(toContentsOf: url, ofType: fileType ?? "public.data") }
            catch { problem = .changedOnDisk }
        }
    }

    public func keepMine() {
        fileModificationDate = diskDate
        problem = nil
        diskText = nil
        markEdited()
        saveNow()
    }

    public func useDiskVersion() {
        guard let url = fileURL else { return }
        do {
            try revert(toContentsOf: url, ofType: fileType ?? "public.data")
            problem = nil
        } catch { problem = .saveFailed(error.localizedDescription) }
    }

    // MARK: Closing and drafts

    public override func close() {
        pendingSave?.cancel()
        let emptyDraft = isPlainviewDraft && text.isEmpty ? fileURL : nil
        super.close()
        if let emptyDraft { try? FileManager.default.removeItem(at: emptyDraft) }
    }

    @IBAction public override func save(_ sender: Any?) {
        if isPlainviewDraft { saveAs(sender) } else { saveNow() }
    }

    public override func prepareSavePanel(_ savePanel: NSSavePanel) -> Bool {
        savePanel.allowedContentTypes = []
        savePanel.allowsOtherFileTypes = true
        savePanel.isExtensionHidden = false
        if isPlainviewDraft {
            let name = displayName.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
            savePanel.nameFieldStringValue = name + ".txt"
            savePanel.directoryURL = .documentsDirectory
        }
        return true
    }
}
