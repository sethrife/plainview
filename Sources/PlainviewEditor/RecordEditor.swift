import AppKit
import PlainviewKit

/// Expands and collapses records, such as JSONL lines, in an editor, and works out the text to save.
/// Expanding and collapsing are single undo steps, and undo also restores which records are expanded.
@MainActor
public final class RecordEditor {
    public static let limitNotice = "You can expand up to 10 records at a time. Collapse one first."
    /// Shown when a change to several places at once, such as Replace All, several selections or Writing Tools,
    /// is refused while records are expanded.
    public static let batchNotice = "Collapse the expanded records first to edit several places at once."

    private let controller: FoldingController
    private var textView: NSTextView { controller.textView }
    public private(set) var records = ExpandedRecords()
    private var cached: FileText?
    /// Where records start, outside expanded ones, worked out from `finder` when first needed, then kept up to date
    /// after each edit by finding them again only around it. Nil when not known.
    private var starts: [Int]?
    /// Whether, in `starts`, where some record ends depends on text after it, such as a CSV quote that's never closed.
    /// An edit could then move a start before it, so `starts` is found again in full instead.
    private var startsReadPastEnds = false
    /// How many record starts each step of finding them again after an edit asks `finder` for.
    var rescanLimit = 32
    /// The edit `replace` made, whose starts it finds again once it has changed the records.
    private var replacedEdit: (range: NSRange, delta: Int)?
    /// How many times every record start was found from scratch, for tests.
    private(set) var fullScans = 0
    /// How many line breaks each expanded record keeps when saved, by its location. Kept until the next edit.
    private var savedBreaks: [Int: Int] = [:]
    /// True while `replace` changes the text, which registers its own undo for the records.
    private var isReplacing = false
    /// True while expanding, collapsing or replacing the whole text changes the text.
    public var isChangingRecords: Bool { isReplacing }
    /// True between a change that removes whole records or joins text to one and its edit, which then registers undo
    /// for the records.
    private var registersRecordsAfterEdit = false

    /// Nil means nothing more can expand. Records already expanded keep working: they show their control, collapse,
    /// and save with their lines joined. Undo brings records back only with what they were made with (see `onRestore`).
    /// Setting it doesn't collapse anything: the caller collapses every record first, as the window does.
    public var expander: (any RecordExpander)? {
        didSet {
            invalidate()
            controller.onChange?()
        }
    }

    /// Finds where records start when they can span lines, such as CSV rows with line breaks in quoted fields.
    /// Nil: every line is a record. Set it together with `expander`.
    public var finder: (any RecordFinder)? {
        didSet {
            invalidate()
            controller.onChange?()
        }
    }

    /// What the records are expanded with, such as the file type and its settings, set by the caller whenever that
    /// changes. Every undo step that brings records back keeps the value it had, and passes it to `onRestore`.
    public var tag: AnyHashable?
    /// Called when undo or redo is about to bring back expanded records, with the `tag` they were expanded with,
    /// so the caller can put that back first if it changed since, such as the file type.
    public var onRestore: ((AnyHashable?) -> Void)?

    /// Options for expanding, read each time.
    public var options: () -> FormatOptions = { FormatOptions() }
    /// Shows a problem, with a range in the editor text.
    public var onProblem: ((Diagnostic) -> Void)?
    /// Shows a message, such as the limit being reached.
    public var onNotice: ((String) -> Void)?

    public init(controller: FoldingController) {
        self.controller = controller
        controller.onEdit = { [weak self] range, delta in
            guard let self else { return }
            cached = nil
            savedBreaks = [:]
            let string = textView.string as NSString
            records.joinsEditsAtEdges = expander?.editsAtEdgesJoin ?? false
            records.applyEdit(editedRange: range, delta: delta, in: string)
            // Only for what the user types: expanding, collapsing and replacing the text never extend a record.
            if !isReplacing, let expander {
                records.takeInContinuationLines(after: range, in: string) {
                    expander.continuationIndent(context: $0.context, record: string.substring(with: $0.range))
                }
            }
            if isReplacing {
                // `replace` changes the records next, then finds the starts again around both.
                replacedEdit = (range, delta)
            } else {
                updateStarts(after: range, delta: delta)
            }
            if registersRecordsAfterEdit {
                registersRecordsAfterEdit = false
                registerUndo(restoring: records)
            }
        }
        controller.allowsChange = { [weak self] ranges in
            guard let self, !records.isEmpty else { return true }
            guard ranges.count == 1 else {
                // A change to several places, such as Replace All, is reported as one edit over everything between them.
                // Undoing one is safe: undo collapses every record expanded since before it reaches the change.
                onNotice?(Self.batchNotice)
                return false
            }
            willChange(ranges[0])
            return true
        }
        controller.recordMark = { [weak self] in self?.mark(onLine: $0) }
        controller.onRecordToggle = { [weak self] in self?.toggle(line: $0) }
        controller.lineLabel = { [weak self] line in
            guard let self else { return line + 1 }
            return self.label(ofLine: line)
        }
    }

