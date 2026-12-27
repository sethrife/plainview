import AppKit
import PlainviewEditor
import PlainviewKit

extension DocumentWindowController {
    /// The separator choice of the type in use: in the editor, or in the record list for a large file.
    var separatorChoice: (any SeparatorChoice)? { (surface is RecordListView ? typeBundle : bundle)?.separatorChoice }

    @objc func chooseSeparator(_ sender: Any?) {
        guard let value = (sender as? NSMenuItem)?.representedObject as? String, let separator = value.first else { return }
        setSeparator(separator)
    }

    @objc func chooseOtherSeparator(_ sender: Any?) {
        guard let window, window.attachedSheet == nil, separatorChoice != nil else { return }
        SeparatorSheet(title: "Other Separator", button: "Use").begin(for: window) { [weak self] in self?.setSeparator($0) }
    }

    @objc func toggleFirstRowIsHeader(_ sender: Any?) {
        guard let choice = separatorChoice else { return }
        if let list = surface as? RecordListView {
            changeListHeader(in: list) { $0.setFirstRowIsHeader(!choice.firstRowIsHeader) }
            return
        }
        changeSeparatorSettings(actionName: "First Row Is Header") { $0.setFirstRowIsHeader(!choice.firstRowIsHeader) }
    }

    @objc func convertSeparator(_ sender: Any?) {
        guard let window, window.attachedSheet == nil, separatorChoice != nil else { return }
        SeparatorSheet(title: "Convert Separator To", button: "Convert", offersChoices: true,
                       current: separatorChoice?.separator).begin(for: window) { [weak self] separator in
            Task { await self?.convertSeparator(to: separator) }
        }
    }

    /// Reads fields split by `separator`, after collapsing expanded rows, which were laid out with the old one.
    /// One undo step, with the collapsing. In the record list, rows are found again with it (`changeListSeparator`).
    func setSeparator(_ separator: Character) {
        guard let choice = separatorChoice, separator != choice.separator else { return }
        if let list = surface as? RecordListView {
            changeListSeparator(in: list, actionName: "Change Separator") { $0.setSeparator(separator) }
            return
        }
        changeSeparatorSettings(actionName: "Change Separator") { $0.setSeparator(separator) }
    }

    /// Rewrites every row with `separator`, then reads fields split by it, as one undo step that also puts the old
    /// separator back. Nothing changes if the separator changed while the rows were being rewritten. In the record
    /// list it runs in the background, as Format does (`convertListSeparator`).
    func convertSeparator(to separator: Character) async {
        guard let choice = separatorChoice, separator != choice.separator else { return }
        if let list = surface as? RecordListView {
            await convertListSeparator(in: list, from: choice, to: separator)
            return
        }
        let before = source.separatorSettingsValue
        guard await transform(actionName: "Convert Separator", isCurrent: { [weak self] in
            self?.separatorChoice?.separator == choice.separator
        }, { text, _ in
            .replace(try choice.converting(text, to: separator))
        }) else { return }
        source.setSeparator(separator)
        registerSeparatorUndo(restoring: before, actionName: "Convert Separator")
    }

    /// Collapses every expanded row, then changes the settings, as one undo step. Nothing changes when a row is invalid:
    /// its problem is shown and selected, as for Format.
    private func changeSeparatorSettings(actionName: String, _ change: (Document) -> Void) {
        if let problem = recordEditor?.firstProblem {
            NSSound.beep()
            show([problem])
            go(to: problem)
            return
        }
        guard recordEditor?.collapseAll() != false else { return }
        let before = source.separatorSettingsValue
        change(source)
        registerSeparatorUndo(restoring: before, actionName: actionName)
    }

    /// Registers undo that puts back `settings`, and redo that puts back the settings as they are now.
    private func registerSeparatorUndo(restoring settings: Document.SeparatorSettings, actionName: String) {
        let undo = surface is RecordListView ? source.undoManager : surface.textView.undoManager
        let current = source.separatorSettingsValue
        undo?.registerUndo(withTarget: self) { controller in
            MainActor.assumeIsolated {
                controller.source.restoreSeparatorSettings(settings)
                controller.registerSeparatorUndo(restoring: current, actionName: actionName)
            }
        }
        undo?.setActionName(actionName)
    }

    // MARK: In the record list

