import Foundation
import Testing
import PlainviewKit
@testable import JSONBundle

private let jsonl = JSONLLanguage()

private func problems(_ text: String) -> [Diagnostic] { jsonl.validator?.validate(text) ?? [] }

private func format(_ text: String) throws -> String {
    try #require(jsonl.formatter).format(text, options: FormatOptions(tabWidth: 2))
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

@Test func jsonlFormattingKeepsTheDataAndIsStable() throws {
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