    // MARK: File text

    /// The text to save: every record as one line.
    public var savedText: String { records.isEmpty ? textView.string : fileText.text }

    /// The file text and where each record is in it. Kept until the next edit.
    public var fileText: FileText {
        if let cached { return cached }
        let made = records.fileText(of: textView.string, collapse: collapseText)
        cached = made
        return made
    }

    /// The first `length` UTF-16 units of the text to save, such as for a draft's title.
    /// Only works out as much of the file text as it needs.
    public func savedPrefix(_ length: Int) -> String {
        records.filePrefix(of: textView.string, length: length, collapse: collapseText)
    }

    private func collapseText(_ text: String, context: RecordContext) throws -> String {
        guard let expander else { return ExpandedRecords.joined(text) }
        return try expander.collapse(text, context: context)
    }

    /// Forgets what was worked out from the text: the file text, where records start and saved line breaks.
    private func invalidate() {
        cached = nil
        starts = nil
        savedBreaks = [:]
    }

    /// Problems found in `file`, moved to the editor, and each expanded record's own problems.
    /// `file` must match the current text.
    public func editorDiagnostics(_ found: [Diagnostic], in file: FileText) -> [Diagnostic] {
        guard !records.isEmpty else { return found }
        var result = file.editorDiagnostics(found)
        if let expander {
            let string = textView.string as NSString
            for record in records.records {
                result += expander.validate(string.substring(with: record.range), context: record.context)
                    .map { named($0.offset(by: record.range.location)) }
            }
        }
        return result.sorted { $0.range.location < $1.range.location }
    }

    /// The problem in the first invalid record, if any.
    public var firstProblem: Diagnostic? {
        for record in records.records {
            if case .failure(let problem) = collapsed(record) { return problem }
        }
        return nil
    }

    /// Forgets every record, after the text was replaced from disk.
    /// The caller must also clear the undo stack, as the window's reload does: undo would restore records that no longer exist.
    public func reset() {
        let hadRecords = !records.isEmpty
        records = ExpandedRecords()
        if hadRecords { controller.expandedRangesDidChange() }
        invalidate()
        controller.onChange?()
    }

    // MARK: Gutter

    /// ▾ on the first line of an expanded record, even without an expander, and ▸ on a line where a record starts
    /// that can expand. A line that meets an expanded record has no ▸, even where the record starts mid-line.
    func mark(onLine line: Int) -> RecordMark? {
        guard line >= 0, line < controller.lines.count else { return nil }
        let start = controller.lines.starts[line]
        if let record = record(onLine: line) {
            return controller.lines.line(at: record.range.location) == line ? .expanded : nil
        }
        guard expander != nil else { return nil }
        if finder != nil, recordStart(containing: start) != start { return nil }
        // Blank means only whitespace, as for `Character.isWhitespace`, found without copying the line.
        let visible = (textView.string as NSString).rangeOfCharacter(
            from: CharacterSet.whitespacesAndNewlines.inverted, options: [], range: contentRange(ofLine: line))
        return visible.location == NSNotFound ? nil : .collapsed
    }

    /// The one-based file line to show, or nil inside an expanded record.
    func label(ofLine line: Int) -> Int? {
        guard !records.isEmpty else { return line + 1 }
        let mapped = records.fileLine(ofEditorLine: line, lines: controller.lines, savedLineBreaks: savedLineBreaks)
        return mapped.isFirst ? mapped.line + 1 : nil
    }

    /// The one-based file line of an editor line. Lines inside a record give the record's line.
    public func fileLine(ofEditorLine line: Int) -> Int {
        records.fileLine(ofEditorLine: line, lines: controller.lines, savedLineBreaks: savedLineBreaks).line + 1
    }

