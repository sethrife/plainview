import Foundation
import Testing
@testable import PlainviewKit

/// Valid when a line starts with "{". Warns about "!".
private struct FakeExpander: RecordExpander {
    var blankLineWarning: String? { "No blank lines." }
    func expand(_ line: String, options: FormatOptions) throws -> String { line }
    func collapse(_ text: String) throws -> String { text }
    func validate(_ text: String) -> [Diagnostic] {
        var found: [Diagnostic] = []
        if !text.hasPrefix("{") { found.append(Diagnostic(range: NSRange(location: 0, length: 1), message: "Expected {.")) }
        if let bang = text.firstIndex(of: "!") {
            found.append(Diagnostic(range: NSRange(location: text.utf16.distance(from: text.startIndex, to: bang), length: 1),
                                    severity: .warning, message: "Bang."))
        }
        return found
    }
}

/// Rows must hold an even number of "x"; only an empty row is blank.
private struct EvenXExpander: RecordExpander {
    func expand(_ line: String, options: FormatOptions) throws -> String { line }
    func collapse(_ text: String) throws -> String { text }
    func validate(_ text: String) -> [Diagnostic] { [] }
    func checkRow(_ row: String, context: RecordContext) -> [Diagnostic] {
        let count = row.filter { $0 == "x" }.count
        guard count % 2 == 1, let at = row.utf16.lastIndex(of: 0x78) else { return [] }
        let offset = row.utf16.distance(from: row.utf16.startIndex, to: at)
        return [Diagnostic(range: NSRange(location: offset, length: 1), severity: .error,
                           message: "Odd x (\(context.labels?.count ?? 0) labels).")]
    }
    func isBlankRow(_ text: String) -> Bool { text.isEmpty }
    var blankLineWarning: String? { "Blank row." }
    func context(forHeader header: String) -> RecordContext { RecordContext(labels: header.components(separatedBy: "|")) }
}

struct LineCheckerTests {
    func check(_ text: String, every: Int = 20_000, progress: ((LineChecker.Result) -> Void)? = nil) throws -> LineChecker.Result {
        var lines = LineList(file: try LineFile(data: Data(text.utf8)))
        lines.scanAll()
        return LineChecker(expander: FakeExpander()).check(lines, every: every, progress: progress)
    }

    @Test func checksTheDocumentAsItIsNow() throws {
        var list = LineList(file: try LineFile(data: Data("{}\nx\n{}\n".utf8)))
        list.scanAll()
        var edits = LineEdits()
        edits.delete(1..<2)
        edits.insert(["y"], at: 0)
        let result = LineChecker(expander: FakeExpander()).check(LineDocument(lines: list, edits: edits))
        #expect(result.problems.map(\.line) == [0])
        #expect(result.problems.first?.diagnostic.message.hasPrefix("Line 1: ") == true)
    }

    @Test func checksLinesAddedPastTheFilesEnd() throws {
        var list = LineList(file: try LineFile(data: Data("{}\n{}\n".utf8)))
        list.scanAll()
        var edits = LineEdits()
        edits.insert(["{}", "x"], at: 2)
        let result = LineChecker(expander: FakeExpander()).check(LineDocument(lines: list, edits: edits))
        #expect(result.problems.map(\.line) == [3])
        #expect(result.problems.first?.diagnostic.message == "Line 4: Expected {.")
    }

    @Test func aProblemMovesWithItsLine() {
        let problem = LineProblem(line: 4, diagnostic: Diagnostic(range: NSRange(location: 1, length: 2), message: "Line 5: Bad"))
        let moved = problem.moved(to: 9)
        #expect(moved.line == 9 && moved.diagnostic.message == "Line 10: Bad" && moved.diagnostic.range == problem.diagnostic.range)
    }

    @Test func problemsNameTheirLine() throws {
        let result = try check("{}\nx\n{!}\n")
        #expect(result.problems == [
            LineProblem(line: 1, diagnostic: Diagnostic(range: NSRange(location: 0, length: 1), message: "Line 2: Expected {.")),
            LineProblem(line: 2, diagnostic: Diagnostic(range: NSRange(location: 1, length: 1), severity: .warning, message: "Line 3: Bang.")),
        ])
        #expect(result.errors == 1)
        #expect(result.warnings == 1)
    }

    @Test func blankLinesBetweenRecordsWarn() throws {
        let result = try check("{}\n\n  \n{}\n\n")
        #expect(result.problems.map(\.line) == [1, 2])
        #expect(result.problems.map(\.diagnostic.message) == ["Line 2: No blank lines.", "Line 3: No blank lines."])
        #expect(result.problems.allSatisfy { $0.diagnostic.severity == .warning })
    }

    @Test func blankLinesAtTheEndDoNotWarn() throws {
        #expect(try check("{}\n\n\n").problems.isEmpty)
    }

    @Test func eachKindIsCappedButCounted() throws {
        let text = String(repeating: "x!\n", count: LineChecker.maxEach + 5)
        let result = try check(text)
        #expect(result.errors == LineChecker.maxEach + 5)
        #expect(result.warnings == LineChecker.maxEach + 5)
        #expect(result.problems.count == 2 * LineChecker.maxEach)
    }

    @Test func progressIsReported() throws {
        var reports: [Int] = []
        _ = try check(String(repeating: "x\n", count: 25), every: 10) { reports.append($0.errors) }
        #expect(reports == [10, 20])
    }

    @Test func checkingStopsWhenCancelled() throws {
        var lines = LineList(file: try LineFile(data: Data(String(repeating: "x\n", count: 5000).utf8)))
        lines.scanAll()
        var asked = 0
        let result = LineChecker(expander: FakeExpander()).check(lines, isCancelled: {
            asked += 1
            return asked == 3
        })
        #expect(asked == 3)
        #expect(result.errors == 2000)   // asked before lines 0, 1,000 and 2,000
    }
}

