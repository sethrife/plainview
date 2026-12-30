import AppKit

/// Opens any file as a `Document` and manages drafts.
public final class DocumentController: NSDocumentController {
    public let drafts: DraftStore
    private var lastDeleted: (trashed: URL, name: String?)?
    /// The empty draft made because nothing else was open. Opening a file replaces it while it is still empty.
    private weak var launchDraft: Document?

    public init(drafts: DraftStore) {
        self.drafts = drafts
        super.init()
        // Upper limit while someone types without pausing; `Document` saves after each pause.
        autosavingDelay = 5
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not supported") }

    public override var defaultType: String? { "public.data" }
    public override var documentClassNames: [String] { [NSStringFromClass(Document.self)] }
    public override func documentClass(forType typeName: String) -> AnyClass? { Document.self }
    public override func typeForContents(of url: URL) throws -> String { "public.data" }

    public override func noteNewRecentDocumentURL(_ url: URL) {
        if !drafts.contains(url) { super.noteNewRecentDocumentURL(url) }
    }

    /// Opens new text in its own draft, such as the result of a conversion.
    @discardableResult
    func openDraft(text: String, type: String, display: Bool = true) throws -> Document {
        let url = try drafts.create()
        try Data(text.utf8).write(to: url)
        try drafts.setType(type, of: url)
        return try openDraft(url, display: display)
    }

    // MARK: Drafts

    @discardableResult
    public func openDraft(_ url: URL, display: Bool = true) throws -> Document {
        if let open = document(for: url) as? Document {
            if display { open.showWindows() }
            return open
        }
        let document = try Document(contentsOf: url, ofType: "public.data")
        addDocument(document)
        if display {
            document.makeWindowControllers()
            document.showWindows()
        }
        return document
    }

    /// Opens a file, then closes the launch draft if nothing was typed in it.
    public override func openDocument(withContentsOf url: URL, display displayDocument: Bool,
                                      completionHandler: @escaping (NSDocument?, Bool, (any Error)?) -> Void) {
        super.openDocument(withContentsOf: url, display: displayDocument) { [weak self] document, wasOpen, error in
            if let document { self?.replaceLaunchDraft(with: document) }
            completionHandler(document, wasOpen, error)
        }
    }

    /// Closes the launch draft once another document is open, unless it has text.
    func replaceLaunchDraft(with document: NSDocument) {
        guard let draft = launchDraft, draft !== document else { return }
        launchDraft = nil
        // Closing an empty draft also deletes its file.
        if draft.isEmpty { draft.close() }
    }

    /// Closes the only document open once it is saved, with a new draft in its place.
    func replaceOnlyDocument(_ document: Document) {
        document.canClose(withDelegate: self, shouldClose: #selector(document(_:mayClose:contextInfo:)), contextInfo: nil)
    }

    @objc private func document(_ document: NSDocument, mayClose: Bool, contextInfo: UnsafeMutableRawPointer?) {
        guard mayClose else { return }
        // Opened first, as a tab of the same window, so the window stays where it is.
        do { launchDraft = try openDraft(drafts.create()) } catch {
            presentError(error)
            return
        }
        document.close()
    }

    // What is open decides whether the only tab shows our X.
    public override func addDocument(_ document: NSDocument) {
        super.addDocument(document)
        updateCloseButtons()
    }

    public override func removeDocument(_ document: NSDocument) {
        super.removeDocument(document)
        updateCloseButtons()
    }

    private func updateCloseButtons() {
        for case let window as DocumentWindowController in documents.flatMap(\.windowControllers) { window.updateCloseButton() }
    }

    public override func newDocument(_ sender: Any?) {
        do { try openDraft(drafts.create()) } catch { presentError(error) }
    }

    /// Opens every draft, or a new one if there are none.
    public func openDraftsAtLaunch(display: Bool = true) {
        for url in drafts.all() where document(for: url) == nil && isEmpty(url) {
            try? FileManager.default.removeItem(at: url)
        }
        for url in drafts.all() { _ = try? openDraft(url, display: display) }
        if documents.isEmpty, let url = try? drafts.create() { launchDraft = try? openDraft(url, display: display) }
    }

    private func isEmpty(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) == 0
    }

    /// Moves a draft to the Trash. When nothing else is open in a window, a new draft takes its place.
    public func delete(_ document: Document, completion: (() -> Void)? = nil) {
        guard document.isPlainviewDraft, let url = document.fileURL else { return }
        // Save first, so the Trash holds the latest text.
        document.saveNow { [self] in
            if document.windowControllers.first?.window?.isVisible == true, documents.allSatisfy({ $0 === document }) {
                do { launchDraft = try openDraft(drafts.create()) } catch { presentError(error) }
            }
            document.close()
            if FileManager.default.fileExists(atPath: url.path) {
                let name = drafts.customName(of: url)
                do { lastDeleted = try drafts.trash(url).map { ($0, name) } } catch { presentError(error) }
            }
            completion?()
        }
    }

    public var canRestoreDraft: Bool { lastDeleted.map { FileManager.default.fileExists(atPath: $0.trashed.path) } ?? false }

    @discardableResult
    public func restoreDeletedDraft(display: Bool = true) throws -> Document? {
        guard let (trashed, name) = lastDeleted else { return nil }
        let url = try drafts.restore(trashed)
        if let name { try? drafts.setCustomName(name, of: url) }
        let document = try openDraft(url, display: display)
        lastDeleted = nil
        replaceLaunchDraft(with: document)
        return document
    }
}