    /// How many line breaks an expanded record keeps when saved: none for JSONL, and those in quoted fields for CSV,
    /// counted as `LineIndex` counts lines. Works out only that record's saved line, once per edit.
    private func savedLineBreaks(_ record: ExpandedRecords.Record) -> Int {
        guard finder != nil else { return 0 }
        if let known = savedBreaks[record.range.location] { return known }
        let string = textView.string as NSString
        let line = ExpandedRecords.savedLine(text: string.substring(with: record.range), original: record.original,
                                             isChanged: records.isChanged(record, in: string)) {
            try collapseText($0, context: record.context)
        }
        let breaks = LineIndex(line).count - 1
        savedBreaks[record.range.location] = breaks
        return breaks
    }

    // MARK: Where records are

    /// Sorted offsets where records start: those `finder` finds between expanded records, and each expanded record's start.
    func recordStarts() -> [Int] {
        if let starts { return starts }
        guard let finder else { return [] }
        fullScans += 1
        let scan = scanStarts(in: textView.string as NSString, finder: finder, from: 0, limit: .max) { _ in nil }
        starts = scan?.starts ?? []
        startsReadPastEnds = scan?.readsPastEnds ?? true
        return starts ?? []
    }

    /// Record starts found from scratch, for comparing with the ones kept up to date.
    func recordStartsFromScratch() -> [Int] {
        guard let finder else { return [] }
        return scanStarts(in: textView.string as NSString, finder: finder, from: 0, limit: .max) { _ in nil }?.starts ?? []
    }

    /// Finds record starts from `anchor`, a record start outside expanded records, in steps of `limit` starts, until
    /// the end of the text or until `stop` gives a value for a start found, which is kept. Nil when `anchor` is inside
    /// an expanded record or the scan runs far past `giveUpAfter` without stopping.
    private func scanStarts(in string: NSString, finder: any RecordFinder, from anchor: Int, limit: Int,
                            giveUpAfter: Int = .max,
                            stop: (Int) -> Int?) -> (starts: [Int], readsPastEnds: Bool, stoppedAt: Int?)? {
        let expanded = records.records
        var index = expanded.firstIndex { NSMaxRange($0.range) >= anchor } ?? expanded.count
        if index < expanded.count, expanded[index].range.location < anchor { return nil }
        var found: [Int] = []
        var readsPast = false
        var cursor = anchor
        while true {
            if index < expanded.count, expanded[index].range.location <= cursor {
                let record = expanded[index].range
                found.append(record.location)
                if let stopped = stop(record.location) { return (found, readsPast, stopped) }
                cursor = Self.pastLineBreak(NSMaxRange(record), in: string)
                index += 1
                continue
            }
            let segmentEnd = index < expanded.count ? expanded[index].range.location : string.length
            guard cursor < segmentEnd else { return (found, readsPast, nil) }
            let scan = finder.scanRecordStarts(in: string, range: NSRange(location: cursor, length: segmentEnd - cursor),
                                               limit: limit)
            readsPast = readsPast || scan.readsPastEnds
            // A step after the first starts at the last start the step before found.
            for start in scan.starts where found.last != start {
                found.append(start)
                if let stopped = stop(start) { return (found, readsPast, stopped) }
            }
            if scan.starts.count < limit {
                cursor = segmentEnd
            } else {
                // With at least two starts a step, the last is past the cursor.
                guard let last = scan.starts.last, last <= giveUpAfter else { return nil }
                cursor = last
            }
        }
    }

    /// Keeps `starts` up to date after `editedRange`, in the text as it is now, replaced text `delta` longer, and the
    /// records changed to match. Starts before the edit stay, unless an expanded record now reaching the edit begins
    /// earlier. From the last start before both, starts are found again until one matches a start after the edit,
    /// moved by `delta`: from there the text and records are as before, so the rest are kept, moved.
    /// Falls back to finding them all again, later, when a record's end could depend on text after it.
    private func updateStarts(after editedRange: NSRange, delta: Int) {
        // Taken out, so the list is changed in place rather than copied.
        guard var list = starts else { return }
        starts = nil
        guard let finder, !startsReadPastEnds else { return }
        let string = textView.string as NSString
        let editEnd = NSMaxRange(editedRange)
        var low = editedRange.location
        for record in records.records where NSMaxRange(record.range) >= editedRange.location {
            low = min(low, record.range.location)
        }
        // Strictly before: whether a start right at the edit is still one depends on the edit, as when "\n" is typed
        // after a "\r" that ended the line before.
        let anchorIndex = Self.lastIndex(in: list, atOrBefore: low - 1)
        let anchor = anchorIndex.map { list[$0] } ?? 0
        let firstNew = anchorIndex ?? 0
        let scan = scanStarts(in: string, finder: finder, from: anchor, limit: max(2, rescanLimit),
                              giveUpAfter: editEnd + 65_536) { start in
            guard start >= editEnd, let index = Self.lastIndex(in: list, atOrBefore: start - delta),
                  list[index] == start - delta, index > (anchorIndex ?? -1) else { return nil }
            return index
        }
        guard let scan else { return }
        if let stopped = scan.stoppedAt {
            if delta != 0, stopped + 1 < list.count {
                list.withUnsafeMutableBufferPointer { buffer in
                    for index in (stopped + 1)..<buffer.count { buffer[index] += delta }
                }
            }
            list.replaceSubrange(firstNew...stopped, with: scan.starts)
        } else {
            list.replaceSubrange(firstNew..<list.count, with: scan.starts)
        }
        starts = list
        startsReadPastEnds = scan.readsPastEnds
    }