extension LineCheckerTests {
    @Test func taskCancellationIsSeen() async throws {
        var lines = LineList(file: try LineFile(data: Data(String(repeating: "x\n", count: 5000).utf8)))
        lines.scanAll()
        let result = await Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return LineChecker(expander: FakeExpander()).check(lines, isCancelled: { Task.isCancelled })
        }.value
        #expect(result.errors == 0)
    }
}

/// `FakeExpander` without a blank-line warning.
private struct BlankFriendlyExpander: RecordExpander {
    func expand(_ line: String, options: FormatOptions) throws -> String { line }
    func collapse(_ text: String) throws -> String { text }
    func validate(_ text: String) -> [Diagnostic] { FakeExpander().validate(text) }
}

extension LineCheckerTests {
    @Test func longBlankRunsAreCappedButCounted() throws {
        let result = try check("{}\n" + String(repeating: "\n", count: LineChecker.maxEach + 50) + "{}\n")
        #expect(result.warnings == LineChecker.maxEach + 50)
        #expect(result.problems.count == LineChecker.maxEach)
        #expect(result.problems.first?.line == 1)
        #expect(result.problems.last?.line == LineChecker.maxEach)
    }

    @Test func blankRunsFillWhatIsLeftOfTheCap() throws {
        let result = try check(String(repeating: "{!}\n", count: LineChecker.maxEach - 2) + " \n\t\n\n\n\n{}\n")
        #expect(result.warnings == LineChecker.maxEach + 3)
        #expect(result.problems.count == LineChecker.maxEach)
        let blanks = result.problems.suffix(2)
        #expect(blanks.map(\.line) == [LineChecker.maxEach - 2, LineChecker.maxEach - 1])
        #expect(blanks.map(\.diagnostic.range.length) == [1, 1])
    }

    @Test func blankLinesAreFineWithoutAWarning() throws {
        var lines = LineList(file: try LineFile(data: Data("{}\n\n  \n{}\n".utf8)))
        lines.scanAll()
        let result = LineChecker(expander: BlankFriendlyExpander()).check(lines)
        #expect(result == LineChecker.Result())
    }

    @Test func problemsNameTheFileLineTheyAreOn() throws {
        var list = LineList(file: try LineFile(data: Data("h|i\na\\\nbx\n\n  \nx\n".utf8)), scanner: BackslashScanner())
        list.scanAll()
        let result = LineChecker(expander: EvenXExpander()).check(list, header: { _ in RecordContext(labels: ["h", "i"]) })
        #expect(result.problems.map(\.diagnostic.message) == [
            "Line 3: Odd x (2 labels).",   // row 1 starts on line 2; its x is on line 3
            "Line 4: Blank row.",          // the empty row; "  " is a record for this expander
            "Line 6: Odd x (2 labels).",
        ])
        #expect(result.problems.map(\.line) == [1, 2, 4])
    }

    @Test func fileLinesCountTheLineBreaksInChangedRows() throws {
        var list = LineList(file: try LineFile(data: Data("h\nx\nx\n".utf8)), scanner: BackslashScanner())
        list.scanAll()
        var edits = LineEdits()
        edits.insert(["a\\\nb\\\nc"], at: 1, mayHoldLineBreaks: true)   // lines 2–4
        edits.replace(line: 2, with: "p\\\nx", original: "x", mayHoldLineBreaks: true)   // lines 5–6, its x on line 6
        let result = LineChecker(expander: EvenXExpander()).check(LineDocument(lines: list, edits: edits))
        #expect(result.problems.map(\.diagnostic.message) == ["Line 6: Odd x (0 labels).", "Line 7: Odd x (0 labels)."])
        #expect(result.problems.map(\.line) == [2, 3])
    }

    @Test func theHeaderRowIsCheckedWithoutContext() throws {
        var list = LineList(file: try LineFile(data: Data("x\nx\n".utf8)), scanner: BackslashScanner())
        list.scanAll()
        let result = LineChecker(expander: EvenXExpander()).check(list, header: { _ in RecordContext(labels: ["h"]) })
        #expect(result.problems.map(\.diagnostic.message) == ["Line 1: Odd x (0 labels).", "Line 2: Odd x (1 labels)."])
    }
}

extension LineCheckerTests {
    @Test func reportingEveryZeroLinesIsAMistake() async {
        await #expect(processExitsWith: .failure) {
            var lines = LineList(file: try LineFile(data: Data("x\n".utf8)))
            lines.scanAll()
            _ = LineChecker(expander: FakeExpander()).check(lines, every: 0)
        }
    }
}
