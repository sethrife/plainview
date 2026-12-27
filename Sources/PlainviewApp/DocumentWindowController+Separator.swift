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

    /// The list as one undo step of a change of separator or type puts it back: the type and settings, and the
    /// document's lines with their changes, as that type then found its rows.
    struct ListState {
        let choice: Document.TypeChoice
        /// The separator guessed from the file then, which the choice reads with when it chose none: guessed again, it
        /// would read whatever file is mapped by the time undo puts the rows back.
        let guess: Document.SeparatorGuess?
        /// The type the choice gave.
        let bundleID: String?
        let lines: LineList
        let edits: LineEdits
    }

    /// The list's type, settings, lines and changes now, with what changed expanded records would be saved as.
    private func listState(in list: RecordListView) -> ListState? {
        guard let lines = source.lines else { return nil }
        var edits = source.lineEdits
        for (line, saved) in list.expandedSavedLines() where line < edits.count(in: lines) {
            edits.set(line: line, to: saved, mayHoldLineBreaks: lines.scanner != nil)
        }
        return ListState(choice: source.typeChoice, guess: source.separatorGuess, bundleID: source.bundle?.info.id,
                         lines: lines, edits: edits)
    }

    /// After the type or its settings changed with the list showing: the list reads them (`configureList(_:)`), and
    /// every row is checked again when the header's context changed. When the rows the type's scanner finds aren't
    /// those the document holds, such as after choosing TSV for a CSV file, the rows are found again first
    /// (`rescanList(_:)`), and until then the list keeps the type it found them with. The user's choice of such a
    /// type is one undo step that puts back the old type with the rows it found (`mayChooseListType`).
    func applyType(to list: RecordListView) {
        guard source.linesMatchScanner else {
            guard let before = listStateBeforeType, source.isChoosingType else {
                rescanList(list)
                return
            }
            listStateBeforeType = nil
            isChangingListRows = true
            rescanList(list)
            isChangingListRows = false
            // Rows can't be found again while a save reads the old ones: those found later clear undo instead.
            guard let after = listState(in: list), after.lines != before.lines else { return }
            registerListUndo(restoring: before, expecting: LineDocument(lines: after.lines, edits: after.edits),
                             actionName: "Change File Type")
            return
        }
        let header = listHeader
        configureList(list)
        if listHeader != header, let lines = source.lines, lines.isComplete, list.lines.isComplete {
            checkLines(lines)
        }
    }

    /// Whether the user may choose a type giving `bundle` with the list showing. A type whose scanner finds rows
    /// otherwise, such as TSV for a CSV file, or CSV for JSONL, finds them again, which needs every change saved: rows
    /// of the old list can't go into the new one. Unsaved changes are saved first, then the type is chosen again;
    /// nothing changes while an expanded record that was changed is invalid, whose problem shows, as for Format.
    /// When it may, the list as it is now is kept for the change's undo step (`applyType(to:)`).
    func mayChooseListType(_ id: String, giving bundle: (any LanguageBundle)?, in list: RecordListView) -> Bool {
        // A type without records leaves the list (`leaveList()`); one that finds rows alike changes none.
        guard bundle?.canUseRecordList == true, let lines = source.lines,
              !lines.scansAlike(LineList(file: lines.file, scanner: bundle?.recordFinder?.rowScanner)) else { return true }
        guard !isSavingToRescan else {
            NSSound.beep()
            return false
        }
        if let problem = firstRecordProblem(in: list) {
            showRecordProblem(problem)
            return false
        }
        let attempt = rescanAttempt
        rescanAttempt = 0
        let saving = waitsForSave(in: list, attempt: attempt, notice: "The file type didn't change because the document "
                                  + "changed while it was saved. Choose the type again.") { [weak self] attempt in
            guard let self else { return }
            rescanAttempt = attempt
            defer { rescanAttempt = 0 }
            source.chooseType(id)
        }
        if saving { return false }
        // Work on every row reads the old rows; its result would be dropped anyway.
        endLineWork()
        for line in list.expandedLines { list.removeRecord(ofLine: line) }
        listStateBeforeType = listState(in: list)
        return true
    }

    /// How many saves a change that finds rows again waits for while the user keeps typing during them, before it
    /// gives up with a notice (`waitsForSave`).
    static let rescanAttempts = 3

    /// Before a change that finds the list's rows again: saves unsaved changes, or waits for a save under way, then
    /// runs `retry` with the next attempt, unless the save didn't work, whose problem shows. True when it saves or
    /// waits, so the change waits too. After `rescanAttempts` saves that each left changes typed meanwhile, `notice`
    /// says the change didn't happen, rather than wait for ever.
    private func waitsForSave(in list: RecordListView, attempt: Int, notice: String,
                              then retry: @escaping (_ attempt: Int) -> Void) -> Bool {
        let unsaved = source.hasUnautosavedChanges || !source.lineEdits.isEmpty
        guard unsaved || source.isWritingLines else { return false }
        guard attempt < Self.rescanAttempts else {
            show(notice: notice)
            return true
        }
        isSavingToRescan = true
        let resume = { [weak self] in
            guard let self, !isClosed else { return }
            isSavingToRescan = false
            // A save that didn't work shows its problem, and nothing changes.
            guard surface === list, source.problem == nil || source.problem.map(Self.isNotice) == true else { return }
            retry(attempt + 1)
        }
        if unsaved { source.saveNow(completion: resume) } else { source.afterLineSaves(resume) }
        return true
    }

    private static func isNotice(_ problem: Document.Problem) -> Bool {
        if case .notice = problem { true } else { false }
    }

    /// Finds the file's rows again with the scanner the type and settings give now, once its changes are saved: rows
    /// of the old list can't go into the new one. Expanded records go: they were saved, and laid out with the old
    /// settings. A save that doesn't work leaves the rows as they were until a later one works (`stateChanged()`).
    /// Only the user's own changes of separator and type are undo steps (`isChangingListRows`); rows found again
    /// otherwise, such as after the file's extension changed, clear undo, whose steps name rows of the old list.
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
        let isUsers = isChangingListRows
        for line in list.expandedLines { list.removeRecord(ofLine: line) }
        guard source.rescanLines() else { return }
        showDocumentLines(in: list)
        if !isUsers {
            clearListUndo(notice: "Undo isn't available because the file's rows were found again for its new type.")
        }
    }

    /// Clears the list's undo, whose steps name rows that are now other rows, with a notice, unless there was none.
    func clearListUndo(notice: String) {
        guard let undo = source.undoManager, undo.canUndo || undo.canRedo else { return }
        undo.removeAllActions()
        show(notice: notice)
    }

    /// Shows the document's lines in place of the list's, read another way, such as rows found with another separator,
    /// with the type they were found with: the problems go, and every row is checked again once the list has them all.
    func showDocumentLines(in list: RecordListView) {
        guard let lines = source.lines else { return }
        for line in list.expandedLines { list.removeRecord(ofLine: line) }
        configureList(list)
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
    /// problem shows, as for Format. Changes typed while the save writes are saved too before it changes, a few times
    /// at most (`waitsForSave`).
    private func changeListSeparator(in list: RecordListView, actionName: String, attempt: Int = 0,
                                     _ change: @escaping (Document) -> Void) {
        guard canChangeLines(in: list), !isSavingToRescan else {
            NSSound.beep()
            return
        }
        if let problem = firstRecordProblem(in: list) {
            showRecordProblem(problem)
            return
        }
        let notice = "The separator didn't change because the document changed while it was saved. Choose it again."
        if waitsForSave(in: list, attempt: attempt, notice: notice, then: { [weak self] attempt in
            self?.changeListSeparator(in: list, actionName: actionName, attempt: attempt, change)
        }) { return }
        for line in list.expandedLines { list.removeRecord(ofLine: line) }
        guard let before = listState(in: list) else { return }
        // Applying the settings finds the rows again (`applyType(to:)`).
        isChangingListRows = true
        change(source)
        isChangingListRows = false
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
    /// that puts back the old file, its changes and the old separator (`registerListUndo`). The new separator is kept
    /// on the file by the save that writes the new rows, not before.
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
            source.setSeparator(separator, writingAttribute: false)
            showDocumentLines(in: list)
            registerListUndo(restoring: before, expecting: LineDocument(lines: new), actionName: actionName)
        }, change: { try choice.convertingRow($0, to: separator) })
    }

    /// Registers undo that puts back `previous`: its lines and changes, which the list shows, as they are, then its
    /// type and settings, with the separator they were read with: rows found by one separator never mix with another's. Its redo puts back the list as it is
    /// then. Undo when the document doesn't read as `expected`, the document right after the change, as after changes
    /// not undone, such as typing collapsed into a line by undoing its expand, says it takes them out, as undoing Format
    /// does. Settings that come back with the lines of another file, such as Convert Separator's, are kept on the file
    /// by the save that writes those lines.
    private func registerListUndo(restoring previous: ListState, expecting expected: LineDocument, actionName: String) {
        source.undoManager?.registerUndo(withTarget: self) { controller in
            MainActor.assumeIsolated {
                controller.undoNoticeCheck?.cancel()
                controller.undoNoticeCheck = nil
                guard let list = controller.surface as? RecordListView, let now = controller.listState(in: list) else { return }
                let notice = controller.notice(ifNotReading: expected, "Undoing \(actionName) also removed changes made "
                                               + "after it. Choose Redo to bring them back.")
                for line in list.expandedLines { list.removeRecord(ofLine: line) }
                let sameFile = previous.lines.file.id == controller.source.lines?.file.id
                controller.source.restoreLines(previous.lines, edits: previous.edits)
                controller.source.restoreSeparatorGuess(previous.guess)
                controller.source.restoreTypeChoice(previous.choice, bundleID: previous.bundleID, writingAttribute: sameFile)
                controller.showDocumentLines(in: list)
                controller.registerListUndo(restoring: now, expecting: LineDocument(lines: previous.lines, edits: previous.edits),
                                            actionName: actionName)
                if let notice { controller.show(notice) }
            }
        }
        source.undoManager?.setActionName(actionName)
    }
}