    /// The index of the last of `sorted` at or before `offset`, or nil if none is.
    private static func lastIndex(in sorted: [Int], atOrBefore offset: Int) -> Int? {
        var low = 0, high = sorted.count
        while low < high {
            let middle = (low + high) / 2
            if sorted[middle] <= offset { low = middle + 1 } else { high = middle }
        }
        return low > 0 ? low - 1 : nil
    }

    /// The start of the record containing `offset`.
    private func recordStart(containing offset: Int) -> Int? {
        let starts = recordStarts()
        return Self.lastIndex(in: starts, atOrBefore: offset).map { starts[$0] }
    }

    /// The text of the record containing the start of `line`, without its final line break, or nil for none.
    private func recordContent(ofLine line: Int) -> NSRange? {
        guard finder != nil else { return contentRange(ofLine: line) }
        let starts = recordStarts()
        guard let index = Self.lastIndex(in: starts, atOrBefore: controller.lines.starts[line]) else { return nil }
        let start = starts[index]
        let string = textView.string as NSString
        var end = index + 1 < starts.count ? starts[index + 1] : string.length
        if end > start, string.character(at: end - 1) == 0x0A { end -= 1 }
        if end > start, string.character(at: end - 1) == 0x0D { end -= 1 }
        // The empty line after the last line break belongs to no record.
        guard controller.lines.starts[line] <= end else { return nil }
        return NSRange(location: start, length: end - start)
    }

    /// Past the line break at `offset`, which may be `\r\n`, or `offset` itself at the end or without one.
    private static func pastLineBreak(_ offset: Int, in string: NSString) -> Int {
        guard offset < string.length else { return offset }
        let unit = string.character(at: offset)
        if unit == 0x0D, offset + 1 < string.length, string.character(at: offset + 1) == 0x0A { return offset + 2 }
        return unit == 0x0A || unit == 0x0D ? offset + 1 : offset
    }

    /// The first record, which gives a CSV file's labels: an expanded one's original when unchanged or invalid, and
    /// what it collapses to when valid; otherwise as it is in the text, found without reading further.
    private func headerText(finder: any RecordFinder) -> String {
        let string = textView.string as NSString
        if let first = records.records.first, first.range.location == 0 {
            guard records.isChanged(first, in: string), let expander,
                  let line = try? expander.collapse(string.substring(with: first.range), context: first.context)
            else { return first.original }
            return line
        }
        let length = records.records.first?.range.location ?? string.length
        guard length > 0 else { return "" }
        let starts = finder.recordStarts(in: string, range: NSRange(location: 0, length: length), limit: 2)
        var end = starts.count > 1 ? starts[1] : length
        if end > 0, string.character(at: end - 1) == 0x0A { end -= 1 }
        if end > 0, string.character(at: end - 1) == 0x0D { end -= 1 }
        return string.substring(to: end)
    }

    // MARK: Expanding and collapsing

    /// The expanded record that meets a line anywhere from its start through the end of its contents.
    private func record(onLine line: Int) -> ExpandedRecords.Record? {
        records.isEmpty ? nil : records.record(touching: contentRange(ofLine: line))
    }

    public func toggle(line: Int) {
        if line >= 0, line < controller.lines.count, let record = record(onLine: line),
           controller.lines.line(at: record.range.location) == line {
            collapse(record)
        } else {
            expand(line: line)
        }
    }

