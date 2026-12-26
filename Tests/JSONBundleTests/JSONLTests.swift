import Foundation
import Testing
import PlainviewKit
@testable import JSONBundle

private let jsonl = JSONLLanguage()

private func problems(_ text: String) -> [Diagnostic] { jsonl.validator?.validate(text) ?? [] }

private func format(_ text: String) throws -> String {
    try #require(jsonl.formatter).format(text, options: FormatOptions(tabWidth: 2))
}

@Suite struct JSONLTests {
    @Test func theExpanderNamesBlankLines() throws {
        let expander = try #require(JSONLLanguage().recordExpander)
        #expect(expander.blankLineWarning == "JSONL doesn't allow blank lines.")
    }

    @Test func opensJSONLAndNDJSONFiles() {
        #expect(jsonl.info.id == "jsonl")
        #expect(jsonl.info.fileExtensions == ["jsonl", "ndjson"])
        #expect(jsonl.grammar != nil)
        #expect(jsonl.recordExpander != nil)
    }

    @Test func validFilesHaveNoProblems() {
        let text = #"{"n":12345678901234567890.5,"s":"é😀\n\u00e9"}"# + "\n[1, 2]\n\"text\"\n"
        #expect(problems(text).isEmpty)
        #expect(problems("").isEmpty)
        #expect(problems("\n  \n").isEmpty)
    }

    @Test func errorsNameTheLineAndPointIntoIt() throws {
        let found = problems("{\"a\":1}\n{\"a\" 1}\n[1]")
        #expect(found.count == 1)
        let problem = try #require(found.first)
        #expect(problem.severity == .error)
        #expect(problem.message.hasPrefix("Line 2: "))
        #expect(problem.range.location == 8 + 5)
    }

    @Test func everyInvalidLineIsReported() {
        #expect(problems("x\n[1]\ny\n").count == 2)
    }

    @Test func blankLinesInTheMiddleAreWarnings() {
        let found = problems("[1]\n\n[2]\n\n")
        #expect(found.count == 1)
        #expect(found.first?.severity == .warning)
        #expect(found.first?.message.hasPrefix("Line 2: ") == true)
        #expect(found.first?.range == NSRange(location: 4, length: 1))
    }

    @Test func duplicateKeysAreWarningsOnTheirLine() {
        let found = problems("[]\n{\"a\":1,\"a\":2}")
        #expect(found.map(\.severity) == [.warning])
        #expect(found.first?.range.location == 3 + 7)
    }

    @Test func formatCompactsEveryRecordAndDropsBlankLines() throws {
        #expect(try format("{ \"a\" : [1, 2.50] }\n\n  [ ]  \n") == "{\"a\":[1,2.50]}\n[]\n")
        #expect(try format("[1]") == "[1]")
        #expect(try format("") == "")
    }

    @Test func formattingKeepsTheDataAndIsStable() throws {
        let once = try format("{\"b\": 1e5, \"a\": \"\\u00e9\"}\n\t[true, null]\r\n")
        #expect(once == "{\"b\":1e5,\"a\":\"\\u00e9\"}\n[true,null]\n")
        #expect(try format(once) == once)
    }

    @Test func formattingInvalidTextThrowsTheLine() {
        let problem = #expect(throws: Diagnostic.self) { try format("[1]\n[2,]\n") }
        #expect(problem?.message.hasPrefix("Line 2: ") == true)
        #expect(problem?.range.location == 4 + 3)
    }