    /// The list as one undo step of a change of separator puts it back: the settings, and the document's lines with
    /// their changes, as the separator then found its rows.
    struct ListState {
        let settings: Document.SeparatorSettings
        let lines: LineList
        let edits: LineEdits
    }

    /// The list's settings, lines and changes now, with what changed expanded records would be saved as.
    private func listState(in list: RecordListView) -> ListState? {
        guard let lines = source.lines else { return nil }
        var edits = source.lineEdits
        for (line, saved) in list.expandedSavedLines() where line < edits.count(in: lines) {
            edits.set(line: line, to: saved, mayHoldLineBreaks: lines.scanner != nil)
        }
        return ListState(settings: source.separatorSettingsValue, lines: lines, edits: edits)
    }

    /// After the type or its settings changed with the list showing: the list reads them (`configureList(_:)`), every
    /// row is checked again when the header's context changed, and when the rows the type's scanner finds aren't
    /// those the document holds, such as after choosing TSV for a CSV file, the rows are found again
    /// (`rescanList(_:)`).
    func applyType(to list: RecordListView) {
        let header = listHeader
        configureList(list)
        if !source.linesMatchScanner {
            rescanList(list)
        } else if listHeader != header, let lines = source.lines, lines.isComplete, list.lines.isComplete {
            checkLines(lines)
        }
    }

    /// Finds the file's rows again with the scanner the type and settings give now, once its changes are saved: rows
    /// of the old list can't go into the new one. Expanded records go: they were saved, and laid out with the old
    /// settings. A save that doesn't work leaves the rows as they were until a later one works (`stateChanged()`).
    func rescanList(_ list: RecordListView) {
        guard source.bundle?.canUseRecordList == true, !source.linesMatchScanner, surface === list else { return }
        // Work on every row reads the old rows; its result would be dropped anyway.
        endLineWork()
        if source.hasUnautosavedChanges || !source.lineEdits.isEmpty {
            guard !isSavingToRescan else { return }
            isSavingToRescan = true
            source.saveNow { [weak self] in
                guard let self, !isClosed else { return }
                isSavingToRescan = false
                if !source.hasUnautosavedChanges, source.lineEdits.isEmpty { rescanList(list) }
            }
            return
        }
        for line in list.expandedLines { list.removeRecord(ofLine: line) }
        guard source.rescanLines() else { return }
        showDocumentLines(in: list)
    }

    /// Clears the list's undo, whose steps name rows that are now other rows, with a notice, unless there was none.
    func clearListUndo(notice: String) {
        guard let undo = source.undoManager, undo.canUndo || undo.canRedo else { return }
        undo.removeAllActions()
        show(notice: notice)
    }

    /// Shows the document's lines in place of the list's, read another way, such as rows found with another separator:
    /// the problems go, and every row is checked again once the list has them all.
    func showDocumentLines(in list: RecordListView) {
        guard let lines = source.lines else { return }
        for line in list.expandedLines { list.removeRecord(ofLine: line) }
        list.replaceLines(lines, edits: source.lineEdits)
        checkEveryRow(in: list)
    }

    /// Drops every problem and checks every row again, once the list has them all, as after its rows were found again.
    func checkEveryRow(in list: RecordListView) {
        guard let lines = source.lines else { return }
        validation?.cancel()
        validation = nil
        lineProblems = []
        recheckedLines = []
        status.diagnostics = nil
        status.totalProblems = nil
        status.isChecking = true
        list.problems = [:]
        listHeader = header(of: list)
        // A list still to scan is checked once scanned (`onScanned`).
        if lines.isComplete { checkLines(lines) }
    }

