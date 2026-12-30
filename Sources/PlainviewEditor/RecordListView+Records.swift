import AppKit
import PlainviewKit

/// Expanded records in the list. Each is an `ExpandedRecordView` laid over its line's row and the filler rows after it
/// (`rows`), so every row keeps one height. The views lie in the scroll view's clip view, above the table, and scroll
/// with its rows. Expanding and collapsing follow the editor's rules (`RecordEditor`), with its messages.
extension RecordListView {
    public static let limitNotice = RecordEditor.limitNotice

    // MARK: Expanding and collapsing

    /// Expands a line into an editor for its indented record, over filler rows, and selects the line, with the
    /// line's context (`recordContext`). A blank line (`RecordExpander.isBlankRow(_:)`) expands as an empty record.
    /// False, with nothing changed, for a line already expanded, when ten are (with `onNotice`), or when the line isn't
    /// valid (with `onProblem`, named "Line N: …" with the file line the problem is on, its range in the line).
    @discardableResult
    public func expand(line: Int) -> Bool {
        guard !isClosed, let expander, line >= 0, line < lineCount, records[line] == nil else { return false }
        let original = edits.text(ofLine: line, in: lines)
        let context = context(ofLine: line, original: original)
        if expander.isBlankRow(original) {
            guard !rows.isFull else { onNotice?(Self.limitNotice); return false }
            add(line: line, original: original, text: "", isChanged: false, context: context)
            return true
        }
        guard !rows.isFull else {
            onNotice?(Self.limitNotice)
            return false
        }
        let text: String
        do {
            text = try expander.expand(original, context: context, options: options())
        } catch {
            onProblem?(named(error, line: line, in: original, isRow: true))
            return false
        }
        add(line: line, original: original, text: text, isChanged: false, context: context)
        return true
    }

    /// The context a line's record expands with: `recordContext`'s, with the line's text and the file's line break.
    func context(ofLine line: Int, original: String) -> RecordContext {
        var context = recordContext?(line) ?? .none
        context.original = original
        context.lineBreak = String(decoding: lines.defaultEnding, as: UTF8.self)
        return context
    }

    /// Collapses a record. An unchanged one gives back its original line; a changed one, the expander's collapsed
    /// text, or "" when it was left empty (`isEmptyRecord(_:)`), and `onLineChange` when that differs from the
    /// original. False, leaving it expanded, when the record is invalid (with `onProblem`, named "Line N: …", its range
    /// in the record's text), or when the line isn't expanded.
    @discardableResult
    public func collapse(line: Int) -> Bool {
        guard !isClosed, let record = records[line] else { return false }
        let text: String
        if !record.isChanged {
            text = record.original
        } else if let line = record.openedLineForText {
            text = line
        } else if Self.isEmptyRecord(record.text) {
            text = ""
        } else if let expander {
            do {
                text = try expander.collapse(record.text, context: record.context)
            } catch {
                onProblem?(named(error, line: line, in: record.text, isRow: false))
                return false
            }
        } else {
            text = ExpandedRecords.joined(record.text)
        }
        dropRecord(ofLine: line)
        // Against the line as it is now rather than the record's original, so no change is ever skipped, should the
        // line have changed while the record was expanded.
        if text != edits.text(ofLine: line, in: lines) { onLineChange?(line, text) }
        onRecordsChange?()
        return true
    }

    /// Expands a line with exactly this text and state, without the expander, as undoing a collapse does, with the
    /// line's context now (`recordContext`) and `original`. False when it can't (`canRestore(line:)`).
    @discardableResult
    public func restore(line: Int, original: String, text: String, isChanged: Bool) -> Bool {
        guard canRestore(line: line) else { return false }
        add(line: line, original: original, text: text, isChanged: isChanged,
            context: context(ofLine: line, original: original))
        return true
    }

    /// Whether `restore(line:original:text:isChanged:)` would expand the line: it isn't expanded already or gone,
    /// and fewer than ten are.
    public func canRestore(line: Int) -> Bool {
        !isClosed && line >= 0 && line < lineCount && records[line] == nil && !rows.isFull
    }

    public func expandedRecord(ofLine line: Int) -> ExpandedRecordView? { records[line] }

