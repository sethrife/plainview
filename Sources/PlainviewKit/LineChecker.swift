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

    /// The same problem on row `line` of the document `after` indexes, moved there from its row of the document
    /// `before` indexes, such as after rows were deleted or added. In row mode its message's file line moves as far as
    /// its row's first file line did (`moved(to:fileLine:newFileLine:)`); without a scanner, as `moved(to:)`, and a
    /// problem that stays on its line stays as it is.
    public func moved(to line: Int, from before: FileLineIndex, to after: FileLineIndex) -> LineProblem {
        guard before.isRowMode || after.isRowMode else { return line == self.line ? self : moved(to: line) }
        return moved(to: line, fileLine: before.fileLine(ofLine: self.line), newFileLine: after.fileLine(ofLine: line))
    }

    /// The same problem on row `line`, whose first file line was `fileLine` and is now `newFileLine`, from 0: the
    /// file line its message names ("Line N: …") moves as far, so a problem past a line break inside its row stays on
    /// that line of the row. A message that names no line is given the row's first.
    public func moved(to line: Int, fileLine: Int, newFileLine: Int) -> LineProblem {
        let message: String
        if let (number, rest) = Self.numberedLine(diagnostic.message) {
            message = "Line \(number + newFileLine - fileLine): \(rest)"
        } else {
            message = "Line \(newFileLine + 1): \(diagnostic.message)"
        }
        return LineProblem(line: line, diagnostic: Diagnostic(range: diagnostic.range, severity: diagnostic.severity,
                                                              message: message))
    }

    /// The line number a message starts with ("Line 12: …"), and the rest after ": ", or nil when it names none.
    public static func numberedLine(_ message: String) -> (Int, Substring)? {
        guard message.hasPrefix("Line ") else { return nil }
        let rest = message.dropFirst(5)
        let digits = rest.prefix { $0.isASCII && $0.isNumber }
        guard !digits.isEmpty, let number = Int(digits), rest.dropFirst(digits.count).hasPrefix(": ") else { return nil }
        return (number, rest.dropFirst(digits.count + 2))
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
    /// record, with no ▸ button on its row. This is the default of `RecordExpander.isBlankRow(_:)`, which the checker
    /// asks; a bundle such as CSV can decide otherwise.
    public static func isBlank(_ text: String) -> Bool {
        text.utf8.allSatisfy { $0 == 0x20 || $0 == 0x09 || $0 == 0x0D }
    }

    /// The problem a blank line has before a record, as the checker reports it, with `warning` the expander's
    /// `blankLineWarning`, before "Line N:" is put in front.
    public static func blankLineProblem(_ text: String, warning: String) -> Diagnostic {
        Diagnostic(range: NSRange(location: 0, length: max(1, text.utf16.count)), severity: .warning, message: warning)
    }

    /// Checks the document's lines in order, each with `RecordExpander.checkRow(_:context:)`: the first with no
    /// context, the rest with `header`'s, which is asked once, before checking. Blank lines are the ones
    /// `RecordExpander.isBlankRow(_:)` calls so. Expects a complete list: blank lines at the end of it are treated as the
    /// end of the file, so they don't warn. Each message names the file line its problem is on, which in row mode
    /// (`LineList.scanner`) counts the line breaks inside rows; without a scanner, the line itself.
    /// Rows are checked as `problems(inLine:of:header:index:recordFollows:)` checks one, and in row mode file lines are
    /// looked up in one `FileLineIndex`, made before checking.
    /// `progress` gets the result so far every `every` lines;
    /// `isCancelled` is asked every 1,000 lines. Both are called on the calling thread, so `Task.isCancelled` works,
    /// while the lines between are checked on a large stack.
    public func check(_ document: LineDocument, header: (LineDocument) -> RecordContext = { _ in .none },
                      every: Int = 20_000, isCancelled: () -> Bool = { false },
                      progress: ((Result) -> Void)? = nil) -> Result {
        precondition(every > 0, "Report progress every one line or more.")
        let state = State(document: document, expander: expander, header: header(document))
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
    public func check(_ lines: LineList, header: (LineDocument) -> RecordContext = { _ in .none },
                      every: Int = 20_000, isCancelled: () -> Bool = { false },
                      progress: ((Result) -> Void)? = nil) -> Result {
        check(LineDocument(lines: lines), header: header, every: every, isCancelled: isCancelled, progress: progress)
    }

    /// Whether a row of the document is blank, as the bundle says (`RecordExpander.isBlankRow(_:)`): blank rows hold no
    /// record, and before a record they get the blank row warning, if the bundle has one.
    public func isBlank(line: Int, of document: LineDocument) -> Bool {
        expander.isBlankRow(document.text(ofLine: line))
    }

    /// The problems that checking the whole document (`check(_:header:every:isCancelled:progress:)`) finds in one row,
    /// for checking a row again once it changes: `header` is the context of every row after the first, the one
    /// `check` asks for, and `index`, when given, a `FileLineIndex` of this document, to look up the file line its
    /// messages name; without one, the document walks its changes for it. A blank row gets the blank row warning when
    /// `recordFollows` says a row that isn't blank (`isBlank(line:of:)`) comes after it, and the bundle has the
    /// warning. Whatever the row, the problems aren't capped at `maxEach`, as only a whole check counts them.
    public func problems(inLine line: Int, of document: LineDocument, header: RecordContext, index: FileLineIndex?,
                         recordFollows: () -> Bool) -> [LineProblem] {
        let text = document.text(ofLine: line)
        guard let problems = rowProblems(text, inLine: line, header: header) else {
            guard let warning = expander.blankLineWarning, recordFollows() else { return [] }
            return [Self.problem(Self.blankLineProblem(text, warning: warning), inLine: line, text: nil,
                                 of: document, index: index)]
        }
        return problems.map { Self.problem($0, inLine: line, text: text, of: document, index: index) }
    }

    /// The problems the bundle finds in a row's text, or nil when it is blank: the first row is checked with no
    /// context, the rest with `header`.
    func rowProblems(_ text: String, inLine line: Int, header: RecordContext) -> [Diagnostic]? {
        guard !expander.isBlankRow(text) else { return nil }
        return expander.checkRow(text, context: line == 0 ? .none : header)
    }

    /// A problem in row `line`, whose text is `text` when the problem may be past a line break in it, its message
    /// starting "Line N: " with the file line it is on: in row mode (`LineList.scanner`), counting the line breaks in
    /// the rows before and in its own row before it; without a scanner, the row.
    static func problem(_ problem: Diagnostic, inLine line: Int, text: String?, of document: LineDocument,
                        index: FileLineIndex?) -> LineProblem {
        var fileLine = line
        if document.lines.scanner != nil {
            fileLine = index?.fileLine(ofLine: line) ?? document.fileLine(ofLine: line)
            if let text { fileLine += LineBreakCount.before(problem.range.location, in: text) }
        }
        return LineProblem(line: line, diagnostic: Diagnostic(range: problem.range, severity: problem.severity,
                                                              message: "Line \(fileLine + 1): \(problem.message)"))
    }

    /// The result so far, and what checking the next line needs to know. Safe to share because `withLargeStack`
    /// waits for the work it runs, so only one thread uses it at a time.
    private final class State: @unchecked Sendable {
        let document: LineDocument
        let checker: LineChecker
        let blankLineWarning: String?
        /// The context of every line after the first.
        let header: RecordContext
        /// In row mode, where rows can hold line breaks, which then move a problem's file line down: the file lines of
        /// the document's rows.
        let index: FileLineIndex?
        var result = Result()
        /// The start of the blank lines since the last record. They are only a problem once a record follows them.
        var blankStart: Int?

        init(document: LineDocument, expander: any RecordExpander, header: RecordContext) {
            self.document = document
            checker = LineChecker(expander: expander)
            self.header = header
            index = document.lines.scanner != nil ? FileLineIndex(document) : nil
            blankLineWarning = expander.blankLineWarning
        }

        /// Adds a problem in line `line`, whose text is `text` when the problem may be past a line break in it.
        func add(_ problem: Diagnostic, line: Int, text: String? = nil) {
            if problem.severity == .error { result.errors += 1 } else { result.warnings += 1 }
            let kept = problem.severity == .error ? result.errors : result.warnings
            guard kept <= LineChecker.maxEach else { return }
            result.problems.append(LineChecker.problem(problem, inLine: line, text: text, of: document, index: index))
        }

        /// Checks a row as `LineChecker.problems(inLine:of:header:index:recordFollows:)` does, counting problems past
        /// the cap without writing their messages, and warning about blank rows once a record follows them.
        func check(_ line: Int) {
            let text = document.text(ofLine: line)
            guard let problems = checker.rowProblems(text, inLine: line, header: header) else {
                if blankStart == nil, blankLineWarning != nil { blankStart = line }
                return
            }
            if let start = blankStart, let warning = blankLineWarning {
                let kept = start..<min(line, start + max(0, LineChecker.maxEach - result.warnings))
                for blank in kept { add(LineChecker.blankLineProblem(document.text(ofLine: blank), warning: warning), line: blank) }
                result.warnings += line - kept.upperBound
                blankStart = nil
            }
            for problem in problems { add(problem, line: line, text: text) }
        }
    }
}
