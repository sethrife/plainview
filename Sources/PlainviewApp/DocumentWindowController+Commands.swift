import AppKit
import PlainviewEditor
import PlainviewKit

/// The menus' and the toolbar's commands, and when each is on. The record list's own are with what they do, in the other
/// extensions.
extension DocumentWindowController {
    /// Formats the document, or in the record list every line. Does nothing if the type has no formatter, or in the list,
    /// no records.
    func format() async {
        if surface is RecordListView {
            guard let expander = typeBundle?.recordExpander else { return }
            // Rows as the bundle formats them, such as CSV's with quotes only where needed; JSONL's are collapsed.
            await changeEveryLine(actionName: "Format", isBlank: { expander.isBlankRow($0) },
                                  change: { try expander.formatRow($0) })
            return
        }
        guard let formatter = bundle?.formatter else { return }
        await transform(actionName: "Format", keepsCharacters: true) { .replace(try formatter.format($0, options: $1)) }
    }

    @objc func formatDocument(_ sender: Any?) { Task { await format() } }

    @objc func collapseAll(_ sender: Any?) {
        if let list = surface as? RecordListView {
            collapseRecords(list.expandedLines, actionName: "Collapse All Records")
            return
        }
        // An invalid record stays expanded with its problem shown, so collapsing code would hide it.
        guard recordEditor?.collapseAll() != false else { return }
        (surface as? EditorView)?.controller.collapseAll()
    }

    @objc func expandAll(_ sender: Any?) { (surface as? EditorView)?.controller.expandAll() }

    /// Expands the record at the caret, or in the list, the selected line's.
    @objc func expandRecord(_ sender: Any?) {
        if let list = surface as? RecordListView {
            if let line = list.selectedLine { expandRecord(line: line) }
            return
        }
        recordEditor?.expandRecord(at: surface.textView.selectedRange().location)
    }

    /// Collapses the record at the caret, or in the list, the selected line's.
    @objc func collapseRecord(_ sender: Any?) {
        if let list = surface as? RecordListView {
            if let line = list.selectedLine { collapseRecord(line: line) }
            return
        }
        recordEditor?.collapseRecord(at: surface.textView.selectedRange().location)
    }

    /// Whether the caret is in an expanded record.
    private var caretIsInRecord: Bool {
        recordEditor?.records.record(containing: surface.textView.selectedRange().location) != nil
    }

    func isAvailable(_ action: Selector?) -> Bool {
        if action == #selector(stopLineWork(_:)) { return lineWork != nil }
        if let list = surface as? RecordListView { return isAvailable(action, in: list) }
        switch action {
        case #selector(formatDocument(_:)): return bundle?.formatter != nil
        case #selector(collapseAll(_:)): return bundle?.grammar != nil || recordEditor?.records.isEmpty == false
        case #selector(expandAll(_:)): return bundle?.grammar != nil
        case #selector(expandRecord(_:)): return bundle?.recordExpander != nil && !caretIsInRecord
        case #selector(collapseRecord(_:)): return caretIsInRecord
        case #selector(goToLine(_:)): return !(surface is LargeTextView) && window?.attachedSheet == nil
        // A text view in the responder chain takes Delete first.
        case #selector(delete(_:)), #selector(addRecordBelow(_:)): return false
        case #selector(chooseSeparator(_:)), #selector(chooseOtherSeparator(_:)), #selector(toggleFirstRowIsHeader(_:)),
             #selector(convertSeparator(_:)):
            return separatorChoice != nil && window?.attachedSheet == nil
        default: return true
        }
    }