    /// The expanded lines, in order.
    public var expandedLines: [Int] { rows.expansions.map(\.line) }

    /// The lines that changed records would be saved as, by line (`ExpandedRecords.savedLine`): collapsed, or joined
    /// when invalid. A record whose saved line is its original, as after typing back what was there, isn't included.
    public func expandedSavedLines() -> [Int: String] {
        var saved: [Int: String] = [:]
        for record in records.values where record.isChanged {
            let line = savedLine(of: record)
            if line != record.original { saved[record.line] = line }
        }
        return saved
    }

    /// Whether a record's text holds nothing but whitespace, line breaks included: an empty record, which collapses to
    /// a blank line ("") and has no problem.
    public nonisolated static func isEmptyRecord(_ text: String) -> Bool {
        text.utf8.allSatisfy { $0 == 0x20 || $0 == 0x09 || $0 == 0x0D || $0 == 0x0A }
    }

    // MARK: Lines deleted and added

    /// Lines were removed and added (`move`), and `edits` is the document now. Records of removed lines must be removed
    /// first (`removeRecord(ofLine:)`), keeping what was typed in them where undo wants it; any left are dropped here.
    /// Moves the expanded records, the problems, the highlight, the matches, the selection and a line waiting for the
    /// scan with their lines, shows every row again and finds the last search again. It doesn't call `onRecordsChange`:
    /// the caller changed the document, and says so itself.
    public func move(_ move: LineMove, edits: LineEdits) {
        guard !isClosed else { return }
        // Read while the table's rows are those of `rows`.
        let selected = Self.lines(selectedLines, movedBy: move)
        // Choosing rows drops a line waiting for the scan: it is put back, moved, after the selection below. A file
        // line waiting stays as it is: it is found in the document as it is when scanning reaches it.
        let waitingFileLine = pendingLineIsFileLine
        let waiting = waitingFileLine ? pendingLine : pendingLine.flatMap(move.line(for:))
        let header = headerSource(edits: self.edits, lines: lines)
        let before = fileLines
        let after = FileLineIndex(LineDocument(lines: lines, edits: edits))
        for line in records.keys where move.line(for: line) == nil {
            assert(records[line].map { !$0.isChanged || savedLine(of: $0) == $0.original } ?? true,
                   "Keep a changed record's text and remove it (removeRecord(ofLine:)) before its line goes.")
            dropRecord(ofLine: line, updatesTable: false)
        }
        let moved = records.values.map { record in
            let line = move.line(for: record.line)!
            record.move(toLine: line, fileLine: after.fileLine(ofLine: line))
            return record
        }
        records = Dictionary(uniqueKeysWithValues: moved.map { ($0.line, $0) })
        rows.move(move)
        withoutUpdates {
            problems = Dictionary(problems.compactMap { line, problem -> (Int, Diagnostic)? in
                guard let new = move.line(for: line) else { return nil }
                return (new, LineProblem(line: line, diagnostic: problem).moved(to: new, from: before, to: after).diagnostic)
            }, uniquingKeysWith: { first, _ in first })
            highlight = highlight.flatMap { match in move.line(for: match.line).map { LineMatch(line: $0, range: match.range) } }
            self.edits = edits
        }
        fileLineCache = after
        matches = matches.compactMap { match in move.line(for: match.line).map { LineMatch(line: $0, range: match.range) } }
        clearRowCache()
        tableView.reloadData()
        updateGutter()
        tableView.selectRowIndexes(rowsShowing(selected), byExtendingSelection: false)
        pendingLine = waiting
        pendingLineIsFileLine = waiting != nil && waitingFileLine
        layoutRecords()
        searchAgain()
        if header != headerSource(edits: edits, lines: lines) { onHeaderChanged?() }
    }

