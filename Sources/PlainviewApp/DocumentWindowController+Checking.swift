import AppKit
import PlainviewEditor
import PlainviewKit

/// Finding problems in the text, or line by line in the record list, showing them, and going to one.
extension DocumentWindowController {
    func scheduleValidation() {
        validation?.cancel()
        validation = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            if !Task.isCancelled { self?.validate() }
        }
    }

    func validate() {
        validation?.cancel()
        guard let validator = bundle?.validator else { return }
        let file = expandedFileText
        let text = file?.text ?? surface.textView.string
        let count = editCount
        validation = Task { [weak self] in
            let found = await Task.detached(priority: .utility) { validator.validate(text) }.value
            guard let self, !Task.isCancelled, count == self.editCount else { return }
            self.show(file.flatMap { self.recordEditor?.editorDiagnostics(found, in: $0) } ?? found)
        }
    }

    /// Checks every line of the record list in the background, showing problems as they are found.
    func checkLines(_ lines: LineList) {
        validation?.cancel()
        // With the list's expander, which keeps the type its rows were found with until they are found again.
        guard typeBundle?.recordExpander != nil, let list = surface as? RecordListView, let expander = list.expander else {
            status.isChecking = false
            return
        }
        status.isChecking = true
        let checker = LineChecker(expander: expander)
        // The document as it is now: lines changed later are checked again as they change (`recheck(lines:)`).
        let edits = source.lineEdits
        let document = LineDocument(lines: lines, edits: edits)
        // Rows after the first are checked against the header's context, such as CSV's field count; JSONL has none.
        let hasHeader = list.recordContext != nil
        let header: @Sendable (LineDocument) -> RecordContext = { document in
            guard hasHeader, document.count > 0 else { return RecordContext.none }
            return expander.context(forHeader: document.text(ofLine: 0))
        }
        validation = Task { [weak self, weak list] in
            // Only the newest result matters. The final one is yielded last, so it is never dropped.
            let results = AsyncStream<(LineChecker.Result, isFinal: Bool)>(bufferingPolicy: .bufferingNewest(1)) { continuation in
                let work = Task.detached(priority: .utility) {
                    let final = checker.check(document, header: header, isCancelled: { Task.isCancelled }) {
                        continuation.yield(($0, false))
                    }
                    if !Task.isCancelled { continuation.yield((final, true)) }
                    continuation.finish()
                }
                continuation.onTermination = { _ in work.cancel() }
            }
            for await (result, isFinal) in results {
                guard let self, let list, !Task.isCancelled, surface === list else { return }
                show(result, in: list, checked: document)
                if isFinal { status.isChecking = false }
            }
        }
    }

    /// The record list's checking, while it is the surface.
    var checkingForTesting: Task<Void, Never>? { surface is RecordListView ? validation : nil }

    /// Shows a result of checking the record list's lines, as if it had just arrived, from a check of `checked`.
    func showForTesting(_ result: LineChecker.Result, checked: LineDocument? = nil) {
        if let list = surface as? RecordListView { show(result, in: list, checked: checked) }
    }

    /// Shows problems found, without those on lines the list no longer has, as after a save of a file another program
    /// changed while the check ran. In row mode, problems found in `checked`, the document as it was when the check
    /// started, name its file lines: they are moved to the file lines their rows start on now, as a row changed since
    /// may hold more or fewer line breaks. Rows don't move while a check runs: deleting or adding rows starts another.
    func show(_ result: LineChecker.Result, in list: RecordListView, checked: LineDocument? = nil) {
        let count = source.lineEdits.count(in: list.lines)
        var result = result
        if let checked, checked.lines.scanner != nil, list.lines.scanner != nil,
           checked.lines != list.lines || checked.edits != list.edits {
            result.problems = LineMove().move(result.problems, from: FileLineIndex(checked), to: list.fileLines).problems
        }
        if let last = result.problems.last, last.line >= count {
            for problem in result.problems where problem.line >= count {
                if problem.diagnostic.severity == .error { result.errors -= 1 } else { result.warnings -= 1 }
            }
            result.problems.removeAll { $0.line >= count }
        }
        lineProblems = result.problems
        var byLine: [Int: Diagnostic] = [:]
        for problem in result.problems where byLine[problem.line]?.severity != .error {
            byLine[problem.line] = problem.diagnostic
        }
        list.problems = byLine
        status.diagnostics = result.problems.map(\.diagnostic)
        status.totalProblems = result.errors + result.warnings
        // The check reads the document as it was when it started: lines changed since, or saved from records after it
        // started, are checked again.
        recheck(lines: recheckedLines.sorted())
    }

    /// Checks changed lines of the list again, as they are now, replacing their problems and adjusting the count.
    /// A blank line gets the blank line warning when a record follows it, as in the check of the file. Only the changed
    /// lines are checked: blank lines before one that became blank or stopped being so keep what the check found.
    func recheck(lines changed: [Int]) {
        guard !changed.isEmpty, typeBundle?.recordExpander != nil, let list = surface as? RecordListView,
              let expander = list.expander,
              let lines = source.lines else { return }
        recheckedLines.formUnion(changed)
        // Until the check has counted, its result brings these in (`show(_:in:)`).
        guard let total = status.totalProblems else { return }
        var problems = lineProblems
        var count = total
        var byLine = list.problems
        let lineCount = min(source.lineEdits.count(in: lines), source.lineEdits.count(in: list.lines))
        let checker = LineChecker(expander: expander)
        let document = LineDocument(lines: lines, edits: source.lineEdits)
        // The list's file lines, when it shows this document, as it does but while a save or a scan catches up.
        let index = list.lines == lines && list.edits == source.lineEdits ? list.fileLines : nil
        for line in changed where line < lineCount {
            // As the check of the file finds them, against the header's context.
            let found = checker.problems(inLine: line, of: document, header: listHeader, index: index) {
                recordFollows(line, in: document, checker: checker)
            }
            // The problems are in line order.
            var start = 0, end = problems.count
            while start < end {
                let middle = (start + end) / 2
                if problems[middle].line < line { start = middle + 1 } else { end = middle }
            }
            end = problems[start...].firstIndex { $0.line > line } ?? problems.endIndex
            count += found.count - (end - start)
            problems.replaceSubrange(start..<end, with: found)
            byLine[line] = found.first { $0.diagnostic.severity == .error }?.diagnostic ?? found.first?.diagnostic
        }
        lineProblems = problems
        list.problems = byLine
        status.diagnostics = problems.map(\.diagnostic)
        status.totalProblems = max(0, count)
    }

    /// Whether a line that isn't blank, as the bundle says, comes after `line` in `document`, or the lines found so far
    /// end before the file does.
    private func recordFollows(_ line: Int, in document: LineDocument, checker: LineChecker) -> Bool {
        var next = line + 1
        let count = document.count
        while next < count {
            if !checker.isBlank(line: next, of: document) { return true }
            next += 1
        }
        return !document.lines.isComplete
    }

    func show(_ diagnostics: [Diagnostic]) {
        status.diagnostics = diagnostics
        (surface as? EditorView)?.controller.diagnostics = diagnostics
    }

    func showFirstProblem() {
        if let list = surface as? RecordListView {
            guard let first = lineProblems.first(where: { $0.diagnostic.severity == .error }) ?? lineProblems.first else { return }
            list.select(line: first.line)
            window?.makeFirstResponder(surface.focusView)
            return
        }
        guard let problems = status.diagnostics else { return }
        if let first = problems.first(where: { $0.severity == .error }) ?? problems.first { go(to: first) }
    }

    func go(to problem: Diagnostic) {
        let length = surface.textView.string.utf16.count
        let start = min(problem.range.location, length)
        let range = NSRange(location: start, length: min(problem.range.length, length - start))
        (surface as? EditorView)?.controller.reveal(range)
        surface.textView.setSelectedRange(range)
        surface.textView.scrollRangeToVisible(range)
        window?.makeFirstResponder(surface.focusView)
    }
}