    /// Changes the separator of a large file, whose rows depend on it: unsaved changes are saved first, then the rows
    /// are found again with the new separator, as one undo step that puts back the old separator with the rows and
    /// changes it found (`registerListUndo`). Nothing changes while an expanded record that was changed is invalid: its
    /// problem shows, as for Format.
    private func changeListSeparator(in list: RecordListView, actionName: String,
                                     _ change: @escaping (Document) -> Void) {
        guard canChangeLines(in: list), !isSavingToRescan else {
            NSSound.beep()
            return
        }
        if let problem = firstRecordProblem(in: list) {
            showRecordProblem(problem)
            return
        }
        if source.hasUnautosavedChanges || !source.lineEdits.isEmpty {
            isSavingToRescan = true
            source.saveNow { [weak self] in
                guard let self, !isClosed else { return }
                isSavingToRescan = false
                // A save that didn't work shows its problem, and the separator stays.
                guard surface === list, !source.hasUnautosavedChanges, source.lineEdits.isEmpty else { return }
                changeListSeparator(in: list, actionName: actionName, change)
            }
            return
        }
        for line in list.expandedLines { list.removeRecord(ofLine: line) }
        guard let before = listState(in: list) else { return }
        // Applying the settings finds the rows again (`applyType(to:)`).
        change(source)
        guard let after = listState(in: list) else { return }
        registerListUndo(restoring: before, expecting: LineDocument(lines: after.lines, edits: after.edits),
                         actionName: actionName)
    }

    /// Turns the header row on or off in the list: expanded rows collapse first, as one undo step with the change, and
    /// every row is checked again. Nothing changes while an expanded record is invalid.
    private func changeListHeader(in list: RecordListView, _ change: (Document) -> Void) {
        guard lineWork == nil else { return }
        if let problem = firstRecordProblem(in: list) {
            showRecordProblem(problem)
            return
        }
        let actionName = "First Row Is Header"
        let undo = source.undoManager
        undo?.beginUndoGrouping()
        if !list.expandedLines.isEmpty { collapseRecords(list.expandedLines, actionName: actionName) }
        guard list.expandedLines.isEmpty else {
            undo?.endUndoGrouping()
            return
        }
        let before = source.separatorSettingsValue
        change(source)
        registerSeparatorUndo(restoring: before, actionName: actionName)
        undo?.endUndoGrouping()
    }

    /// Rewrites every row of the list with `separator` in the background, as Format does, into a new file whose rows
    /// are found with the new separator; the document then reads that file, with the new separator, as one undo step
    /// that puts back the old file, its changes and the old separator (`registerListUndo`).
    private func convertListSeparator(in list: RecordListView, from choice: any SeparatorChoice,
                                      to separator: Character) async {
        guard let scanner = choice.configured(separator: separator, firstRowIsHeader: choice.firstRowIsHeader)
            .recordFinder?.rowScanner else { return }
        let actionName = "Convert Separator"
        // Blank rows stay, as in small files.
        await changeEveryLine(actionName: actionName, isBlank: { _ in false }, scanner: scanner, apply: { [weak self] new in
            guard let self, separatorChoice?.separator == choice.separator, let before = listState(in: list) else { return }
            // What expanded records would be saved as is in the new file.
            for line in list.expandedLines { list.removeRecord(ofLine: line) }
            source.restoreLines(new, edits: LineEdits())
            source.setSeparator(separator)
            showDocumentLines(in: list)
            registerListUndo(restoring: before, expecting: LineDocument(lines: new), actionName: actionName)
        }, change: { try choice.convertingRow($0, to: separator) })
    }

    /// Registers undo that puts back `previous`: its settings, then its lines and changes, which the list shows, as
    /// they are: rows found by one separator never mix with another's. Its redo puts back the list as it is then.
    /// Undo when the document doesn't read as `expected`, the document right after the change, as after changes not
    /// undone, such as typing collapsed into a line by undoing its expand, says it takes them out, as undoing Format
    /// does.
    private func registerListUndo(restoring previous: ListState, expecting expected: LineDocument, actionName: String) {
        source.undoManager?.registerUndo(withTarget: self) { controller in
            MainActor.assumeIsolated {
                controller.undoNoticeCheck?.cancel()
                controller.undoNoticeCheck = nil
                guard let list = controller.surface as? RecordListView, let now = controller.listState(in: list) else { return }
                let notice = controller.notice(ifNotReading: expected, "Undoing \(actionName) also removed changes made "
                                               + "after it. Choose Redo to bring them back.")
                for line in list.expandedLines { list.removeRecord(ofLine: line) }
                controller.source.restoreLines(previous.lines, edits: previous.edits)
                controller.source.restoreSeparatorSettings(previous.settings)
                controller.showDocumentLines(in: list)
                controller.registerListUndo(restoring: now, expecting: LineDocument(lines: previous.lines, edits: previous.edits),
                                            actionName: actionName)
                if let notice { controller.show(notice) }
            }
        }
        source.undoManager?.setActionName(actionName)
    }
}
