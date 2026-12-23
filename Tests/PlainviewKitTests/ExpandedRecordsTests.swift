import Foundation
import Testing
import PlainviewKit

/// Stands in for JSON: text with "!" is invalid, and collapsing removes all spacing.
private func collapse(_ text: String) throws -> String {
    if text.contains("!") { throw Diagnostic(range: NSRange(location: 0, length: 1), message: "Invalid.") }
    return text.filter { !$0.isWhitespace }
}

private let file = "{a}\n{b}\n{c}\n"
/// `file` with its second line, at offset 4, expanded into 7 characters.
private let editor = "{a}\n{\n  b\n}\n{c}\n"

private func expanded(original: String = "{b}") -> ExpandedRecords {
    var records = ExpandedRecords()
    records.add(range: NSRange(location: 4, length: 7), original: original)
    return records
}

/// Edits `text` and tells `records`, as the text view would.
private func edit(_ text: inout String, _ records: inout ExpandedRecords, _ range: NSRange, _ replacement: String) {
    text = (text as NSString).replacingCharacters(in: range, with: replacement)
    records.applyEdit(editedRange: NSRange(location: range.location, length: replacement.utf16.count),
                      delta: replacement.utf16.count - range.length)
}

private func fileText(_ text: String, _ records: ExpandedRecords) -> String {
    records.fileText(of: text, collapse: collapse).text
}

@Test func anUnchangedRecordGivesBackItsOriginalLine() {
    #expect(fileText(editor, expanded()) == file)
    #expect(fileText(editor, expanded(original: "{ b }")) == "{a}\n{ b }\n{c}\n")
}

@Test func aChangedRecordIsCollapsed() throws {
    var (text, records) = (editor, expanded())
    edit(&text, &records, NSRange(location: 9, length: 0), "x")
    #expect(text == "{a}\n{\n  bx\n}\n{c}\n")
    let record = try #require(records.records.first)
    #expect(record.isChanged)
    #expect(record.range == NSRange(location: 4, length: 8))
    #expect(fileText(text, records) == "{a}\n{bx}\n{c}\n")
}

@Test func anInvalidRecordHasItsLinesJoined() {
    var (text, records) = (editor, expanded())
    edit(&text, &records, NSRange(location: 9, length: 0), "!")
    #expect(fileText(text, records) == "{a}\n{ b! }\n{c}\n")
}

@Test func editsOutsideARecordMoveItOrLeaveIt() throws {
    var (text, records) = (editor, expanded())
    edit(&text, &records, NSRange(location: 0, length: 0), "zz")
    #expect(records.records.first?.range == NSRange(location: 6, length: 7))
    edit(&text, &records, NSRange(location: 6, length: 0), "x")
    #expect(records.records.first?.range == NSRange(location: 7, length: 7))
    edit(&text, &records, NSRange(location: 14, length: 0), "y")
    #expect(records.records.first?.range == NSRange(location: 7, length: 7))
    #expect(records.records.first?.isChanged == false)
    #expect(fileText(text, records) == "zz{a}\nx{b}y\n{c}\n")
}

@Test func anEditAcrossTheEdgeStretchesTheRecord() throws {
    var (text, records) = (editor, expanded())
    edit(&text, &records, NSRange(location: 2, length: 4), "")
    #expect(text == "{a  b\n}\n{c}\n")
    let record = try #require(records.records.first)
    #expect(record.range == NSRange(location: 2, length: 5))
    #expect(record.isChanged)
    #expect(fileText(text, records) == "{ab}\n{c}\n")
}

@Test func anEditAcrossTwoRecordsMergesThem() throws {
    var text = "{\n a\n}\n{\n b\n}"
    var records = ExpandedRecords()
    records.add(range: NSRange(location: 0, length: 6), original: "{a}")
    records.add(range: NSRange(location: 7, length: 6), original: "{b}")
    edit(&text, &records, NSRange(location: 4, length: 5), "")
    #expect(text == "{\n a b\n}")
    #expect(records.records.count == 1)
    #expect(records.records.first?.range == NSRange(location: 0, length: 8))
    #expect(records.records.first?.isChanged == true)
}

@Test func deletingARecordsTextRemovesIt() {
    var (text, records) = (editor, expanded())
    edit(&text, &records, NSRange(location: 4, length: 7), "")
    #expect(records.isEmpty)
    #expect(fileText(text, records) == text)
}

@Test func atMostTenRecords() {
    var records = ExpandedRecords()
    for index in 0..<10 {
        let added = records.add(range: NSRange(location: index * 10, length: 5), original: "x")
        #expect(added)
    }
    #expect(records.isFull)
    let addedPastLimit = records.add(range: NSRange(location: 200, length: 5), original: "x")
    #expect(!addedPastLimit)
    #expect(records.records.count == 10)
}

@Test func findsTheRecordAtAnOffset() {
    let records = expanded()
    #expect(records.record(containing: 4) != nil)
    #expect(records.record(containing: 11) != nil)
    #expect(records.record(containing: 3) == nil)
    #expect(records.record(containing: 12) == nil)
}

@Test func editorLinesMapToFileLines() {
    let records = expanded()
    let lines = LineIndex(editor)
    let mapped = (0..<lines.count).map { records.fileLine(ofEditorLine: $0, lines: lines) }
    #expect(mapped.map(\.line) == [0, 1, 1, 1, 2, 3])
    #expect(mapped.map(\.isFirst) == [true, true, false, false, true, true])
}

@Test func offsetsAndProblemsMapBetweenTheTexts() {
    let mapped = expanded().fileText(of: editor, collapse: collapse)
    #expect(mapped.editorOffset(ofFileOffset: 8) == 12)
    #expect(mapped.editorOffset(ofFileOffset: 5) == 4)
    #expect(mapped.editorOffset(ofFileOffset: 1) == 1)
    #expect(mapped.fileOffset(ofEditorOffset: 12) == 8)
    #expect(mapped.fileOffset(ofEditorOffset: 8) == 4)
    let problems = [Diagnostic(range: NSRange(location: 5, length: 1), message: "In the record."),
                    Diagnostic(range: NSRange(location: 9, length: 1), severity: .warning, message: "After it.")]
    #expect(mapped.editorDiagnostics(problems) == [
        Diagnostic(range: NSRange(location: 13, length: 1), severity: .warning, message: "After it."),
    ])
}

@Test func joinedTrimsAndDropsEmptyLines() {
    #expect(ExpandedRecords.joined("{\n  \"a\": 1,\n\n  x\n}") == "{ \"a\": 1, x }")
}
