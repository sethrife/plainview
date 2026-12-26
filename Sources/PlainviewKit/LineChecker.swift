import Foundation

/// A problem on one line of a `LineList`. The range is in the line's text; the message starts with "Line N:".
public struct LineProblem: Sendable, Equatable {
    public let line: Int
    public let diagnostic: Diagnostic

    public init(line: Int, diagnostic: Diagnostic) {
        self.line = line
        self.diagnostic = diagnostic
    }
}

extension LineProblem {
    /// The same problem on another line, its message naming that line.
    public func moved(to line: Int) -> LineProblem {
        let prefix = "Line \(self.line + 1): "
        let message = diagnostic.message.hasPrefix(prefix)
            ? String(diagnostic.message.dropFirst(prefix.count)) : diagnostic.message
        return LineProblem(line: line, diagnostic: Diagnostic(range: diagnostic.range, severity: diagnostic.severity,
                                                              message: "Line \(line + 1): \(message)"))
    }
}

/// Checks every line of a document, a `LineList` read through its `LineEdits`, with a bundle's `RecordExpander`, for
/// a list too large to check as one text.
public struct LineChecker: Sendable {
    /// The most errors, and separately the most warnings, kept, as in the editor.
    public static let maxEach = 1000

    public struct Result: Sendable, Equatable {
        /// In line order, with at most `maxEach` errors and `maxEach` warnings.
        public var problems: [LineProblem] = []
        /// Every error and warning found, including those not kept.
        public var errors = 0
        public var warnings = 0

        public init(problems: [LineProblem] = [], errors: Int = 0, warnings: Int = 0) {
            self.problems = problems
            self.errors = errors
            self.warnings = warnings
        }
    }

    public let expander: any RecordExpander

    public init(expander: any RecordExpander) { self.expander = expander }

    /// Whether a line is blank: JSON whitespace only (spaces, tabs and carriage returns, as a line holds no line feed),
    /// or nothing. A blank line holds no record: it isn't checked as one, and the record list expands it as an empty
    /// record, with no ▸ button on its row. The checker, the record list and its menus all decide so here.
    public static func isBlank(_ text: String) -> Bool {
        text.utf8.allSatisfy { $0 == 0x20 || $0 == 0x09 || $0 == 0x0D }
    }

    /// The problem a blank line has before a record, as the checker reports it, with `warning` the expander's
    /// `blankLineWarning`, before "Line N:" is put in front.
    public static func blankLineProblem(_ text: String, warning: String) -> Diagnostic {
        Diagnostic(range: NSRange(location: 0, length: max(1, text.utf16.count)), severity: .warning, message: warning)
    }

    /// Checks the document's lines in order. Expects a complete list: blank lines at the end of it are treated as the
    /// end of the file, so they don't warn. `progress` gets the result so far every `every` lines;
    /// `isCancelled` is asked every 1,000 lines. Both are called on the calling thread, so `Task.isCancelled` works,
    /// while the lines between are checked on a large stack.
    public func check(_ document: LineDocument, every: Int = 20_000, isCancelled: () -> Bool = { false },
                      progress: ((Result) -> Void)? = nil) -> Result {
        precondition(every > 0, "Report progress every one line or more.")
        let state = State(document: document, expander: expander)
        var line = 0
        let count = document.count
        while line < count {
            if line % 1000 == 0, isCancelled() { break }
            if line > 0, line % every == 0 { progress?(state.result) }
            // Up to the next line where one of the above is due.
            let end = min(count, (line / 1000 + 1) * 1000, (line / every + 1) * every)
            let first = line
            try? withLargeStack { for line in first..<end { state.check(line) } }
            line = end
        }
        return state.result
    }

    /// Checks a file with no changes.
    public func check(_ lines: LineList, every: Int = 20_000, isCancelled: () -> Bool = { false },
                      progress: ((Result) -> Void)? = nil) -> Result {
        check(LineDocument(lines: lines), every: every, isCancelled: isCancelled, progress: progress)
    }

    /// The result so far, and what checking the next line needs to know. Safe to share because `withLargeStack`
    /// waits for the work it runs, so only one thread uses it at a time.
    private final class State: @unchecked Sendable {
        let document: LineDocument
        let expander: any RecordExpander
        let blankLineWarning: String?
        var result = Result()
        /// The start of the blank lines since the last record. They are only a problem once a record follows them.
        var blankStart: Int?

        init(document: LineDocument, expander: any RecordExpander) {
            self.document = document
            self.expander = expander
            blankLineWarning = expander.blankLineWarning
        }

        func add(_ problem: Diagnostic, line: Int) {
            if problem.severity == .error { result.errors += 1 } else { result.warnings += 1 }
            let kept = problem.severity == .error ? result.errors : result.warnings
            guard kept <= LineChecker.maxEach else { return }
            result.problems.append(LineProblem(line: line, diagnostic: Diagnostic(
                range: problem.range, severity: problem.severity, message: "Line \(line + 1): \(problem.message)")))
        }

        func check(_ line: Int) {
            let text = document.text(ofLine: line)
            if LineChecker.isBlank(text) {
                if blankStart == nil, blankLineWarning != nil { blankStart = line }
                return
            }
            if let start = blankStart, let warning = blankLineWarning {
                let kept = start..<min(line, start + max(0, LineChecker.maxEach - result.warnings))
                for blank in kept { add(LineChecker.blankLineProblem(document.text(ofLine: blank), warning: warning), line: blank) }
                result.warnings += line - kept.upperBound
                blankStart = nil
            }
            for problem in expander.validate(text) { add(problem, line: line) }
        }
    }
}