    /// New lines replaced the old, read into other rows, as after a save whose file a scan reads otherwise: `move` says
    /// where each row of the old lines went among the new. The expanded records, the selection, the highlight and the
    /// matches move with their rows, and records of rows that went are dropped: keep what was typed in them first. The
    /// problems go, to be found again. Then as `replaceLines(_:edits:)`.
    public func replaceLines(_ lines: LineList, edits: LineEdits, moving move: LineMove) {
        guard !isClosed else { return }
        let selected = Self.lines(selectedLines, movedBy: move)
        for line in records.keys where move.line(for: line) == nil { dropRecord(ofLine: line, updatesTable: false) }
        let moved = records.values.map { record in
            record.move(toLine: move.line(for: record.line)!, fileLine: record.fileLine)
            return record
        }
        records = Dictionary(uniqueKeysWithValues: moved.map { ($0.line, $0) })
        rows.move(move)
        withoutUpdates {
            problems = [:]
            highlight = highlight.flatMap { match in move.line(for: match.line).map { LineMatch(line: $0, range: match.range) } }
        }
        matches = matches.compactMap { match in move.line(for: match.line).map { LineMatch(line: $0, range: match.range) } }
        let waiting = pendingLineIsFileLine ? pendingLine : pendingLine.flatMap(move.line(for:))
        let waitingFileLine = waiting != nil && pendingLineIsFileLine
        replaceLines(lines, edits: edits)
        clearRowCache()
        tableView.reloadData()
        tableView.selectRowIndexes(rowsShowing(selected), byExtendingSelection: false)
        if pendingLine != nil || waiting != nil {
            pendingLine = waiting
            pendingLineIsFileLine = waitingFileLine
        }
        layoutRecords()
    }

    /// Where `lines` go in a move, range by range, so a huge selection costs no more than a few.
    static func lines(_ lines: IndexSet, movedBy move: LineMove) -> IndexSet {
        guard !move.removed.isEmpty || !move.inserted.isEmpty else { return lines }
        let kept = lines.subtracting(Self.indexSet(of: move.removed))
        // Lines next to each other stay in order, with only added lines coming between them.
        var result = IndexSet()
        for run in kept.rangeView {
            guard let first = move.line(for: run.lowerBound), let last = move.line(for: run.upperBound - 1) else { continue }
            result.insert(integersIn: first...last)
        }
        return result.subtracting(Self.indexSet(of: move.inserted))
    }

    /// Sorted ranges apart as one set, each added after the last.
    private static func indexSet(of ranges: [Range<Int>]) -> IndexSet {
        var set = IndexSet()
        for range in ranges { set.insert(integersIn: range) }
        return set
    }

    /// Selects lines, each by its own row, and scrolls to the first. Lines past the end are left out.
    public func select(lines: IndexSet) {
        let lines = lines.intersection(IndexSet(integersIn: 0..<lineCount))
        guard let first = lines.first else { return }
        pendingLine = nil
        tableView.selectRowIndexes(rowsShowing(lines), byExtendingSelection: false)
        tableView.scrollRowToVisible(rows.row(ofLine: first))
    }

    /// The rows of `lines`: each line's own row, without the filler rows of its record.
    private func rowsShowing(_ lines: IndexSet) -> IndexSet {
        var result = IndexSet()
        for run in lines.rangeView { result.insert(integersIn: rows.row(ofLine: run.lowerBound)...rows.row(ofLine: run.upperBound - 1)) }
        for expansion in rows.expansions where expansion.rows > 1 {
            let row = rows.row(ofLine: expansion.line)
            result.remove(integersIn: (row + 1)..<(row + expansion.rows))
        }
        return result
    }

    // MARK: Helpers for expanding

