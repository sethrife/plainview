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
    /// Where records start, outside expanded ones, worked out from `finder` when first needed after a change.
    private var starts: [Int]?
    /// True while `replace` changes the text, which registers its own undo for the records.
    private var isReplacing = false
    /// True while expanding, collapsing or replacing the whole text changes the text.
    public var isChangingRecords: Bool { isReplacing }
    /// True between a change that removes whole records and its edit, which then registers undo for the records.
    private var removesRecords = false

    /// Nil means nothing more can expand. Records already expanded, such as ones an undo brings back after
    /// the file type changed, keep working: they show their control, collapse, and save with their lines joined.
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
            invalidate()
            let string = textView.string as NSString
            records.joinsEditsAtEdges = expander?.editsAtEdgesJoin ?? false
            records.applyEdit(editedRange: range, delta: delta, in: string)
            // Only for what the user types: expanding, collapsing and replacing the text never extend a record.
            if !isReplacing, let expander {
                records.takeInContinuationLines(after: range, in: string) {
                    expander.continuationIndent(context: $0.context, record: string.substring(with: $0.range))
                }
            }
            if removesRecords {
                removesRecords = false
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

    /// Forgets what was worked out from the text: the file text and where records start.
    private func invalidate() {
        cached = nil
        starts = nil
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
        records = ExpandedRecords()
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

    /// How many line breaks an expanded record keeps when saved: none for JSONL, and those in quoted fields for CSV.
    private func savedLineBreaks(_ record: ExpandedRecords.Record) -> Int {
        guard finder != nil else { return 0 }
        let file = fileText
        guard let piece = file.pieces.first(where: { $0.editor == record.range }) else { return 0 }
        return (file.text as NSString).substring(with: piece.file).utf16.count { $0 == 0x0A }
    }

    // MARK: Where records are

    /// Sorted offsets where records start: those `finder` finds between expanded records, and each expanded record's start.
    private func recordStarts() -> [Int] {
        if let starts { return starts }
        guard let finder else { return [] }
        let string = textView.string as NSString
        var found: [Int] = []
        var cursor = 0
        for record in records.records {
            if record.range.location > cursor {
                found += finder.recordStarts(in: string, range: NSRange(location: cursor, length: record.range.location - cursor),
                                             limit: .max)
            }
            found.append(record.range.location)
            cursor = Self.pastLineBreak(NSMaxRange(record.range), in: string)
        }
        if cursor < string.length {
            found += finder.recordStarts(in: string, range: NSRange(location: cursor, length: string.length - cursor), limit: .max)
        }
        starts = found
        return found
    }

    /// The start of the record containing `offset`.
    private func recordStart(containing offset: Int) -> Int? {
        let starts = recordStarts()
        var low = 0, high = starts.count
        while low < high {
            let middle = (low + high) / 2
            if starts[middle] <= offset { low = middle + 1 } else { high = middle }
        }
        return low > 0 ? starts[low - 1] : nil
    }

    /// The text of the record containing the start of `line`, without its final line break, or nil for none.
    private func recordContent(ofLine line: Int) -> NSRange? {
        guard finder != nil else { return contentRange(ofLine: line) }
        guard let start = recordStart(containing: controller.lines.starts[line]) else { return nil }
        let starts = recordStarts()
        let string = textView.string as NSString
        var end = starts.first(where: { $0 > start }) ?? string.length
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

    /// The first record as it will be saved, which gives a CSV file's labels.
    private func headerText() -> String {
        let file = savedText as NSString
        guard file.length > 0 else { return "" }
        if let finder {
            let starts = finder.recordStarts(in: file, range: NSRange(location: 0, length: file.length), limit: 2)
            var end = starts.count > 1 ? starts[1] : file.length
            if end > 0, file.character(at: end - 1) == 0x0A { end -= 1 }
            if end > 0, file.character(at: end - 1) == 0x0D { end -= 1 }
            return file.substring(to: end)
        }
        var contentsEnd = 0
        file.getLineStart(nil, end: nil, contentsEnd: &contentsEnd, for: NSRange(location: 0, length: 0))
        return file.substring(to: contentsEnd)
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
        // The first record is the header of a format with one, such as CSV: it and every record of other formats
        // expand without labels.
        var context = range.location == 0 ? RecordContext.none : expander.context(forHeader: headerText())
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
            // From the end, so the ranges of the records still to do stay right.
            for (record, line) in valid.reversed() {
                replace(record.range, with: line, actionName: nil) { $0.remove(at: record.range.location) }
            }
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

    /// Before the user deletes or types over whole records, registers undo that brings them back.
    /// The text view asks before it registers its own undo, so this comes first, as in `replace`,
    /// and the edit registers the records after it.
    private func willChange(_ range: NSRange) {
        guard !isReplacing, records.records.contains(where: {
            range.location <= $0.range.location && NSMaxRange($0.range) <= NSMaxRange(range)
        }) else { return }
        textView.breakUndoCoalescing()
        registerUndo(restoring: records)
        removesRecords = true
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
    private func replace(_ range: NSRange, with string: String, actionName: String?,
                         then update: (inout ExpandedRecords) -> Void) {
        // NSTextView registers its own undo in `shouldChangeText`, after the action restoring the records
        // from before, which must come first. So ask first whether the text view would refuse the change.
        isReplacing = true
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
        invalidate()
        registerUndo(restoring: records)
        if let actionName { undo?.setActionName(actionName) }
        controller.onChange?()
    }

    /// Registers an action that restores `snapshot` and registers itself again, for redo.
    private func registerUndo(restoring snapshot: ExpandedRecords) {
        textView.undoManager?.registerUndo(withTarget: self) { editor in
            MainActor.assumeIsolated {
                editor.records = snapshot
                editor.invalidate()
                editor.registerUndo(restoring: snapshot)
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