    public func expandRecord(at offset: Int) {
        guard records.record(containing: offset) == nil else { return }
        expand(line: controller.lines.line(at: offset))
    }

    public func collapseRecord(at offset: Int) {
        if let record = records.record(containing: offset) { collapse(record) }
    }

    public func expand(line: Int) {
        guard let expander, line >= 0, line < controller.lines.count, let range = recordContent(ofLine: line) else { return }
        // Text touching an expanded record, such as one starting mid-line, can't become another record.
        guard records.record(touching: range) == nil else { return }
        let original = (textView.string as NSString).substring(with: range)
        guard !original.allSatisfy(\.isWhitespace) else { return }
        guard !records.isFull else {
            onNotice?(Self.limitNotice)
            return
        }
        // The first record is the header of a format with one, such as CSV: it and every record of formats whose
        // records are lines, such as JSONL, expand without labels.
        var context = RecordContext.none
        if range.location > 0, let finder { context = expander.context(forHeader: headerText(finder: finder)) }
        context.original = original
        let expanded: String
        do {
            expanded = try expander.expand(original, context: context, options: options())
        } catch let problem as Diagnostic {
            onProblem?(named(problem.offset(by: range.location)))
            return
        } catch {
            return
        }
        // Adding can't fail: the limit and the records around the range were checked above.
        replace(range, with: expanded, actionName: "Expand Record") {
            $0.add(range: NSRange(location: range.location, length: expanded.utf16.count), original: original,
                   expanded: expanded, context: context)
        }
    }

    /// False when the record is invalid. It then stays expanded and its problem is shown.
    @discardableResult
    public func collapse(_ record: ExpandedRecords.Record) -> Bool {
        switch collapsed(record) {
        case .success(let line):
            replace(record.range, with: line, actionName: "Collapse Record") { $0.remove(at: record.range.location) }
            return true
        case .failure(let problem):
            onProblem?(problem)
            return false
        }
    }

    /// Collapses every valid record as one undo step. False when one is invalid: invalid ones stay expanded,
    /// and the first one's problem is shown. When none can collapse, nothing changes and there is no undo step.
    @discardableResult
    public func collapseAll() -> Bool {
        guard !records.isEmpty else { return true }
        var valid: [(record: ExpandedRecords.Record, line: String)] = []
        for record in records.records {
            if case .success(let line) = collapsed(record) { valid.append((record, line)) }
        }
        if !valid.isEmpty {
            let undo = textView.undoManager
            undo?.beginUndoGrouping()
            // From the end, so the ranges of the records still to do stay right. Colored once, after them all.
            for (record, line) in valid.reversed() {
                replace(record.range, with: line, actionName: nil, recolors: false) { $0.remove(at: record.range.location) }
            }
            controller.expandedRangesDidChange()
            undo?.setActionName("Collapse All Records")
            undo?.endUndoGrouping()
        }
        // Worked out after collapsing, so its range fits the text as it is now.
        guard let problem = firstProblem else { return true }
        onProblem?(problem)
        return false
    }

    /// Replaces the whole text, such as with the result of a command on the file text, and forgets every record.
    /// The caller names the undo step, such as after the command.
    public func replaceAll(with text: String, actionName: String? = nil) {
        replace(NSRange(location: 0, length: (textView.string as NSString).length), with: text, actionName: actionName) {
            $0 = ExpandedRecords()
        }
    }

    // MARK: Helpers

    /// Before an edit whose undo can't bring the records back by following the edit, registers undo that does, and
    /// has the edit register the records after it: one that deletes or types over whole records; text selected
    /// across a record's start or end, whose undo would put back text and line breaks next to the record; and where
    /// edits at a record's edges join it (CSV), a selection from outside up to an edge, or from inside up to an edge
    /// over a line break, and typing at a record's start, which redo would otherwise follow as if typed before it.
    /// The text view asks before it registers its own undo, so this comes first, as in `replace`.
    /// Other typing and deleting inside a record, or at its end, still coalesces.
    private func willChange(_ range: NSRange) {
        guard !isReplacing else { return }
        let joins = expander?.editsAtEdgesJoin == true
        let rangeEnd = NSMaxRange(range)
        guard records.records.contains(where: {
            let start = $0.range.location, end = NSMaxRange($0.range)
            if range.location <= start && end <= rangeEnd { return true }
            guard range.length > 0 else { return joins && range.location == start }
            if range.location < start && rangeEnd > start || range.location < end && rangeEnd > end { return true }
            guard joins, range.location <= start && rangeEnd >= start || range.location <= end && rangeEnd >= end
            else { return false }
            if range.location < start || rangeEnd > end { return true }
            return (textView.string as NSString).rangeOfCharacter(from: .newlines, options: [], range: range).location != NSNotFound
        }) else { return }
        textView.breakUndoCoalescing()
        registerUndo(restoring: records)
        registersRecordsAfterEdit = true
    }