    private func add(line: Int, original: String, text: String, isChanged: Bool, context: RecordContext) {
        let record = ExpandedRecordView(line: line, fileLine: fileLine(ofLine: line), original: original, text: text,
                                        isChanged: isChanged, context: context, grammar: grammar, tokenizer: tokenizer,
                                        font: font, indentWidth: options().tabWidth)
        record.isReadOnly = isReadOnly
        record.wrapsLines = wrapsLines
        record.editor.controller.searchText = shownQuery
        record.onTextChange = { [weak self, weak record] in
            guard let self, let record else { return }
            textChanged(in: record)
        }
        record.onEscape = { [weak self, weak record] in
            guard let self, let record else { return }
            escape(from: record)
        }
        record.onFocus = { [weak self, weak record] in
            guard let self, let record, !isClosed, records[record.line] === record else { return }
            // Without scrolling: the click was in sight.
            let row = rows.row(ofLine: record.line)
            if !tableView.isRowSelected(row) || tableView.numberOfSelectedRows > 1 {
                tableView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            }
        }
        record.onFind = { [weak self] action in
            guard let self, !isClosed else { return }
            tableView.onFind?(action)
        }
        record.onScroll = { [weak self, weak record] scroll in
            guard let self, let record, !isClosed, records[record.line] === record else { return }
            self.scroll(scroll, for: record)
        }
        record.onFoldChange = { [weak self, weak record] in
            guard let self, let record, !isClosed, records[record.line] === record else { return }
            resize(record)
        }
        records[line] = record
        rows.expand(line: line, rows: 1)
        scrollView.contentView.addSubview(record)
        // Its width, which its height depends on.
        layoutRecords()
        validate(record)
        let wanted = rowCount(for: record)
        if wanted > 1 {
            rows.setRows(wanted, forLine: line)
            let row = rows.row(ofLine: line)
            tableView.insertRows(at: IndexSet(integersIn: (row + 1)..<(row + wanted)), withAnimation: [])
        }
        refreshRow(ofLine: line)
        layoutRecords()
        select(line: line)
        scrollRecordToVisible(record)
        onRecordsChange?()
    }

    /// Removes a record, changing no line: what was typed in it goes, so keep it first if it matters, as before
    /// deleting its line (`move(_:edits:)`).
    public func removeRecord(ofLine line: Int) { dropRecord(ofLine: line) }

    /// Removes a record's view and filler rows, changing no line. `updatesTable` false leaves the table's rows to the
    /// caller, such as when the line is gone and the row count is noted after.
    func dropRecord(ofLine line: Int, updatesTable: Bool = true) {
        guard let record = records.removeValue(forKey: line) else { return }
        let hadFocus = record.hasFocus
        let row = rows.row(ofLine: line)
        let count = rows.expansion(ofLine: line)?.rows ?? 1
        rows.collapse(line: line)
        forget(record)
        if updatesTable {
            if count > 1 { tableView.removeRows(at: IndexSet(integersIn: (row + 1)..<(row + count)), withAnimation: []) }
            refreshRow(ofLine: line)
        }
        layoutRecords()
        if hadFocus { tableView.window?.makeFirstResponder(tableView) }
    }

    /// Lets go of a record: nothing it does reaches the list after, and its typing can't be undone, which also frees
    /// the text view the undo actions hold.
    private func forget(_ record: ExpandedRecordView) {
        record.onTextChange = nil
        record.onEscape = nil
        record.onFocus = nil
        record.onFind = nil
        record.onScroll = nil
        record.onFoldChange = nil
        record.validation?.cancel()
        record.validation = nil
        record.editor.textView.delegate = nil
        record.undoManager?.removeAllActions()
        record.removeFromSuperview()
    }

    /// On closing: the records go, and nothing they do reaches the list after.
    func removeRecordViews() {
        for record in records.values { forget(record) }
        records = [:]
    }

    /// After new lines replaced the old, as after a save: each record's original is its line now, and it is changed
    /// only if it would be saved as something else, such as after typing during the save, or if it is invalid, so
    /// collapsing it still reports its problem rather than giving back the joined line that was saved.
    func rebaseRecords() {
        for record in records.values {
            let saved = savedLine(of: record)
            let now = edits.text(ofLine: record.line, in: lines)
            record.original = now
            record.context.original = now
            // An unchanged record is valid: it was expanded from its line. Only a changed one is parsed again.
            record.isChanged = saved != now || (record.isChanged && !collapses(record.text, context: record.context))
        }
    }

    private func collapses(_ text: String, context: RecordContext) -> Bool {
        guard let expander, !Self.isEmptyRecord(text) else { return true }
        return (try? expander.collapse(text, context: context)) != nil
    }

    private func savedLine(of record: ExpandedRecordView) -> String {
        if record.isChanged, let line = record.openedLineForText { return line }
        let context = record.context
        return ExpandedRecords.savedLine(text: record.text, original: record.original, isChanged: record.isChanged) { text in
            if Self.isEmptyRecord(text) { return "" }
            guard let expander else { return ExpandedRecords.joined(text) }
            return try expander.collapse(text, context: context)
        }
    }

