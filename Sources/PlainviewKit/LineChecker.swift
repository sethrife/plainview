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

/// Checks every line of a `LineList` with a bundle's `RecordExpander`, for a list too large to check as one text.
public struct LineChecker: Sendable {
    /// The most errors, and separately the most warnings, kept, as in the editor.
    public static let maxEach = 1000

    public struct Result: Sendable, Equatable {
        /// In line order, with at most `maxEach` errors and `maxEach` warnings.
        public var problems: [LineProblem] = []
        /// Every error and warning found, including those not kept.
        public var errors = 0
        public var warnings = 0
    }

    public let expander: any RecordExpander

    public init(expander: any RecordExpander) { self.expander = expander }

    /// Checks lines in order. `progress` gets the result so far every `every` lines;
    /// `isCancelled` is asked every 1,000 lines.
    public func check(_ lines: LineList, every: Int = 20_000, isCancelled: () -> Bool = { false },
                      progress: ((Result) -> Void)? = nil) -> Result {
        var result = Result()
        // Blank lines are only a problem once a record follows them.
        var blanks: [Int] = []
        func add(_ problem: Diagnostic, line: Int) {
            if problem.severity == .error { result.errors += 1 } else { result.warnings += 1 }
            let kept = problem.severity == .error ? result.errors : result.warnings
            guard kept <= Self.maxEach else { return }
            result.problems.append(LineProblem(line: line, diagnostic: Diagnostic(
                range: problem.range, severity: problem.severity, message: "Line \(line + 1): \(problem.message)")))
        }
        for line in 0..<lines.count {
            if line % 1000 == 0, isCancelled() { break }
            if line > 0, line % every == 0 { progress?(result) }
            let text = lines.text(ofLine: line)
            if text.utf8.allSatisfy({ $0 == 0x20 || $0 == 0x09 || $0 == 0x0D }) {
                blanks.append(line)
                continue
            }
            if let warning = expander.blankLineWarning {
                for blank in blanks {
                    let length = max(1, lines.text(ofLine: blank).utf16.count)
                    add(Diagnostic(range: NSRange(location: 0, length: length), severity: .warning, message: warning), line: blank)
                }
            }
            blanks.removeAll()
            for problem in expander.validate(text) { add(problem, line: line) }
        }
        return result
    }
}
