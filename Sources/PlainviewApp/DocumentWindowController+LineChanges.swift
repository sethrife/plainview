import AppKit
import PlainviewEditor
import PlainviewKit

extension DocumentWindowController {
    // MARK: Deleting and adding lines in the list

    /// Whether the list's lines can be deleted, added or all replaced: once its scan has found every line, and while
    /// no Format or command is running on it.
    func canChangeLines(in list: RecordListView) -> Bool {
        !isClosed && !list.isReadOnly && list.lines.isComplete && source.lines?.isComplete == true
            && list.lines.file.id == source.lines?.file.id && lineWork == nil
    }

    /// An expanded record taken off a line that went, to bring back when the change is undone: as it was, or when ten
    /// records are open, as what it would be saved as, in its line.
    struct RemovedRecord {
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
    func changeLines(_ move: LineMove, actionName: String, restoring: [RemovedRecord] = [],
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
            if let saved = record.saved { after.set(line: record.line, to: saved, mayHoldLineBreaks: lines.scanner != nil) }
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
    typealias LineChangeNotice = @MainActor (DocumentWindowController) -> Notice?

    /// A notice to show after an undo: known at once, or worked out in the background from what was read before it,
    /// such as by comparing every line, and nil for none.
    enum Notice {
        case now(String)
        /// Worked out on a thread of its own, which stops once `isCancelled` says so.
        case later(@Sendable (_ isCancelled: @escaping @Sendable () -> Bool) -> String?)
    }

    /// Shows a notice after an undo. One worked out in the background shows once it is, unless the window has closed or
    /// the document changed since.
    func show(_ notice: Notice) {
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
        // The file lines of the rows before and after, for the problems' messages in row mode.
        let before = list.fileLines
        source.setLineEdits(edits)
        list.move(move, edits: source.lineEdits)
        moveProblems(move, from: before, to: list.fileLines)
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
                showLineEdits(in: list)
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
    /// everything is checked again; until it reports, the problems moved stay. In row mode their messages name the
    /// file lines their rows start on after the move, from the file lines `before` and `after` it.
    private func moveProblems(_ move: LineMove, from before: FileLineIndex, to after: FileLineIndex) {
        guard surface is RecordListView, let lines = source.lines else { return }
        let allKept = status.totalProblems == lineProblems.count
        let moved = move.move(lineProblems, from: before, to: after)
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
        // A row to type in: empty for JSONL, CSV's separators between a field for each label.
        let empty = list.expander?.emptyRecord(context: addedRecordContext(in: list)) ?? ""
        let added = changeLines(LineMove(inserted: [line..<line + 1]), actionName: "Add Record") { edits in
            var edits = edits
            edits.insert([empty], at: line, mayHoldLineBreaks: list.lines.scanner != nil)
            return edits
        }
        // Only the line added expands, never the one that was there.
        guard added, changingRecords({ list.expand(line: line) }) else { return }
        list.select(line: line)
        if let record = list.expandedRecord(ofLine: line) { window?.makeFirstResponder(record.editor.textView) }
    }
}

extension DocumentWindowController {
    /// The context an added row is made with (`RecordExpander.emptyRecord(context:)`): the header's, or without a
    /// header row, such as CSV's with First Row Is Header off, labels "1", "2"… as many as the first row has fields,
    /// so the row has as many.
    func addedRecordContext(in list: RecordListView) -> RecordContext {
        guard listHeader.labels == nil, list.lineCount > 0, let choice = typeBundle?.separatorChoice,
              !choice.firstRowIsHeader else { return listHeader }
        // The first row's fields, read as a header would be.
        let header = choice.configured(separator: choice.separator, firstRowIsHeader: true).recordExpander?
            .context(forHeader: list.edits.text(ofLine: 0, in: list.lines))
        guard let count = header?.labels?.count, count > 0 else { return listHeader }
        return RecordContext(labels: (1...count).map(String.init))
    }
}

/// The lines an undo step keeps to put back, held apart so that an old step can let go of them, and of the file they
/// keep mapped, before the undo manager drops the step.
final class TakenLines {
    private(set) var taken: [LineEdits.Taken]?
    let keepsFile: Bool

    init(_ taken: [LineEdits.Taken]) {
        self.taken = taken
        keepsFile = taken.contains { $0.keepsFile }
    }

    func release() { taken = nil }
}

struct WeakTakenLines {
    weak var value: TakenLines?
}