    /// A problem from the expander, named with its file line as the file's problems are ("Line 4: …"). In row mode,
    /// a problem in the line's text itself (`isRow`) names the file line it is on, past any line breaks before it in
    /// the row; one in a record's text names the line its row starts on.
    private func named(_ error: any Error, line: Int, in text: String, isRow: Bool) -> Diagnostic {
        guard let problem = error as? Diagnostic else {
            return Diagnostic(range: NSRange(location: 0, length: (text as NSString).length),
                              message: "Line \(fileLine(ofLine: line) + 1): \(error.localizedDescription)")
        }
        var number = fileLine(ofLine: line) + 1
        if isRow, lines.scanner != nil { number += LineBreakCount.before(problem.range.location, in: text) }
        return Diagnostic(range: problem.range, severity: problem.severity, message: "Line \(number): \(problem.message)")
    }

    // MARK: The user's expanding and collapsing

    /// Nothing while the list is read-only.
    func requestExpand(_ line: Int) {
        guard !isReadOnly else { return }
        if let onExpandRequest { onExpandRequest(line) } else { expand(line: line) }
    }

    /// Nothing while the list is read-only.
    func requestCollapse(_ line: Int) {
        guard !isReadOnly else { return }
        if let onCollapseRequest { onCollapseRequest(line) } else { collapse(line: line) }
    }

    /// The row's button. Nothing while the list is read-only.
    func toggle(line: Int) {
        guard !isClosed, !isReadOnly else { return }
        if records[line] != nil { requestCollapse(line) } else { requestExpand(line) }
    }

    /// Return and → expand the selected line, ← collapses it, Tab moves into its record, and Delete asks the window to
    /// delete the selected lines (`onDeleteRequest`).
    func handle(_ key: ListKey) -> Bool {
        guard !isClosed else { return false }
        if key == .escape { return onEscape?() ?? false }
        if key == .delete {
            guard !isReadOnly, let onDeleteRequest, !selectedLines.isEmpty else { return false }
            onDeleteRequest(selectedLines)
            return true
        }
        guard let line = selectedLine else { return false }
        switch key {
        case .return:
            // Into a record already expanded.
            if let record = records[line] {
                tableView.window?.makeFirstResponder(record.editor.textView)
            } else {
                requestExpand(line)
            }
            return true
        case .right:
            if records[line] == nil { requestExpand(line) }
            return true
        case .left:
            if records[line] != nil { requestCollapse(line) }
            return true
        case .tab:
            guard let record = records[line] else { return false }
            tableView.window?.makeFirstResponder(record.editor.textView)
            return true
        case .delete, .escape:
            return false
        }
    }

    /// Escape collapses the record and goes back to the table, or leaves an invalid record expanded, with the focus.
    private func escape(from record: ExpandedRecordView) {
        guard !isClosed, records[record.line] === record else { return }
        requestCollapse(record.line)
        guard records[record.line] == nil else { return }
        tableView.window?.makeFirstResponder(tableView)
        select(line: record.line)
    }

    // MARK: Typing

    /// After each change to a record's text. Only what is quick happens at once; the record is checked after a pause.
    private func textChanged(in record: ExpandedRecordView) {
        guard !isClosed, records[record.line] === record else { return }
        validateLater(record)
        resize(record)
        refreshRow(ofLine: record.line)
        findAgain(in: record)
        onRecordsChange?()
    }

    /// How long typing in a record pauses before the record is checked.
    static let validationDelay = Duration.milliseconds(300)

    /// Checks the record now, as on expanding.
    private func validate(_ record: ExpandedRecordView) {
        record.validation?.cancel()
        record.validation = nil
        show(Self.isEmptyRecord(record.text) ? [] : expander?.validate(record.text, context: record.context) ?? [], in: record)
    }

    /// Checks the record off the main thread once typing pauses, as the editor checks its text. Until then the old
    /// problems stay, moving with the edits. Collapsing and saving don't wait for it: they collapse the text themselves.
    private func validateLater(_ record: ExpandedRecordView) {
        record.validation?.cancel()
        guard let expander else { return }
        record.validation = Task { [weak self, weak record] in
            try? await Task.sleep(for: Self.validationDelay)
            guard !Task.isCancelled, let text = record?.text, let context = record?.context else { return }
            let found = await Task.detached(priority: .userInitiated) {
                Self.isEmptyRecord(text) ? [] : expander.validate(text, context: context)
            }.value
            // Typing since cancels this, and a result for other text is never shown.
            guard !Task.isCancelled, let self, let record, !isClosed, records[record.line] === record,
                  record.text == text else { return }
            show(found, in: record)
            refreshRow(ofLine: record.line)
        }
    }