    @Test func sortKeysSortsEachRecord() throws {
        let command = try #require(jsonl.commands.first { $0.id == "jsonl.sortKeys" })
        #expect(try command.run("{\"b\":1,\"a\":{\"d\":1,\"c\":2}}\n[3]\n", FormatOptions())
            == .replace("{\"a\":{\"c\":2,\"d\":1},\"b\":1}\n[3]\n"))
    }

    @Test func expandingAndCollapsingKeepTheData() throws {
        let expander = try #require(jsonl.recordExpander)
        let line = "{\"a\": [1, 12345678901234567890.0], \"b\": {}}"
        let expanded = try expander.expand(line, options: FormatOptions(tabWidth: 2))
        #expect(expanded == "{\n  \"a\": [\n    1,\n    12345678901234567890.0\n  ],\n  \"b\": {}\n}")
        #expect(try expander.collapse(expanded) == "{\"a\":[1,12345678901234567890.0],\"b\":{}}")
    }

    @Test func invalidRecordsCannotExpandOrCollapse() throws {
        let expander = try #require(jsonl.recordExpander)
        #expect(throws: Diagnostic.self) { try expander.expand("{\"a\":}", options: FormatOptions()) }
        #expect(throws: Diagnostic.self) { try expander.collapse("{\n  \"a\": \n}") }
        #expect(expander.validate("{\n  \"a\" 1\n}").first?.range.location == 8)
        #expect(expander.validate("{\n  \"a\": 1\n}").isEmpty)
    }

    @Test func lineNumbersMatchTheGutter() {
        // U+2028 is valid inside a JSON string but starts a gutter line.
        let found = problems("[\"a\u{2028}b\"]\n[1,]")
        #expect(found.count == 1)
        #expect(found.first?.message.hasPrefix("Line 3: ") == true)
        let problem = #expect(throws: Diagnostic.self) { try format("[\"a\u{2028}b\"]\n[1,]") }
        #expect(problem?.message.hasPrefix("Line 3: ") == true)
    }

    @Test func diagnosticsAreCapped() {
        let text = String(repeating: "x\n", count: 1500)
        #expect(problems(text).count == 1000)
        #expect(JSONLines.maxDiagnostics == 1000)
    }

    @Test func blankLineWarningsDoNotHideALaterError() {
        let found = problems("[1]\n" + String(repeating: "\n", count: 1200) + "{x}")
        #expect(found.filter { $0.severity == .warning }.count == JSONLines.maxDiagnostics)
        #expect(found.filter { $0.severity == .error }.count == 1)
        #expect(found.last?.severity == .error)
    }

    @Test func expanderReportsEmptyText() throws {
        let expander = try #require(jsonl.recordExpander)
        #expect(!expander.validate("  ").isEmpty)
        #expect(!expander.validate("").isEmpty)
        #expect(expander.validate("[1]").isEmpty)
    }

    @Test func formatKeepsTheFinalNewlineBeforeAWhitespaceOnlyLine() throws {
        #expect(try format("[1]\n  ") == "[1]\n")
        #expect(try format("[1]\n  \n ") == "[1]\n")
        #expect(try format("[1]") == "[1]")
        #expect(try format("") == "")
    }

    @Test func onlyJSONWhitespaceIsBlank() {
        let found = problems("[1]\n\u{00A0}\n[2]")
        #expect(found.count == 1)
        #expect(found.first?.severity == .error)
        #expect(found.first?.message.hasPrefix("Line 2: ") == true)
    }

    @Test func offsetsFollowSurrogatePairsAndCRLF() {
        #expect(problems("[\"😀\"]\n[1,]").first?.range.location == 7 + 3)
        #expect(problems("[1]\r\n[2,]").first?.range.location == 5 + 3)
    }

    @Test func offsetsIncludeLeadingWhitespace() {
        #expect(problems("[1]\n  [2,]").first?.range.location == 4 + 2 + 3)
    }

    @Test func largeNumbersSurviveFormatAndSortKeys() throws {
        #expect(try format("[ 123456789012345678901234567890.5 ]") == "[123456789012345678901234567890.5]")
        let command = try #require(jsonl.commands.first { $0.id == "jsonl.sortKeys" })
        #expect(try command.run("{\"b\":123456789012345678901234567890.5,\"a\":1}", FormatOptions())
            == .replace("{\"a\":1,\"b\":123456789012345678901234567890.5}"))
    }

    @Test func sortKeysThrowsTheLine() throws {
        let command = try #require(jsonl.commands.first { $0.id == "jsonl.sortKeys" })
        let problem = #expect(throws: Diagnostic.self) { try command.run("[1]\n[2,]\n", FormatOptions()) }
        #expect(problem?.message.hasPrefix("Line 2: ") == true)
    }

    @Test func sortKeysWorksOneLineAtATime() throws {
        let command = try #require(JSONLLanguage().commands.first { $0.id == "jsonl.sortKeys" })
        let change = try #require(command.lineChange)
        #expect(try change("{\"b\":1, \"a\":[2]}") == "{\"a\":[2],\"b\":1}")
        #expect(throws: Diagnostic.self) { try change("{bad}") }
    }
}

@Suite struct JSONLLineCheckingTests {
    @Test func blankLineMessagesMatchTheEditor() throws {
        let text = "{}\n\n{}\n"
        #expect(problems(text).map(\.message) == ["Line 2: JSONL doesn't allow blank lines."])
        var lines = LineList(file: try LineFile(data: Data(text.utf8)))
        lines.scanAll()
        let result = LineChecker(expander: try #require(jsonl.recordExpander)).check(lines)
        #expect(result.problems.map(\.diagnostic.message) == ["Line 2: JSONL doesn't allow blank lines."])
    }

    /// Uses a large stack for each line, as the JSON expander does, so a new thread per line would show.
    private struct StackExpander: RecordExpander {
        func expand(_ line: String, options: FormatOptions) throws -> String { line }
        func collapse(_ text: String) throws -> String { text }
        func validate(_ text: String) -> [Diagnostic] { (try? withLargeStack { [Diagnostic]() }) ?? [] }
    }

    @Test func checkingManyLinesUsesFewThreads() throws {
        let line = Array(#"{"id":12345,"name":"Ada","ok":true}"#.utf8) + [0x0A]
        let data = Data((0..<200_000).flatMap { _ in line })
        var lines = LineList(file: try LineFile(data: data))
        lines.scanAll()
        let start = ContinuousClock.now
        let result = LineChecker(expander: StackExpander()).check(lines)
        let elapsed = ContinuousClock.now - start
        print("Checked 200,000 lines in \(elapsed)")
        #expect(result.problems.isEmpty)
        // A thread per line takes about 4 s here; a thread per 1,000 lines well under 1 s.
        #expect(elapsed < .seconds(1))
    }

    @Test func checkingRealJSONLinesIsFast() throws {
        let line = Array(#"{"id":12345,"name":"Ada","ok":true}"#.utf8) + [0x0A]
        let data = Data((0..<200_000).flatMap { _ in line })
        var lines = LineList(file: try LineFile(data: data))
        lines.scanAll()
        let start = ContinuousClock.now
        let result = LineChecker(expander: try #require(JSONLLanguage().recordExpander)).check(lines)
        #expect(result.problems.isEmpty)
        #expect(ContinuousClock.now - start < .seconds(5))
    }
}
