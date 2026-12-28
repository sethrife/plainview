import AppKit
import CSVBundle
import PlainviewEditor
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
    private var loadedText = "" {
        // The separator guessed from it may change.
        didSet { guessedSeparator = nil }
    }
    var textSource: (() -> String)?
    /// The start of `text`, up to a length in UTF-16 units, without working out the rest.
    var textPrefixSource: ((Int) -> String)?
    public private(set) var format = TextFormat.standard
    /// The file as lines, in line mode: large JSONL is mapped rather than decoded into `text`, which is then empty.
    public private(set) var lines: LineList? {
        // Saves wait for a complete list (`saveNow`): start them once the window's scan, or any other, completes it.
        didSet { if !savesAfterScan.isEmpty, lines?.isComplete ?? true { runSavesAfterScan() } }
    }
    /// Changes to `lines` not yet saved.
    public private(set) var lineEdits = LineEdits()
    /// Counts changes that move lines (deleting, adding, replacing every line), so a save can tell whether the document's
    /// lines still line up with what it wrote.
    private var lineMoves = 0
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
    /// In line mode, where `diskText` isn't kept, whether the disk may hold something other than the mapped file, such
    /// as after keeping this version over a change on disk or trying a failed save again, until a save works: having no
    /// changes left then says nothing.
    private var isDiskUnknown = false

    /// The document's undo manager, which the window blocks while Format runs on every line of the record list.
    private let documentUndo = BlockableUndoManager()

    /// Given without letting NSDocument watch it. NSDocument counts changes by watching its undo manager, and an undo
    /// step it sees registered while a save is running waits on the main thread until the save ends: expanding a record
    /// while a large file saves would hang the window. The document counts its own changes (`markEdited()`) and clears
    /// AppKit's count when nothing is left to save, so it needs none of that.
    public override var undoManager: UndoManager? {
        get { documentUndo }
        set {}
    }

    /// Counts changes to what the document holds: every change to the text or the lines, undo included
    /// (`textDidChange()`, which changing lines goes through), a reload, entering and leaving line mode, and a change of
    /// encoding. Not a save, nor
    /// anything that only asks for one, such as Try Again or Keep Mine, which count an edit but leave the text as it was.
    private(set) var contentVersion = 0
    /// Whether the document is reading its file again by itself, as another program changed it and there was nothing
    /// unsaved to keep.
    private(set) var isRevertingForDiskChange = false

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

    /// AppKit counts an edit for every undo step, which writes "Edited" under the title. Some undo steps leave nothing
    /// to save: expanding and collapsing a record, in the editor as in line mode, and changing a CSV file's separator or
    /// header row, which is saved with the file at once. So AppKit's count is cleared whenever there is nothing to save.
    /// AppKit counts the step when the event's undo group closes, after the window has compared the text with the disk
    /// (`textMayMatchDisk()`), so the comparison alone can't clear it.
    public override func updateChangeCount(_ change: NSDocument.ChangeType) {
        super.updateChangeCount(change)
        guard change != .changeCleared, change != .changeAutosaved else { return }
        clearAppKitEdits()
    }

    /// AppKit's count of edits follows the document's own (`hasUnautosavedChanges`): when there is nothing to save,
    /// AppKit counts nothing either. Every change to the text or the lines is counted here before AppKit hears of it.
    /// In line mode AppKit's count also goes up for each change typed in an expanded record, and a save that starts
    /// between them leaves it behind.
    private func clearAppKitEdits() {
        guard !hasUnautosavedChanges, super.isDocumentEdited else { return }
        super.updateChangeCount(.changeCleared)
    }

    /// After a save that leaves nothing to save, tells AppKit again. AppKit counts the save, and shows "Edited" or
    /// not, while the save ends, before its completion here counts it saved; it shows the state again only when told
    /// of a change.
    private func showSavedState() {
        guard !hasUnautosavedChanges else { return }
        super.updateChangeCount(.changeCleared)
        for controller in windowControllers where controller.window?.isDocumentEdited == true {
            controller.setDocumentEdited(false)
        }
    }

    /// Whether AppKit counts an unsaved edit, as the title bar shows it. For tests.
    var appKitCountsAnEdit: Bool { super.isDocumentEdited }

    /// Counts an edit in AppKit only, as an undo step or a change typed during a save does. For tests.
    func countAppKitEditForTesting() { super.updateChangeCount(.changeDone) }

    #if DEBUG
    /// Runs `hook` on the thread of the next save in line mode, once it has its snapshot, before it writes: a test can
    /// hold the save there. Debug builds only, so a release save takes no lock for it.
    func beforeNextLineWriteForTesting(_ hook: @escaping @Sendable () -> Void) { writeHook.withLock { $0 = hook } }
    private nonisolated let writeHook = Mutex<(@Sendable () -> Void)?>(nil)

    /// For each scan of a written file whose rows may read otherwise, whether it ran on the main thread. For tests.
    var rescanThreadsForTesting: [Bool] { rescanThreads.withLock { $0 } }
    private nonisolated let rescanThreads = Mutex<[Bool]>([])
    #endif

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
        isPlainviewDraft ? DraftStore.name(for: linesPrefix ?? textPrefixSource?(4096) ?? String(text.prefix(4096))) : nil
    }

    /// In line mode, about the first 4,096 bytes of the lines, with their changes (`LineEdits.textPrefix(in:)`).
    private var linesPrefix: String? {
        lines.map { lineEdits.textPrefix(in: $0) }
    }

    /// Whether the document has no text. Never in line mode, which is only for large files.
    var isEmpty: Bool { !isLineMode && text.isEmpty }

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
    /// Asked before the user's choice of type, with its id and the bundle it would give, or nil for plain text. False
    /// refuses it.
    var mayChooseType: ((_ id: String, _ bundle: (any LanguageBundle)?) -> Bool)?

    /// The bundle for this document, or nil for plain text. A type with a separator reads with this file's settings.
    public var bundle: (any LanguageBundle)? { bundle(choosing: chosenType) }

    /// The bundle the type `id` gives this document, or the file extension's when nil; nil for plain text. A type
    /// with a separator reads with `settings`, or this file's.
    private func bundle(choosing id: String?, settings: SeparatorSettings? = nil) -> (any LanguageBundle)? {
        let registry = BundleRegistry.builtIn
        let found = if let id { registry.bundle(id: id) } else { registry.bundle(forExtension: fileURL?.pathExtension ?? "") }
        let settings = settings ?? separatorSettingsValue
        return found.flatMap { AppSettings.shared.disabledBundles.contains($0.info.id) ? nil : configured($0, settings: settings) }
    }

    /// Chooses a bundle by id, unless `mayChooseType` refuses it. Drafts remember the choice. A separator chosen for
    /// one type isn't another's: choosing a different type goes back to its guess or default, keeping the header
    /// setting. The window's undo of a change of type puts back the settings with the type.
    public func chooseType(_ id: String) {
        var settings = separatorSettingsValue
        let current = bundle?.info.id
        // Bundles built to ask about the type guess its separator, which mustn't replace the guess of the type in use
        // when the type is refused, or isn't chosen yet: a guess made again later reads whatever file is mapped then.
        let guess = guessedSeparator
        if bundle(choosing: id)?.info.id != current { settings.separator = nil }
        let candidate = bundle(choosing: id, settings: settings)
        guessedSeparator = guess
        if let mayChooseType, !mayChooseType(id, candidate) { return }
        chosenType = id
        if settings != separatorSettingsValue {
            separatorSettings.withLock { $0 = settings }
            writeSettingsNow(settings)
        }
        if isPlainviewDraft, let fileURL { try? drafts.setType(id, of: fileURL) }
        isChoosingType = true
        defer { isChoosingType = false }
        onTypeChange?()
    }

    /// Whether the type is changing because the user chose one with `chooseType`, rather than, say, undo putting one
    /// back or the file's extension changing.
    private(set) var isChoosingType = false

    /// The type chosen, or nil when it follows the file extension.
    var chosenTypeID: String? { chosenType }

    // MARK: Separator

    /// How a file of a type with a separator, such as CSV, is read. `separator` nil means the guess or the default.
    struct SeparatorSettings: Codable, Hashable, Sendable {
        var separator: String?
        var firstRowIsHeader = true

        init(separator: String? = nil, firstRowIsHeader: Bool = true) {
            self.separator = separator
            self.firstRowIsHeader = firstRowIsHeader
        }

        /// Reads what it can: a missing key keeps its default, and a separator that can't split fields
        /// (`CSVParser.isUsableSeparator`) is dropped for the guess or the default.
        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            let separator = try? container.decodeIfPresent(String.self, forKey: .separator)
            if let separator, separator.count == 1, let character = separator.first,
               CSVParser.isUsableSeparator(character) {
                self.separator = separator
            }
            firstRowIsHeader = (try? container.decodeIfPresent(Bool.self, forKey: .firstRowIsHeader)) ?? true
        }
    }

    /// The type chosen and the separator settings, which undoing a change of type puts back together.
    struct TypeChoice: Hashable, Sendable {
        var type: String?
        var settings: SeparatorSettings
    }

    var typeChoice: TypeChoice { TypeChoice(type: chosenType, settings: separatorSettingsValue) }

    /// Puts back an earlier type choice and settings, such as for undo, and applies them once. When the type then
    /// isn't `bundleID`, such as after the file's extension changed, `bundleID` is chosen instead. A type turned off
    /// in Settings is never chosen: plain text is, unless the choice follows the extension. Drafts remember it.
    /// `writingAttribute` false leaves the settings kept on the file for the next save to write, for a change that
    /// puts back another file's text along with them, such as undoing Convert Separator in the record list.
    func restoreTypeChoice(_ choice: TypeChoice, bundleID: String?, writingAttribute: Bool = true) {
        let disabled = AppSettings.shared.disabledBundles
        let target = bundleID.flatMap { disabled.contains($0) ? nil : $0 }
        chosenType = choice.type
        let before = separatorSettings.withLock { settings in
            defer { settings = choice.settings }
            return settings
        }
        if bundle?.info.id != target || chosenType.map(disabled.contains) == true {
            chosenType = target ?? Self.plainTextID
        }
        if isPlainviewDraft, let fileURL { try? drafts.setType(chosenType, of: fileURL) }
        if writingAttribute { writeSettingsNow(choice.settings) } else { awaitSave(changingFrom: before) }
        onTypeChange?()
    }

    /// The extended attribute that keeps the settings with the file, so they follow it when it moves.
    nonisolated static let separatorAttribute = "app.plainview.csv"

    /// Behind a lock: saves, which write the settings to the file, may run away from the main thread.
    private nonisolated let separatorSettings = Mutex(SeparatorSettings())

    /// Settings changed for text not saved yet, such as Convert Separator's in the record list, which the next save
    /// writes to the file with that text, even the defaults, which it then writes by removing any kept there.
    struct AwaitedSettings: Sendable {
        /// Whether settings wait for a save.
        var isAwaiting = false
        /// Meanwhile, the separator of the text on disk, which settings written at once, such as the header's, keep.
        var diskSeparator: String?
        /// Counts changes that wait, so a save can tell whether one came after it started.
        var version = 0
    }
    /// Behind a lock: saves read and clear it away from the main thread.
    private nonisolated let awaitedSettings = Mutex(AwaitedSettings())

    /// The separator the file's text suggests for one type.
    struct SeparatorGuess: Hashable, Sendable {
        let typeID: String
        let value: Character?
    }
    /// The separator the file's text suggests, for one type, worked out once each time the file is read (see
    /// `loadedText`), so it doesn't change while the user types, nor in line mode when a save maps another file.
    private var guessedSeparator: SeparatorGuess?

    /// The guess the type in use reads with, worked out now if it wasn't; nil for a type without a separator. The
    /// record list keeps it with the rows found, for undo to put back with them (`restoreSeparatorGuess(_:)`).
    var separatorGuess: SeparatorGuess? {
        guard let bundle, bundle.separatorChoice != nil else { return nil }
        return guessedSeparator?.typeID == bundle.info.id ? guessedSeparator : nil
    }

    /// Puts back a guess kept with rows found from it, such as by undo bringing back another file's rows: a guess
    /// made again would read the file mapped now. Nil guesses again when next asked. Before the type and settings.
    func restoreSeparatorGuess(_ guess: SeparatorGuess?) { guessedSeparator = guess }
    /// A file about to be mapped in line mode, whose start the separator is guessed from while its list is made.
    private var fileBeingMapped: LineFile?

    var separatorSettingsValue: SeparatorSettings { separatorSettings.withLock { $0 } }

    /// Chooses how fields are separated. Remembered with the file: at once, or with `writingAttribute` false, by the
    /// next save, for a change saved with new text, such as Convert Separator's in the record list, so the file never
    /// holds the old text with the new separator's settings.
    func setSeparator(_ separator: Character, writingAttribute: Bool = true) {
        changeSeparatorSettings(writingAttribute: writingAttribute) { $0.separator = String(separator) }
    }

    /// Chooses whether the first row names the fields. Remembered with the file.
    func setFirstRowIsHeader(_ isHeader: Bool) { changeSeparatorSettings { $0.firstRowIsHeader = isHeader } }

    /// Puts back earlier settings, such as for undo.
    func restoreSeparatorSettings(_ settings: SeparatorSettings) { changeSeparatorSettings { $0 = settings } }

    private func changeSeparatorSettings(writingAttribute: Bool = true, _ change: (inout SeparatorSettings) -> Void) {
        let (before, settings) = separatorSettings.withLock { settings in
            let before = settings
            change(&settings)
            return (before, settings)
        }
        if writingAttribute { writeSettingsNow(settings) } else { awaitSave(changingFrom: before) }
        onTypeChange?()
    }

    /// Writes `settings` to the file at once, but while settings wait for a save, with the separator of the text on
    /// disk: the file never holds text with another text's separator.
    private func writeSettingsNow(_ settings: SeparatorSettings) {
        guard let fileURL else { return }
        var written = settings
        awaitedSettings.withLock { if $0.isAwaiting { written.separator = $0.diskSeparator } }
        Self.writeSeparatorSettings(written, to: fileURL)
    }

    /// Leaves settings changed from `before` for the next save to write with its text.
    private func awaitSave(changingFrom before: SeparatorSettings) {
        awaitedSettings.withLock { awaited in
            if !awaited.isAwaiting {
                awaited.isAwaiting = true
                awaited.diskSeparator = before.separator
            }
            awaited.version += 1
        }
    }

    /// The bundle's separator for this file: chosen, guessed from the text as read, or the type's default.
    private func configured(_ bundle: any LanguageBundle, settings: SeparatorSettings) -> any LanguageBundle {
        guard let choice = bundle.separatorChoice else { return bundle }
        let guessed: Character?
        if let cached = guessedSeparator, cached.typeID == bundle.info.id {
            guessed = cached.value
        } else {
            guessed = choice.guessedSeparator(in: separatorSample)
            guessedSeparator = SeparatorGuess(typeID: bundle.info.id, value: guessed)
        }
        return choice.configured(separator: settings.separator?.first ?? guessed ?? choice.defaultSeparator,
                                 firstRowIsHeader: settings.firstRowIsHeader)
    }

    /// The start of the text the separator is guessed from: in line mode, the first 64 KB of the mapped file, read as
    /// UTF-8 up to its last whole character; otherwise the first 64K characters of the text as read.
    private var separatorSample: String {
        guard let file = fileBeingMapped ?? lines?.file else { return String(loadedText.prefix(65_536)) }
        var end = min(file.data.count, file.bodyStart + 65_536)
        if end < file.data.count {
            // Back to the start of a character cut at the end.
            while end > file.bodyStart, file.data[end] & 0xC0 == 0x80 { end -= 1 }
        }
        return String(decoding: file.data[file.bodyStart..<end], as: UTF8.self)
    }

    /// The row scanner of this document's type, with its separator, for its lines in line mode: nil for a type whose
    /// records are lines, such as JSONL.
    var rowScanner: (any RowScanner)? { bundle?.recordFinder?.rowScanner }

    /// A new list of `file` to scan, with the row scanner its type and settings give, the separator guessed from the
    /// file's start when not chosen. Forgets an earlier guess, as reading a file does.
    private func newList(of file: LineFile) -> LineList {
        guessedSeparator = nil
        fileBeingMapped = file
        defer { fileBeingMapped = nil }
        return LineList(file: file, scanner: rowScanner)
    }

    nonisolated static func readSeparatorSettings(from url: URL) -> SeparatorSettings? {
        let size = getxattr(url.path, separatorAttribute, nil, 0, 0, 0)
        guard size > 0 else { return nil }
        var data = Data(count: size)
        let read = data.withUnsafeMutableBytes { getxattr(url.path, separatorAttribute, $0.baseAddress, size, 0, 0) }
        guard read == size else { return nil }
        return try? JSONDecoder().decode(SeparatorSettings.self, from: data)
    }

    /// Writes the settings to the file, or removes them when they are the defaults. A file that can't keep them, such
    /// as on some network disks, keeps them only while it is open.
    nonisolated static func writeSeparatorSettings(_ settings: SeparatorSettings, to url: URL) {
        guard settings != SeparatorSettings() else {
            removexattr(url.path, separatorAttribute, 0)
            return
        }
        guard let data = try? JSONEncoder().encode(settings) else { return }
        _ = data.withUnsafeBytes { setxattr(url.path, separatorAttribute, $0.baseAddress, data.count, 0, 0) }
    }

    /// Puts back an earlier choice of type without applying it, such as the record list's own type after the window
    /// couldn't leave the list. Drafts remember it.
    func restoreType(_ id: String?) {
        guard id != chosenType else { return }
        chosenType = id
        if isPlainviewDraft, let fileURL { try? drafts.setType(id, of: fileURL) }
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
        // Reading the same file again, such as reverting after another program changed it, keeps the settings in use
        // when the file has none: programs that replace the file drop its extended attributes.
        let saved = Self.readSeparatorSettings(from: url)
        let isSameFile = fileURL.map { $0.standardizedFileURL == url.standardizedFileURL } ?? false
        if saved != nil || !isSameFile { separatorSettings.withLock { $0 = saved ?? SeparatorSettings() } }
        // Most files are small, or of a type without records: they are read without cloning or mapping them first.
        let size = Self.fileSize(of: url)
        let file = MainActor.assumeIsolated { mayUseLineMode(at: url, size: size) } ? try? LineFile(cloneOf: url) : nil
        let format = MainActor.assumeIsolated { file.flatMap { lineFormat(for: $0, at: url) } }
        guard let file, let format else {
            try super.read(from: url, ofType: typeName)   // calls read(from data:), which leaves line mode
            return
        }
        MainActor.assumeIsolated {
            self.loadedText = ""
            self.lines = self.newList(of: file)
            self.lineEdits = LineEdits()
            self.contentVersion += 1
            self.format = format
            self.counts.withLock { $0.saved = $0.edits }
            self.diskText = nil
            self.isDiskUnknown = false
            self.onReload?()
        }
    }

    public override nonisolated func read(from data: Data, ofType typeName: String) throws {
        let (text, format) = try TextFile.decode(data)
        MainActor.assumeIsolated {
            self.lines = nil
            self.lineEdits = LineEdits()
            self.contentVersion += 1
            self.loadedText = text
            self.format = format
            self.counts.withLock { $0.saved = $0.edits }
            self.diskText = text
            self.isDiskUnknown = false
            self.onReload?()
        }
    }

    /// Whether a file at `url` of `size` bytes may be read in line mode, before it is mapped: its type has a record
    /// expander, and it's larger than the large file limit.
    private func mayUseLineMode(at url: URL, size: Int) -> Bool {
        let registry = BundleRegistry.builtIn
        let found = if let chosenType { registry.bundle(id: chosenType) } else { registry.bundle(forExtension: url.pathExtension) }
        let bundle = found.flatMap { AppSettings.shared.disabledBundles.contains($0.info.id) ? nil : $0 }
        return bundle?.canUseRecordList == true && size > DocumentWindowController.largeFileLimit
    }

    /// A file's size as it is now, or `Int.max` when it can't be read, leaving the file itself to say. A symbolic
    /// link gives the size of the file it points to, as mapping it does.
    private nonisolated static func fileSize(of url: URL) -> Int {
        var url = url.resolvingSymlinksInPath()
        url.removeAllCachedResourceValues()
        return (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? Int.max
    }

    /// The format for line mode, when `file`, read from `url`, should be read that way: as `mayUseLineMode(at:size:)`
    /// says for its size, and its bytes are UTF-8 with LF or CRLF line endings, or both.
    private func lineFormat(for file: LineFile, at url: URL) -> TextFormat? {
        guard mayUseLineMode(at: url, size: file.data.count) else { return nil }
        return file.listFormat
    }

    /// Switches to line mode, such as after JSONL is chosen for a large file. False when the file doesn't hold
    /// the text (unsaved edits or a change on disk waiting) or can't be read as lines; nothing changes then.
    @discardableResult
    public func enterLineMode() -> Bool {
        guard !isLineMode, let url = fileURL, !hasUnautosavedChanges, problem != .changedOnDisk,
              mayUseLineMode(at: url, size: Self.fileSize(of: url)),
              let file = try? LineFile(cloneOf: url), let format = lineFormat(for: file, at: url) else { return false }
        loadedText = ""
        lines = newList(of: file)
        lineEdits = LineEdits()
        contentVersion += 1
        self.format = format
        diskText = nil
        isDiskUnknown = false
        return true
    }

    /// Leaves line mode by decoding the file, such as after another type is chosen. The window saves first: false,
    /// changing nothing, while there are unsaved changes, or changes to the mapped file, which decoding it would lose.
    /// Throws, changing nothing, when the file isn't text Plainview can decode.
    @discardableResult
    public func leaveLineMode() throws -> Bool {
        guard let lines else { return true }
        guard !hasUnautosavedChanges, lineEdits.isEmpty else { return false }
        let (text, format) = try TextFile.decode(lines.file.data)
        self.lines = nil
        lineEdits = LineEdits()
        contentVersion += 1
        loadedText = text
        self.format = format
        diskText = text
        isDiskUnknown = false
        return true
    }

    /// The window's scan of `lines` has finished: keep the complete list, which saving needs.
    func linesScanned(_ scanned: LineList) {
        guard let lines, scanned.file.id == lines.file.id, scanned.scansAlike(lines), scanned.isComplete,
              !lines.isComplete else { return }
        self.lines = scanned
    }

    /// Finds the rows of the mapped file again with the row scanner the type and settings give now, such as after a
    /// change of separator, which moves where CSV rows end. Only with nothing to save: the changes, and any save under
    /// way, would read rows of the old list. False, changing nothing, otherwise, or when the rows are already found
    /// that way. The window scans the new list.
    @discardableResult
    func rescanLines() -> Bool {
        guard let lines, !linesMatchScanner, !hasUnautosavedChanges, lineEdits.isEmpty, !isWritingLines else { return false }
        self.lines = LineList(file: lines.file, scanner: rowScanner)
        lineMoves += 1
        contentVersion += 1
        return true
    }

    /// Whether the document's rows are found as its type and settings say now (`rowScanner`).
    var linesMatchScanner: Bool {
        guard let lines else { return true }
        return lines.scansAlike(LineList(file: lines.file, scanner: rowScanner))
    }

    /// Puts back lines and changes kept from before, or new lines read another way, such as undo of a separator
    /// change, which brings back the rows as the old separator found them, with the changes that read them: lists
    /// scanned two ways never mix. With `lines` of the file mapped now and no changes, the document matches it as it
    /// did; lines of another file, such as one written by Convert Separator or mapped before a save since, are saved.
    func restoreLines(_ lines: LineList, edits: LineEdits) {
        guard self.lines != nil else { return }
        precondition(lines.isComplete || edits.isAligned, "Delete or add lines once the file is scanned.")
        let sameFile = lines.file.id == self.lines?.file.id
        self.lines = lines
        lineEdits = edits
        lineMoves += 1
        // The disk holds another file: whatever it holds, these lines are written over it.
        if !sameFile { isDiskUnknown = true }
        lineEditsDidChange()
    }

    // MARK: Line mode changes

    /// The lines that expanded records would be saved as, by line, for records that were changed. Set by the window.
    /// Unchanged records aren't included: their lines are saved as they are in the file, byte for byte.
    /// It is asked while a save takes its snapshot and must not move lines (`setLineEdits(_:)`): if it does, that save
    /// leaves the records out, and the save that follows writes them.
    var expandedLinesSource: (() -> [Int: String])?
    /// Called after a save in line mode, once `lines` is the new file and `lineEdits` what is left, with the lines the
    /// save wrote from expanded records, in order. Set by the window. After a save during which lines moved, `lineEdits`
    /// still reads the old file, no line reads what the save wrote, and the lines are none: another save follows.
    ///
    /// The window must then treat the new file's text as each expanded record's original: a record saved unchanged,
    /// or saved and left as it was, isn't a change any more, and comparing it with the text it was expanded from would
    /// save it again. Undo kept from before the save must not hold `LineEdits` values relative to the old file either:
    /// lines the save wrote have different text in the new file, so undo should keep each line's absolute text and set
    /// it with `replaceLine(_:with:)`, which works out the change against whichever file is mapped.
    var onLinesSaved: (([Int]) -> Void)?

    /// Replaces a line in line mode, as collapsing a changed record does. Going back to the file's text undoes the change.
    /// Any line may be emptied: an empty last line is saved with the file's line ending, even where it had none
    /// (`LineFileWriter`), so it stays a line.
    ///
    /// Text may end in a carriage return, such as undo putting back a line's text from a file where it ended in
    /// `\r\r\n`. It is kept where the ending of the file line the line reads or replaced, in the file mapped now, is
    /// CRLF or there is none, which the writer copies after it, and dropped before a bare LF, which it would turn into
    /// a CRLF ending, and for a line that has no file line.
    func replaceLine(_ line: Int, with text: String) {
        guard let lines = scannedLines(through: line), line < lineEdits.count(in: lines) else { return }
        var text = text
        let keepsCR = lineEdits.origin(ofLine: line).map { origin in
            let (list, at) = origin.place(in: lines)
            return list.keepsCarriageReturn(ofLine: at)
        } ?? false
        if !keepsCR { while text.utf8.last == 0x0D { text.removeLast() } }
        lineEdits.replace(line: line, with: text, original: lineEdits.original(ofLine: line, in: lines), mayEndInCR: keepsCR,
                          mayHoldLineBreaks: lines.scanner != nil)
        lineEditsDidChange()
    }

    /// `lines`, scanned this far on this thread if the window's scan hasn't come back yet: the window only changes
    /// lines it has shown.
    private func scannedLines(through line: Int) -> LineList? {
        guard var lines else { return nil }
        if line >= lines.count, !lines.isComplete {
            while line >= lines.count, lines.scan(next: LineFile.chunkSize) {}
            self.lines = lines
        }
        return lines
    }

    /// Sets every change at once, as the window's undo steps that delete or add lines, Format, and their undo and redo
    /// do (`DocumentWindowController.changeLines`). The edits are relative to `lines`. Counts as a change that moves
    /// lines, even when they only replace lines.
    ///
    /// Edits that delete, add or read lines of another file need every line scanned, as `LineEdits` asks: lines found
    /// later would follow lines added at the end. Before then only replacing lines is allowed (`LineEdits.isAligned`).
    func setLineEdits(_ edits: LineEdits) {
        guard let lines else { return }
        precondition(lines.isComplete || edits.isAligned, "Delete or add lines once the file is scanned.")
        lineEdits = edits
        lineMoves += 1
        lineEditsDidChange()
    }

    private func lineEditsDidChange() {
        textDidChange()
        linesMayMatchDisk()
    }

    /// In line mode, with no changes and no changed expanded record, the document matches the disk again.
    /// Not while a save in line mode is writing: the change it writes isn't on disk yet, and once it is, what is left
    /// (`linesSaved`) brings the file's old text back as a change to save. Nor while what the disk holds is unknown.
    func linesMayMatchDisk() {
        defer { clearAppKitEdits() }
        guard isLineMode, hasUnautosavedChanges, problem != .changedOnDisk, !isDiskUnknown, lineEdits.isEmpty,
              !isWritingLines, expandedLinesSource?().isEmpty ?? true else { return }
        pendingSave?.cancel()
        counts.withLock { $0.saved = $0.edits }
        updateChangeCount(.changeCleared)
    }

    // MARK: Saving in line mode

    /// What a save in line mode writes, taken on the main thread when the save starts.
    fileprivate struct LineSnapshot: Sendable {
        let id = UUID()
        /// Complete lines.
        let lines: LineList
        /// What is written: `lineEdits` with the expanded records' saved lines set over them.
        let edits: LineEdits
        /// The document's `lineEdits` when the save started.
        let lineEdits: LineEdits
        /// The changed expanded records' saved lines, by document line.
        let expanded: [Int: String]
        /// The edit count when the save started: what the document has saved once it succeeds.
        let written: Int
        /// The count of changes that moved lines when the save started (`Document.lineMoves`).
        let lineMoves: Int
        /// The settings the lines are read with, which the save keeps on the file with them.
        let settings: SeparatorSettings
        /// When settings waited for a save as it started, the count of those changes (`AwaitedSettings.version`).
        let awaitedVersion: Int?
    }
    /// A save in line mode that has started and not yet finished.
    private struct LineSave: Sendable {
        let snapshot: LineSnapshot
        /// Where it saves to, and how, as AppKit gives them to `writeSafely(to:ofType:for:)`.
        let url: URL
        let operation: NSDocument.SaveOperationType
        /// Whether its writing has begun.
        var isClaimed = false
        /// What the writer wrote, once written, and the written file's modification date.
        var output: LineFileWriter.Output?
        var writtenDate: Date?
        /// The rows of the written file as its scanner finds them, when the writer said they may not be those it
        /// wrote (`LineFileWriter.Output.needsRescan`): scanned while writing, away from the main thread.
        var rescan: Rescan?
    }
    /// A written file's rows as a scan found them (`LineList`'s own values).
    private struct Rescan: Sendable {
        let starts: ContiguousArray<UInt32>
        let endings: LineEndings?
        let spans: RowSpans
        let readsPastEnds: Bool

        init(_ lines: LineList) {
            starts = lines.starts
            endings = lines.endings
            spans = lines.spans
            readsPastEnds = lines.readsPastEnds
        }

        /// The list of `file`, the file scanned, mapped again.
        func list(of file: LineFile, scanner: (any RowScanner)?) -> LineList {
            LineList(file: file, starts: starts, endings: endings, spans: spans, scanner: scanner,
                     readsPastEnds: readsPastEnds)
        }
    }
    /// Saves in line mode under way, in the order they started. Usually one, but AppKit can start a save, such as a
    /// Save To, while an autosave is writing: AppKit then writes them one at a time, each in its own call to
    /// `writeSafely(to:ofType:for:)` on its own thread, which finds the save it writes here.
    private nonisolated let lineSaves = Mutex([LineSave]())
    /// Whether a save in line mode has started and not yet finished.
    nonisolated var isWritingLines: Bool { lineSaves.withLock { !$0.isEmpty } }
    /// Work waiting for the saves in line mode under way to end (`afterLineSaves(_:)`).
    private var afterSaves: [() -> Void] = []

    /// Runs `work` once no save in line mode is under way: now, or when the last one under way ends, whether it worked
    /// or not, such as a change of separator, which can't find rows again while a save reads the old ones.
    func afterLineSaves(_ work: @escaping () -> Void) {
        guard isWritingLines else { return work() }
        afterSaves.append(work)
    }
    /// Completions of saves waiting for the window's scan to finish.
    private var savesAfterScan: [(() -> Void)?] = []

    /// The edits to write: the changed expanded records' saved lines win over older changes to their lines.
    private func savedEdits(for lines: LineList) -> (edits: LineEdits, expanded: [Int: String]) {
        var edits = lineEdits
        // Expanded records are on document lines, which deleted and added lines make other than the file's.
        let count = lineEdits.count(in: lines)
        let expanded = (expandedLinesSource?() ?? [:]).filter { line, _ in line < count }
        for (line, text) in expanded { edits.set(line: line, to: text, mayHoldLineBreaks: lines.scanner != nil) }
        return (edits, expanded)
    }

    /// `lines`, scanned to the end on this thread if the window's scan hasn't finished, such as when AppKit saves
    /// on quitting or closing.
    private func completeLines() -> LineList? {
        guard var lines else { return nil }
        if !lines.isComplete {
            lines.scanAll()
            self.lines = lines
        }
        return lines
    }

    private func runSavesAfterScan() {
        // Later, as `lines` may be set in the middle of a save.
        DispatchQueue.main.async { [weak self] in
            guard let self, !savesAfterScan.isEmpty else { return }
            let waiting = savesAfterScan
            savesAfterScan = []
            saveNow { for completion in waiting { completion?() } }
        }
    }

    public override nonisolated func canAsynchronouslyWrite(to url: URL, ofType typeName: String,
                                                            for saveOperation: NSDocument.SaveOperationType) -> Bool {
        lineSaves.withLock { $0.contains { !$0.isClaimed && $0.operation == saveOperation } }
    }

    /// Finds the save in line mode this write is for: the first not yet written to the same place in the same way,
    /// and failing that, in the same way, but only away from the main thread, where AppKit writes the saves this
    /// document started. A write on the main thread to another place, such as Duplicate's, never takes another save's
    /// snapshot. `write(to:ofType:)`, called from here on this thread, writes the snapshot found.
    public override nonisolated func writeSafely(to url: URL, ofType typeName: String,
                                                 for saveOperation: NSDocument.SaveOperationType) throws {
        let snapshot = lineSaves.withLock { saves -> LineSnapshot? in
            let waiting = saves.indices.filter { !saves[$0].isClaimed && saves[$0].operation == saveOperation }
            guard let index = waiting.first(where: { saves[$0].url.standardizedFileURL == url.standardizedFileURL })
                    ?? (Thread.isMainThread ? nil : waiting.first) else { return nil }
            saves[index].isClaimed = true
            return saves[index].snapshot
        }
        try LineSaveWriting.$snapshot.withValue(snapshot) {
            try LineSaveWriting.$isCopy.withValue(saveOperation == .saveToOperation) {
                try super.writeSafely(to: url, ofType: typeName, for: saveOperation)
            }
        }
        // A save replaces the file, and with it the settings kept on it. Settings changed for the text it writes,
        // such as by Convert Separator, are written now, defaults included.
        guard let snapshot else {
            let settings = separatorSettings.withLock { $0 }
            let awaited = saveOperation != .saveToOperation && awaitedSettings.withLock { awaited in
                defer { awaited.isAwaiting = false }
                return awaited.isAwaiting
            }
            if settings != SeparatorSettings() || awaited { Self.writeSeparatorSettings(settings, to: url) }
            return
        }
        // In line mode, the separator the snapshot's text was read with, whatever changed while it was written: a
        // separator chosen since reads other text, which a later save writes. The header row reads any text: as it is
        // now, which may have been written at once to the file this save replaced.
        let header = separatorSettings.withLock { $0.firstRowIsHeader }
        let written = SeparatorSettings(separator: snapshot.settings.separator, firstRowIsHeader: header)
        if written != SeparatorSettings() || written != snapshot.settings || snapshot.awaitedVersion != nil {
            Self.writeSeparatorSettings(written, to: url)
        }
        guard saveOperation != .saveToOperation else { return }
        awaitedSettings.withLock { awaited in
            guard awaited.isAwaiting else { return }
            if awaited.version == snapshot.awaitedVersion {
                awaited.isAwaiting = false
            } else {
                // Changed again while it wrote: the disk now holds the snapshot's text.
                awaited.diskSeparator = snapshot.settings.separator
            }
        }
    }

    /// In line mode, writes the snapshot taken when the save started, copying unchanged bytes. May run away from the
    /// main thread, so it reads nothing else of the document's.
    public override nonisolated func write(to url: URL, ofType typeName: String) throws {
        guard let snapshot = LineSaveWriting.snapshot else { return try super.write(to: url, ofType: typeName) }
        unblockUserInteraction()
        #if DEBUG
        writeHook.withLock { hook in
            defer { hook = nil }
            return hook
        }?()
        #endif
        let output = try LineFileWriter.write(snapshot.lines, edits: snapshot.edits, to: url)
        let date = Self.modificationDate(of: url)
        // Rows that may read otherwise are found here, on the save's thread, rather than on the main thread once it
        // ends: a scan of a large file takes seconds. A copy (Save To) isn't read back.
        var rescan: Rescan?
        if output.needsRescan, !LineSaveWriting.isCopy,
           let file = try? LineFile(data: Data(contentsOf: url, options: .alwaysMapped)), file.data.count == output.size {
            #if DEBUG
            rescanThreads.withLock { $0.append(Thread.isMainThread) }
            #endif
            var scanned = LineList(file: file, scanner: snapshot.lines.scanner)
            scanned.scanAll()
            rescan = Rescan(scanned)
        }
        lineSaves.withLock { saves in
            guard let index = saves.firstIndex(where: { $0.snapshot.id == snapshot.id }) else { return }
            saves[index].output = output
            saves[index].writtenDate = date
            saves[index].rescan = rescan
        }
    }

    /// A file's modification date as it is now, or nil when it can't be read.
    private nonisolated static func modificationDate(of url: URL) -> Date? {
        var url = url
        url.removeAllCachedResourceValues()
        return try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
    }

    /// After a save in line mode: maps the file written, with the line starts the writer found, or in row mode where
    /// rows may read otherwise, those the save's own scan found (`LineSave.rescan`), and keeps the changes made since
    /// the snapshot. The file is taken as the one written when its size and modification date are those written; the
    /// date is read after the copy is made, so a change made before the copy shows as another date.
    private func linesSaved(_ snapshot: LineSnapshot, output: LineFileWriter.Output, rescan: Rescan?, writtenDate: Date?,
                            at url: URL) {
        guard let file = try? LineFile(cloneOf: url) else {
            // The old file stays mapped, with every change relative to it: save them all again. The disk now
            // holds what was written, not the mapped file, so nothing may mark the document clean until then.
            isDiskUnknown = true
            markEdited()
            return
        }
        let date = Self.modificationDate(of: url)
        var saved: LineList
        // The rows are found as the list written found them.
        let scanner = snapshot.lines.scanner
        let isAsWritten = file.data.count == output.size && Int(output.starts[0]) == file.bodyStart
            && (writtenDate == nil || date == nil || writtenDate == date)
        // The file as the writer listed it, when its rows may read otherwise.
        var written: LineList?
        if isAsWritten, !output.needsRescan {
            saved = LineList(file: file, starts: output.starts, endings: output.endings, spans: output.spans ?? [],
                             scanner: scanner)
        } else if isAsWritten, let rescan {
            saved = rescan.list(of: file, scanner: scanner)
            written = LineList(file: file, starts: output.starts, endings: output.endings, spans: output.spans ?? [],
                               scanner: scanner)
        } else {
            // Changed again since it was written, or in row mode written where rows may read otherwise without a scan
            // of its own (it couldn't map what it wrote): scan it.
            saved = LineList(file: file, scanner: scanner)
            saved.scanAll()
            if isAsWritten {
                written = LineList(file: file, starts: output.starts, endings: output.endings, spans: output.spans ?? [],
                                   scanner: scanner)
            }
        }
        let left: LineEdits
        let recordLines: [Int]
        var moved: LineMove?
        let rowsAlign = lineMoves == snapshot.lineMoves && lineEdits.hasSameRows(as: snapshot.lineEdits, over: snapshot.lines)
        if rowsAlign, let written, let regroup = RowRegroup(written: written, found: saved) {
            // Rows the save wrote read into other rows, such as two joined by a quote one of them now closes: every row
            // is matched by the byte it starts at. Changes made during the save stay on their rows, or keep their
            // group of rows as the user has it now, as one row of new text, which the next save writes.
            let expanded = expandedLinesSource?() ?? [:]
            let lineEdits = lineEdits
            let result = regroup.changesLeft(
                now: lineEdits, written: snapshot.lineEdits, over: snapshot.lines, writtenList: written, found: saved,
                writtenText: { snapshot.edits.text(ofLine: $0, in: snapshot.lines) },
                current: { expanded[$0] ?? lineEdits.text(ofLine: $0, in: snapshot.lines) })
            left = result.edits
            moved = result.move
            // The window checks every row again.
            recordLines = []
            if result.hasChanges { markEdited() }
        } else if rowsAlign, let aligned = lineEdits.left(afterWriting: snapshot.lineEdits, over: snapshot.lines, to: saved) {
            // Lines not changed since the snapshot are as the save wrote them, expanded records' lines included; a
            // line changed back to the old file's text during the save becomes a change again. The file written has
            // every line of the document; lines past the end are dropped only when another program changed it since
            // the write. Only while every line is where the save wrote it: nil otherwise.
            left = aligned
            recordLines = snapshot.expanded.keys.filter { $0 < left.count(in: saved) }.sorted()
        } else {
            // Lines were deleted, added or all replaced while the save wrote, so the document's lines no longer line up
            // with the file written: they keep reading the old file, which stays mapped, and are all saved again.
            left = lineEdits.absolute(in: snapshot.lines).relative(to: saved)
            // No line reads what the save wrote, expanded records' lines included: their records are still changed,
            // and the next save writes them, and names them then, on the lines they have moved to.
            recordLines = []
            // Defensive: the change that moved lines was counted as an edit, so one is already left to save, and the
            // completion's `scheduleSave()` saves it. This makes sure, whatever moved them.
            markEdited()
        }
        lines = saved
        lineEdits = left
        rowsMovedBySave = moved
        defer { rowsMovedBySave = nil }
        onLinesSaved?(recordLines)
    }

    /// While `onLinesSaved` runs, after a save whose file reads into other rows than the document had, where each row
    /// went (`RowRegroup.changesLeft`): whatever is kept by row moves with it, and undo kept from before can't be
    /// trusted. Nil otherwise.
    private(set) var rowsMovedBySave: LineMove?

    public override func data(ofType typeName: String) throws -> Data {
        if let lines = completeLines() {
            // Line mode saves through `write(to:ofType:)`; this is for anything else AppKit may want, such as a copy.
            // Duplicate gets this too, and opens it as an untitled document, which decodes the whole file as text.
            let temporary = FileManager.default.temporaryDirectory.appending(path: "plainview-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: temporary) }
            _ = try LineFileWriter.write(lines, edits: savedEdits(for: lines).edits, to: temporary)
            return try Data(contentsOf: temporary, options: .alwaysMapped)
        }
        let text = text
        // A copy (Save To) doesn't save the document: what it writes isn't what the document's file holds.
        if !LineSaveWriting.isCopy {
            counts.withLock { $0.written = $0.edits }
            writtenText = text
        }
        return try TextFile.encode(text, as: format)
    }

    /// Called by the window after every change to the text, including undo.
    func textDidChange() {
        contentVersion += 1
        markEdited()
        scheduleSave()
    }

    /// Saves after `saveDelay`, unless another change comes first.
    private func scheduleSave() {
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
        // Saving in line mode needs every line: wait for the window's scan rather than scan here.
        if lines?.isComplete == false {
            savesAfterScan.append(completion)
            return
        }
        autosave(withImplicitCancellability: false) { _ in completion?() }
    }

    public override func save(
        to url: URL, ofType typeName: String, for operation: NSDocument.SaveOperationType,
        completionHandler: @escaping ((any Error)?) -> Void
    ) {
        let draft = isPlainviewDraft ? fileURL : nil
        var snapshot: LineSnapshot?
        if let lines = completeLines() {
            var lineEdits = lineEdits
            var lineMoves = lineMoves
            let written = counts.withLock { $0.edits }
            writtenText = nil
            var (edits, expanded) = savedEdits(for: lines)
            if self.lineMoves != lineMoves {
                // Asking for the records moved lines, so they may be on lines other than those of the changes taken:
                // save the changes as they are now, without the records. The edit count stays the one before, which
                // the move went past, so a save follows and writes the records on the lines they are on then.
                lineEdits = self.lineEdits
                lineMoves = self.lineMoves
                (edits, expanded) = (lineEdits, [:])
            }
            let awaited = awaitedSettings.withLock { $0 }
            let taken = LineSnapshot(lines: lines, edits: edits, lineEdits: lineEdits, expanded: expanded, written: written,
                                     lineMoves: lineMoves, settings: separatorSettingsValue,
                                     awaitedVersion: awaited.isAwaiting ? awaited.version : nil)
            lineSaves.withLock { $0.append(LineSave(snapshot: taken, url: url, operation: operation)) }
            snapshot = taken
        }
        super.save(to: url, ofType: typeName, for: operation) { error in
            let finished = self.lineSaves.withLock { saves -> LineSave? in
                guard let snapshot, let index = saves.firstIndex(where: { $0.snapshot.id == snapshot.id }) else { return nil }
                return saves.remove(at: index)
            }
            if let error {
                if let problem = Self.problem(afterSaving: error) { self.problem = problem }
            } else if operation == .saveToOperation {
                // A copy: the document still holds its changes, and its file is as it was. In line mode, changes
                // undone while it was written may leave nothing to save.
                if snapshot != nil { self.linesMayMatchDisk() }
            } else {
                if let snapshot, let lines = self.lines,
                   lines.file.id != snapshot.lines.file.id || !lines.scansAlike(snapshot.lines) {
                    // Another save replaced the mapped file after this one started, such as an autosave under way when
                    // a Save As began, or undo put back another list (`restoreLines(_:edits:)`): the changes left are
                    // relative to that list, not this one. Save them again here.
                    self.markEdited()
                    self.saveNow()
                } else {
                    // Saved first, so the window sees the saved state when the problem changes.
                    let written = snapshot?.written
                    self.counts.withLock { $0.saved = written ?? $0.written }
                    self.isDiskUnknown = false
                    // A save in line mode may end after the document left line mode, as on a Save As to a type without
                    // records. Leaving needs every change saved, so the text it decoded, now `diskText`, is what was written.
                    if snapshot == nil || self.isLineMode { self.diskText = self.writtenText }
                    if let snapshot, let output = finished?.output, self.isLineMode {
                        self.linesSaved(snapshot, output: output, rescan: finished?.rescan,
                                        writtenDate: finished?.writtenDate, at: url)
                        // Changes made during the save may have been undone since.
                        self.linesMayMatchDisk()
                    }
                    // Changes left after a save in line mode get a save of their own, whatever became of the one they
                    // asked for while this one was writing.
                    if snapshot != nil, self.hasUnautosavedChanges { self.scheduleSave() }
                }
                // A notice stays until it is dismissed. Set even when it was already nil, so the window hears of the save,
                // which it also hears of with a notice showing, so a change waiting for the save, such as leaving the
                // record list, still happens.
                if case .notice = self.problem { self.onStateChange?() } else { self.problem = nil }
                // The text now lives where the user chose, so the draft is no longer needed.
                if operation == .saveAsOperation, let draft, draft != url { try? FileManager.default.removeItem(at: draft) }
            }
            completionHandler(error)
            // After AppKit's own count for the save, which may still count changes made while it was written.
            if error == nil { self.showSavedState() }
            if !self.isWritingLines, !self.afterSaves.isEmpty {
                let waiting = self.afterSaves
                self.afterSaves = []
                for work in waiting { work() }
            }
        }
    }

    /// What a save that failed with `error` leaves to tell the user: nothing when it was cancelled, such as by AppKit
    /// cancelling an autosave for the user's typing, or by the user.
    static func problem(afterSaving error: any Error) -> Problem? {
        if let error = error as? CocoaError, error.code == .userCancelled { return nil }
        return .saveFailed(error.localizedDescription)
    }

    func retrySave() {
        diskText = nil
        isDiskUnknown = true
        markEdited()
        saveNow()
    }

    public func convertToUTF8() {
        // The bytes saved change, though the text doesn't. (Never in line mode, whose files are UTF-8 already.)
        contentVersion += 1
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
            isRevertingForDiskChange = true
            defer { isRevertingForDiskChange = false }
            do { try revert(toContentsOf: url, ofType: fileType ?? "public.data") }
            catch { problem = .changedOnDisk }
        }
    }

    public func keepMine() {
        fileModificationDate = diskDate
        problem = nil
        diskText = nil
        isDiskUnknown = true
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
        // No scan will come now. AppKit saved before closing, if needed.
        let waiting = savesAfterScan
        savesAfterScan = []
        for completion in waiting { completion?() }
        let emptyDraft = isPlainviewDraft && isEmpty ? fileURL : nil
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

/// What the save being written on this thread is, from `writeSafely(to:ofType:for:)` to `write(to:ofType:)` and
/// `data(ofType:)`, which AppKit calls from it.
private enum LineSaveWriting {
    @TaskLocal static var snapshot: Document.LineSnapshot?
    /// Whether the write on this thread is a copy (Save To), which leaves the document's own state as it is.
    @TaskLocal static var isCopy = false
}