    /// In the list, the record commands work on the selected line when they would do something. Format, like the
    /// commands that work a line at a time (`canRun(_:)`), works on every line once they can all change. Expand All is
    /// off, as there is no `bundle`.
    private func isAvailable(_ action: Selector?, in list: RecordListView) -> Bool {
        switch action {
        case #selector(formatDocument(_:)): return canChangeLines(in: list) && typeBundle?.recordExpander != nil
        case #selector(expandAll(_:)): return false
        // Records don't change while work runs on every line.
        case #selector(collapseAll(_:)): return lineWork == nil && !list.expandedLines.isEmpty
        case #selector(expandRecord(_:)):
            // A blank line expands as an empty record.
            guard lineWork == nil, list.expander != nil, let line = list.selectedLine,
                  list.expandedRecord(ofLine: line) == nil else { return false }
            return hasLine(line, in: list)
        case #selector(collapseRecord(_:)):
            return lineWork == nil && list.selectedLine.flatMap(list.expandedRecord(ofLine:)) != nil
        case #selector(delete(_:)):
            return canChangeLines(in: list) && !list.tableView.selectedRowIndexes.isEmpty && window?.attachedSheet == nil
        case #selector(addRecordBelow(_:)):
            // Not while typing in a field, such as Find's, which ⌘Return is left to.
            return canChangeLines(in: list) && list.expander != nil && window?.attachedSheet == nil
                && (window?.firstResponder as? NSTextView)?.isFieldEditor != true
        case #selector(goToLine(_:)): return window?.attachedSheet == nil
        // A separator finds rows again, and Convert rewrites them, once every row is found; the header only relabels.
        case #selector(chooseSeparator(_:)), #selector(chooseOtherSeparator(_:)), #selector(convertSeparator(_:)):
            return separatorChoice != nil && canChangeLines(in: list) && !isSavingToRescan && window?.attachedSheet == nil
        case #selector(toggleFirstRowIsHeader(_:)):
            return separatorChoice != nil && lineWork == nil && window?.attachedSheet == nil
        default: return true
        }
    }

    /// View > Wrap Lines, the same setting as in Settings, for every window.
    @objc func toggleWrapLines(_ sender: Any?) { settings.wrapsLines.toggle() }

    // MARK: Go to Line

    @objc func goToLine(_ sender: Any?) {
        guard let window, window.attachedSheet == nil else { return }
        GoToLineSheet().begin(for: window) { [weak self] number in self?.go(toLine: number) }
    }

    /// Goes to a one-based file line: a row of the record list, or the start of a line in the editor,
    /// where expanded records take more than one line. Past the end, the last line.
    func go(toLine number: Int) {
        if let list = surface as? RecordListView {
            // The row holding the line, for rows that span lines, such as CSV's.
            list.select(fileLine: number - 1)
            window?.makeFirstResponder(list.focusView)
            return
        }
        guard let editor = surface as? EditorView else { return }
        let lines = editor.controller.lines
        // The first editor line at or past the file line. File lines only increase down the editor, so a binary search.
        var low = 0, high = lines.count - 1
        while low < high {
            let middle = (low + high) / 2
            if (recordEditor?.fileLine(ofEditorLine: middle) ?? middle + 1) >= number { high = middle } else { low = middle + 1 }
        }
        go(to: Diagnostic(range: NSRange(location: lines.starts[low], length: 0), message: ""))
    }
}

extension DocumentWindowController: NSToolbarItemValidation, NSMenuItemValidation {
    public func validateToolbarItem(_ item: NSToolbarItem) -> Bool { isAvailable(item.action) }

    public func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(stopLineWork(_:)) { item.title = status.stopTitle }
        if item.action == #selector(toggleWrapLines(_:)) { item.state = settings.wrapsLines ? .on : .off }
        if item.action == #selector(chooseSeparator(_:)) {
            item.state = (item.representedObject as? String)?.first.map(status.isChosen) == true ? .on : .off
        }
        if item.action == #selector(chooseOtherSeparator(_:)) { item.state = status.isChosen(nil) ? .on : .off }
        if item.action == #selector(toggleFirstRowIsHeader(_:)) {
            item.state = separatorChoice?.firstRowIsHeader == true ? .on : .off
        }
        return isAvailable(item.action)
    }
}