    /// The record as one line, or its problem with a range in the editor text.
    private func collapsed(_ record: ExpandedRecords.Record) -> Result<String, Diagnostic> {
        guard records.isChanged(record, in: textView.string as NSString) else { return .success(record.original) }
        let text = (textView.string as NSString).substring(with: record.range)
        guard let expander else { return .success(ExpandedRecords.joined(text)) }
        do {
            return .success(try expander.collapse(text, context: record.context))
        } catch let problem as Diagnostic {
            return .failure(named(problem.offset(by: record.range.location)))
        } catch {
            return .failure(named(Diagnostic(range: record.range, message: error.localizedDescription)))
        }
    }

    /// Names the file line of a problem in the editor text, as the file's own problems do.
    private func named(_ problem: Diagnostic) -> Diagnostic {
        let line = fileLine(ofEditorLine: controller.lines.line(at: problem.range.location))
        return Diagnostic(range: problem.range, severity: problem.severity, message: "Line \(line): \(problem.message)")
    }

    /// A line's range without its line ending.
    private func contentRange(ofLine line: Int) -> NSRange {
        let start = controller.lines.starts[line]
        var end = 0
        (textView.string as NSString).getLineStart(nil, end: nil, contentsEnd: &end,
                                                   for: NSRange(location: start, length: 0))
        return NSRange(location: start, length: end - start)
    }

    /// Replaces text and updates the records as one undo step. See "Undo" in the plan's background.
    /// A refused change does nothing and makes no undo step.
    /// Without `recolors`, the caller colors the text again once the records are done.
    private func replace(_ range: NSRange, with string: String, actionName: String?, recolors: Bool = true,
                         then update: (inout ExpandedRecords) -> Void) {
        // NSTextView registers its own undo in `shouldChangeText`, after the action restoring the records
        // from before, which must come first. So ask first whether the text view would refuse the change.
        isReplacing = true
        replacedEdit = nil
        defer { isReplacing = false }
        guard textView.isEditable, controller.allowsChange?([range]) ?? true else { return }
        let undo = textView.undoManager
        textView.breakUndoCoalescing()
        undo?.beginUndoGrouping()
        defer { undo?.endUndoGrouping() }
        registerUndo(restoring: records)
        guard textView.shouldChangeText(in: range, replacementString: string) else { return }
        textView.textStorage?.replaceCharacters(in: range, with: string)
        textView.didChangeText()
        update(&records)
        // The text was colored while the records still had their old ranges.
        if recolors { controller.expandedRangesDidChange() }
        cached = nil
        savedBreaks = [:]
        // The edit moved the records; with them changed too, the starts are found again around the edit.
        if let edit = replacedEdit {
            updateStarts(after: edit.range, delta: edit.delta)
        } else {
            starts = nil
        }
        replacedEdit = nil
        registerUndo(restoring: records)
        if let actionName { undo?.setActionName(actionName) }
        controller.onChange?()
    }

    /// Registers an action that restores `snapshot`, expanded with `tag`, and registers itself again, for redo.
    private func registerUndo(restoring snapshot: ExpandedRecords) {
        registerUndo(restoring: snapshot, tag: tag)
    }

    private func registerUndo(restoring snapshot: ExpandedRecords, tag: AnyHashable?) {
        textView.undoManager?.registerUndo(withTarget: self) { editor in
            MainActor.assumeIsolated {
                if !snapshot.isEmpty { editor.onRestore?(tag) }
                // The text was colored with the records as they are: again only if their ranges change.
                let recolors = !editor.records.records.elementsEqual(snapshot.records) { $0.range == $1.range }
                editor.records = snapshot
                if recolors { editor.controller.expandedRangesDidChange() }
                editor.invalidate()
                editor.registerUndo(restoring: snapshot, tag: tag)
                editor.controller.onChange?()
            }
        }
    }
}

private extension Diagnostic {
    func offset(by location: Int) -> Diagnostic {
        Diagnostic(range: NSRange(location: range.location + location, length: range.length),
                   severity: severity, message: message)
    }
}