    /// The record's check waiting for a pause in typing, or running.
    func validation(of record: ExpandedRecordView) -> Task<Void, Never>? { record.validation }

    /// The record's problems underlined in its editor, and the first, an error before a warning, on its row.
    private func show(_ found: [Diagnostic], in record: ExpandedRecordView) {
        record.editor.controller.diagnostics = found
        let first = found.first { $0.severity == .error } ?? found.first
        record.problem = first.map {
            Diagnostic(range: $0.range, severity: $0.severity, message: "Line \(record.fileLine + 1): \($0.message)")
        }
    }

    // MARK: Rows and layout

    /// The most rows a record takes, past which it scrolls: only so that a huge one can't lay out all its text at once.
    static let mostRecordRows = 5_000

    /// Rows for the record's whole text, at least 1, so the list scrolls up and down rather than the record, up to
    /// `mostRecordRows`. Tells the record whether it scrolls.
    private func rowCount(for record: ExpandedRecordView) -> Int {
        let height = tableView.rowHeight
        let most = Self.mostRecordRows
        // Laid out only to just past the most rows.
        let needed = record.contentHeight(upTo: CGFloat(most) * height + 1)
        let count = max(1, min(Int(ceil(needed / height)), most))
        record.scrolls = needed > CGFloat(count) * height
        record.fitWidth()
        return count
    }

    /// Adds or removes filler rows at the end of the record's rows when its text needs more or fewer.
    private func resize(_ record: ExpandedRecordView) {
        guard let old = rows.expansion(ofLine: record.line)?.rows else { return }
        let new = rowCount(for: record)
        guard new != old else { return }
        let row = rows.row(ofLine: record.line)
        rows.setRows(new, forLine: record.line)
        if new > old {
            tableView.insertRows(at: IndexSet(integersIn: (row + old)..<(row + new)), withAnimation: [])
        } else {
            tableView.removeRows(at: IndexSet(integersIn: (row + new)..<(row + old)), withAnimation: [])
        }
        layoutRecords()
    }

    /// After the font changed: the records' text in it, and their rows for the new row height. The caller reloads the table.
    func fontChanged() {
        for record in records.values {
            record.editor.textView.font = font
            rows.setRows(rowCount(for: record), forLine: record.line)
        }
    }

    /// After the width changed: each record's width, then its rows for the text wrapped to it. While the window is
    /// resized live, only the widths change, and the rows are fitted when it ends (`RecordTable.onLiveResizeEnd`).
    func fitRecords() {
        guard !records.isEmpty else { return }
        layoutRecords()
        for line in expandedLines { if let record = records[line] { resize(record) } }
        layoutRecords()
    }

    /// Puts each record over its rows: from where the rows' text starts to the window's edge, however far the rows are
    /// scrolled sideways, as a record scrolls its own text.
    func layoutRecords() {
        guard !records.isEmpty else { return }
        let clip = scrollView.contentView
        let start = RecordRow.textStart(gutter: gutter)
        let count = tableView.numberOfRows
        for (line, record) in records {
            guard let expansion = rows.expansion(ofLine: line) else { continue }
            let row = rows.row(ofLine: line)
            guard row < count else { continue }
            let last = min(row + expansion.rows, count) - 1
            let top = tableView.rect(ofRow: row).minY
            let frame = NSRect(x: scrolledX + start, y: top, width: max(0, clip.bounds.width - start),
                               height: tableView.rect(ofRow: last).maxY - top)
            let placed = clip.convert(frame, from: tableView)
            if record.frame != placed { record.frame = placed }
        }
    }

    /// Shows a line's row again, such as for its button.
    func refreshRow(ofLine line: Int) {
        let row = rows.row(ofLine: line)
        guard row < tableView.numberOfRows,
              let cell = tableView.view(atColumn: 0, row: row, makeIfNecessary: false) as? RecordRow else { return }
        show(line: line, in: cell)
    }

