import AppKit

/// Opens any file as a `Document` and manages drafts.
public final class DocumentController: NSDocumentController {
    public let drafts: DraftStore
    private var lastDeleted: URL?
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
        if draft.text.isEmpty { draft.close() }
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

    public func delete(_ document: Document, completion: (() -> Void)? = nil) {
        guard document.isPlainviewDraft, let url = document.fileURL else { return }
        // Save first, so the Trash holds the latest text.
        document.saveNow { [self] in
            document.close()
            if FileManager.default.fileExists(atPath: url.path) {
                do { lastDeleted = try drafts.trash(url) } catch { presentError(error) }
            }
            completion?()
        }
    }

    public var canRestoreDraft: Bool { lastDeleted.map { FileManager.default.fileExists(atPath: $0.path) } ?? false }

    @discardableResult
    public func restoreDeletedDraft(display: Bool = true) throws -> Document? {
        guard let trashed = lastDeleted else { return nil }
        let document = try openDraft(drafts.restore(trashed), display: display)
        lastDeleted = nil
        return document
    }
}
