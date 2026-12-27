import AppKit
import PlainviewEditor
import PlainviewKit
import Synchronization

extension DocumentWindowController {
    // MARK: Format and commands in the list

    #if DEBUG
    var isFormattingForTesting: Bool { lineWork != nil }

    /// Changes every line as Format would, with `change`, which a test may hold up.
    func changeEveryLineForTesting(actionName: String, _ change: @escaping @Sendable (String) throws -> String) async {
        await changeEveryLine(actionName: actionName, change: change)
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
    ///
    /// Lines `isBlank` says are blank are left out (`LineTransform`). In row mode the new file's rows are found as
    /// `scanner`, or the document's scanner, reads them: from what was written, or by scanning it again where that
    /// may not be what a scan finds (`LineFileWriter.Output.needsRescan`). `apply`, when given, applies the new lines
    /// instead of the undo step that reads them as changes, such as for Convert Separator, whose new rows are found
    /// with another scanner and can't be changes to the old ones.
    func changeEveryLine(actionName: String, isBlank: @escaping @Sendable (String) -> Bool = LineChecker.isBlank,
                         scanner newScanner: (any RowScanner)? = nil, apply: ((_ new: LineList) -> Void)? = nil,
                         change: @escaping @Sendable (String) throws -> String) async {
        guard let list = surface as? RecordListView, canChangeLines(in: list), let lines = source.lines else { return }
        if let problem = firstRecordProblem(in: list) {
            showRecordProblem(problem)
            return
        }
        let before = source.lineEdits
        var edits = before
        for (line, saved) in list.expandedSavedLines() {
            edits.set(line: line, to: saved, mayHoldLineBreaks: lines.scanner != nil)
        }
        let document = LineDocument(lines: lines, edits: edits)
        let scanner = newScanner ?? lines.scanner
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
                    }, isCancelled: isCancelled, isBlank: isBlank, change: change)
                    // Mapped from a clone, which is deleted, as `url` is, so the lines live only as long as they are read.
                    let file = try LineFile(cloneOf: url)
                    guard file.data.count == output.size, Int(output.starts[0]) == file.bodyStart,
                          let digest = output.digest else {
                        throw CocoaError(.fileReadCorruptFile, userInfo: [NSFilePathErrorKey: url.path])
                    }
                    guard !output.needsRescan else {
                        var scanned = LineList(file: file, scanner: scanner)
                        scanned.scanAll()
                        return (scanned, digest)
                    }
                    return (LineList(file: file, starts: output.starts, endings: output.endings, spans: output.spans ?? [],
                                     scanner: scanner), digest)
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
        case .success(let (new, _)) where apply != nil:
            apply?(new)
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
    func endLineWork() {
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
    func firstRecordProblem(in list: RecordListView) -> Diagnostic? {
        guard let expander = list.expander else { return nil }
        for line in list.expandedLines {
            guard let record = list.expandedRecord(ofLine: line), record.isChanged,
                  !RecordListView.isEmptyRecord(record.text) else { continue }
            // Named with the file line its row starts on: the row itself without a scanner.
            let number = list.fileLine(ofLine: line) + 1
            do {
                _ = try expander.collapse(record.text, context: record.context)
            } catch let problem as Diagnostic {
                return Diagnostic(range: problem.range, severity: problem.severity, message: "Line \(number): \(problem.message)")
            } catch {
                return Diagnostic(range: NSRange(location: 0, length: (record.text as NSString).length),
                                  message: "Line \(number): \(error.localizedDescription)")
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

    /// `notice` if the document doesn't read as `expected` does: an expanded record is changed, known at once, or its
    /// rows read otherwise, which reads both in the background, scanning first a list not yet scanned to the end. For
    /// undo that puts back a whole list, such as a change of separator's, to say it takes out changes made since.
    /// Rows are compared one by one: `expected` must find rows as the document does, with the same scanner.
    func notice(ifNotReading expected: LineDocument, _ notice: String) -> Notice? {
        guard let list = surface as? RecordListView, let lines = source.lines else { return nil }
        if !list.expandedSavedLines().isEmpty { return .now(notice) }
        let document = LineDocument(lines: lines, edits: source.lineEdits)
        if document.lines == expected.lines, document.edits == expected.edits { return nil }
        return .later { isCancelled in
            /// The document, its lines scanned to the end if they weren't: only changes that add or delete rows need
            /// that, and none was made before the scan ended.
            func complete(_ document: LineDocument) -> LineDocument {
                guard !document.lines.isComplete else { return document }
                var lines = document.lines
                lines.scanAll()
                return LineDocument(lines: lines, edits: document.edits)
            }
            guard let now = complete(document).digest(isCancelled: isCancelled),
                  let then = complete(expected).digest(isCancelled: isCancelled) else { return nil }
            return now == then ? nil : notice
        }
    }

    /// The one-based line a problem from the list names ("Line 4: …").
    static func lineNumber(in message: String) -> Int? {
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
            if let change = command.lineChange { await changeEveryLine(actionName: command.title, change: change) }
            return
        }
        await transform(actionName: command.title, selectionOnly: command.scope == .selection, command.run)
    }

    /// Runs `work` in the background, then applies the result as one undo step. True when the text holds the result
    /// afterwards, whether it was replaced or already was the result; false when nothing was applied.
    /// An invalid document stays as it is, and the problem is shown instead. A result is dropped when the text changed
    /// meanwhile, or when `isCurrent` says what it was worked out for no longer holds.
    @discardableResult
    func transform(
        actionName: String, selectionOnly: Bool = false, keepsCharacters: Bool = false,
        isCurrent: () -> Bool = { true },
        _ work: @escaping @Sendable (String, FormatOptions) throws -> BundleCommand.Result
    ) async -> Bool {
        // The record list's text can't be changed yet; its menus and buttons are off.
        guard !(surface is RecordListView) else { return false }
        let textView = surface.textView
        let file = expandedFileText
        if file != nil, let problem = recordEditor?.firstProblem {
            NSSound.beep()
            show([problem])
            go(to: problem)
            return false
        }
        let all = NSRange(location: 0, length: textView.string.utf16.count)
        let selected = textView.selectedRange()
        let target = file == nil && selectionOnly && selected.length > 0 ? selected : all
        let text = file?.text ?? (textView.string as NSString).substring(with: target)
        let options = FormatOptions(tabWidth: settings.tabWidth)
        let count = editCount
        let result = await Task.detached(priority: .userInitiated) { Result { try work(text, options) } }.value
        guard count == editCount, isCurrent() else { return false } // The text changed meanwhile.

        switch result {
        case .success(.replace(let new)):
            let fileCaret = file?.fileOffset(ofEditorOffset: selected.location) ?? selected.location
            let caret = keepsCharacters ? Self.matchingCaret(fileCaret, in: text, new) : fileCaret
            if file != nil, let recordEditor {
                recordEditor.replaceAll(with: new, actionName: actionName)
                // Replacing forgets every record; a refused change keeps them.
                guard recordEditor.records.isEmpty else { return false }
            } else {
                if new == text { return true }
                guard textView.shouldChangeText(in: target, replacementString: new) else { return false }
                textView.textStorage?.replaceCharacters(in: target, with: new)
                textView.didChangeText()
                textView.undoManager?.setActionName(actionName)
            }
            textView.setSelectedRange(NSRange(location: min(caret, textView.string.utf16.count), length: 0))
            textView.scrollRangeToVisible(textView.selectedRange())
            return true
        case .success(.newDraft(let new, let bundleID, let notice)):
            guard let controller = NSDocumentController.shared as? DocumentController else { return false }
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
        return false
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
}

/// Set once, from any thread, as when a task is cancelled, and read from another.
private final class CancelFlag: Sendable {
    private let flag = Mutex(false)
    var isSet: Bool { flag.withLock { $0 } }
    func set() { flag.withLock { $0 = true } }
}