    private func scrollRecordToVisible(_ record: ExpandedRecordView) {
        guard let expansion = rows.expansion(ofLine: record.line) else { return }
        let row = rows.row(ofLine: record.line)
        var rect = tableView.rect(ofRow: row).union(tableView.rect(ofRow: row + expansion.rows - 1))
        // Up and down only: the record is always in sight sideways.
        rect.origin.x = tableView.visibleRect.minX
        rect.size.width = tableView.visibleRect.width
        // The start of a record taller than the window.
        rect.size.height = min(rect.height, tableView.visibleRect.height)
        tableView.scrollToVisible(rect)
    }

    /// Scrolls the list up or down for a record, never sideways.
    private func scroll(_ scroll: RecordScroll, for record: ExpandedRecordView) {
        let clip = scrollView.contentView
        let x = clip.bounds.minX
        switch scroll {
        case .to(let part):
            // The record may have just grown, with the table's own height to follow.
            tableView.layoutSubtreeIfNeeded()
            var rect = tableView.convert(part, from: record.editor.textView)
            rect.origin.x = tableView.visibleRect.minX
            rect.size.width = tableView.visibleRect.width
            tableView.scrollToVisible(rect)
        case .page(let down):
            let page = tableView.visibleRect.height - scrollView.verticalPageScroll
            var rect = tableView.visibleRect.offsetBy(dx: 0, dy: down ? page : -page)
            rect = rect.intersection(tableView.bounds)
            if !rect.isEmpty { tableView.scrollToVisible(rect) }
        case .drag(let event):
            clip.autoscroll(with: event)
        }
        guard clip.bounds.minX != x else { return }
        clip.scroll(to: NSPoint(x: x, y: clip.bounds.minY))
        scrollView.reflectScrolledClipView(clip)
    }

    // MARK: Find

    /// The search's matches, with expanded records matched in their own text instead of their lines'.
    /// A search that stopped at its limit only had lines up to its last match searched.
    func withRecords(_ found: [LineMatch], query: String, limit: Int) -> [LineMatch] {
        guard !records.isEmpty else { return found }
        let searched = found.count >= limit ? found.last?.line ?? -1 : Int.max
        var result = found.filter { records[$0.line] == nil }
        for record in records.values where record.line <= searched {
            if let match = Self.match(of: query, in: record) { result.append(match) }
        }
        return result.sorted { $0.line < $1.line }
    }

    private static func match(of query: String, in record: ExpandedRecordView) -> LineMatch? {
        let text = record.text
        guard let found = text.range(of: query, options: .caseInsensitive) else { return nil }
        return LineMatch(line: record.line, range: NSRange(found, in: text))
    }

    /// After typing in a record: its match in the shown matches, the count, and the highlight on it.
    private func findAgain(in record: ExpandedRecordView) {
        guard let query = shownQuery else { return }
        let match = Self.match(of: query, in: record)
        let had = matches.contains { $0.line == record.line }
        guard had || match != nil else { return }
        matches.removeAll { $0.line == record.line }
        if let match {
            let index = matches.firstIndex { $0.line > record.line } ?? matches.endIndex
            matches.insert(match, at: index)
        }
        if highlight?.line == record.line, highlight != match { highlight = match }
        // A search still running shows its own count when it ends.
        if !isSearching {
            findBar.show(count: Self.countText(matches.count, atLimit: shownAtLimit, isComplete: lines.isComplete))
        }
    }

    /// Shows a match in a record's text, with the caret before it and the record in sight.
    func reveal(_ range: NSRange, in record: ExpandedRecordView) {
        let textView = record.editor.textView
        guard NSMaxRange(range) <= (textView.string as NSString).length else { return }
        scrollRecordToVisible(record)
        // Selecting it opens a collapsed part it is in. Then only the caret stays, as a selection without the focus, which
        // the find bar has, is gray, and would hide the match's highlight.
        textView.setSelectedRange(range)
        textView.setSelectedRange(NSRange(location: range.location, length: 0))
        textView.scrollRangeToVisible(range)
        if textView.window?.isVisible == true { textView.showFindIndicator(for: range) }
    }
}
