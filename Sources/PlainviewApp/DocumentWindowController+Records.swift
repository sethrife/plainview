import AppKit
import PlainviewEditor
import PlainviewKit

extension DocumentWindowController {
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
    func hasLine(_ line: Int, in list: RecordListView) -> Bool {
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
    func collapseRecords(_ lines: [Int], actionName: String) -> Bool {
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
        showLineEdits(in: list)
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
    func changingRecords(_ change: () -> Bool) -> Bool {
        isChangingRecords = true
        defer { isChangingRecords = false }
        return change()
    }

    /// A record was expanded, collapsed or restored, or its text changed. Only typing is an edit: expanding and
    /// collapsing an unchanged record leave the document as it was, and a collapse that changes the line is an edit
    /// through `lineChanged(_:to:)`. Typing that leaves every record to be saved as its line is no change to save,
    /// which is worked out once typing pauses, as it collapses every changed record.
    func recordsChanged() {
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
    func lineChanged(_ line: Int, to text: String) {
        source.replaceLine(line, with: text)
        if let list = surface as? RecordListView { showLineEdits(in: list) }
        recheck(lines: [line])
        if source.isPlainviewDraft { synchronizeWindowTitleWithDocumentName() }
    }

    /// Gives the list the document's changes, made in place: in row mode a row may now hold more or fewer line breaks,
    /// and the window's problems after it then name the file lines their rows start on now, as the list's own do.
    /// Set before the window's problems are checked again (`recheck(lines:)`), which the list would move once more.
    func showLineEdits(in list: RecordListView) {
        guard list.lines.scanner != nil, !lineProblems.isEmpty, list.edits != source.lineEdits else {
            list.edits = source.lineEdits
            return
        }
        let before = list.fileLines
        list.edits = source.lineEdits
        lineProblems = LineMove().move(lineProblems, from: before, to: list.fileLines).problems
        status.diagnostics = lineProblems.map(\.diagnostic)
    }

    /// A problem from expanding or collapsing a record in the list: held while collapsing several, otherwise shown
    /// on its line, or in its record when it is expanded.
    func showRecordProblem(_ problem: Diagnostic) {
        if heldProblems != nil {
            heldProblems?.append(problem)
            return
        }
        NSSound.beep()
        guard let list = surface as? RecordListView, let (number, _) = LineProblem.numberedLine(problem.message) else { return }
        // The message names a file line: the row holding it, in row mode, where rows can span lines.
        let line = list.line(containingFileLine: number - 1)
        list.select(line: line)
        guard let record = list.expandedRecord(ofLine: line) else {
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
}
