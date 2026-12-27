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
                      delta: replacement.utf16.count - range.length, in: text as NSString)
}

private func fileText(_ text: String, _ records: ExpandedRecords) -> String {
    records.fileText(of: text, collapse: collapse).text
}

@Test func anUnchangedRecordGivesBackItsOriginalLine() {
    #expect(fileText(editor, expanded()) == file)
    #expect(fileText(editor, expanded(original: "{ b }")) == "{a}\n{ b }\n{c}\n")
}

@Test func aRecordTypedBackToItsExpandedTextGivesBackItsOriginalLine() {
    var text = editor
    var records = ExpandedRecords()
    records.add(range: NSRange(location: 4, length: 7), original: "{ b }", expanded: "{\n  b\n}")
    edit(&text, &records, NSRange(location: 9, length: 0), "x")
    #expect(fileText(text, records) == "{a}\n{bx}\n{c}\n")
    edit(&text, &records, NSRange(location: 9, length: 1), "")
    #expect(text == editor)
    #expect(fileText(text, records) == "{a}\n{ b }\n{c}\n")
    #expect(!records.isChanged(records.records[0], in: text as NSString))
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
    // The record moves back to the start of its line, so it stays whole lines.
    #expect(record.range == NSRange(location: 0, length: 7))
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

/// The second line of "{a}\n{b}\n{c}\n" expanded, at {4,6}.
private let shortEditor = "{a}\n{\n b\n}\n{c}\n"

private func shortExpanded(_ text: String = shortEditor, at range: NSRange = NSRange(location: 4, length: 6)) -> ExpandedRecords {
    var records = ExpandedRecords()
    records.add(range: range, original: "{b}")
    return records
}

@Test func retypingTheLineBreakAfterARecordKeepsTheLinesApart() {
    var (text, records) = (shortEditor, shortExpanded())
    edit(&text, &records, NSRange(location: 9, length: 2), "}\n")
    #expect(text == shortEditor)
    #expect(records.records.first?.range == NSRange(location: 4, length: 6))
    #expect(fileText(text, records) == "{a}\n{b}\n{c}\n")
}

@Test func retypingTheLineBreakBeforeARecordKeepsTheLinesApart() {
    var (text, records) = (shortEditor, shortExpanded())
    edit(&text, &records, NSRange(location: 3, length: 2), "\n{")
    #expect(text == shortEditor)
    #expect(records.records.first?.range == NSRange(location: 4, length: 6))
    #expect(fileText(text, records) == "{a}\n{b}\n{c}\n")
}

@Test func pastingLinesOverARecordsEndKeepsThemOutOfTheRecord() {
    let start = "{\n b\n}\n{c}\n"
    var (text, records) = (start, shortExpanded(start, at: NSRange(location: 0, length: 6)))
    edit(&text, &records, NSRange(location: 4, length: 3), "}\n{\"new\":1}\n")
    #expect(records.records.first?.range == NSRange(location: 0, length: 5))
    #expect(fileText(text, records) == "{b}\n{\"new\":1}\n{c}\n")
}

@Test func pastingLinesOverARecordsStartKeepsThemOutOfTheRecord() {
    var (text, records) = (shortEditor, shortExpanded())
    edit(&text, &records, NSRange(location: 2, length: 3), "}\n[0]\n{")
    #expect(text == "{a}\n[0]\n{\n b\n}\n{c}\n")
    #expect(records.records.first?.range == NSRange(location: 8, length: 6))
    #expect(fileText(text, records) == "{a}\n[0]\n{b}\n{c}\n")
}

@Test func everyKindOfLineBreakSeparatesRecords() {
    var (text, records) = (shortEditor, shortExpanded())
    edit(&text, &records, NSRange(location: 2, length: 3), "}\u{2028}[0]\u{2029}{")
    #expect(records.records.first?.range == NSRange(location: 8, length: 6))
    #expect(fileText(text, records) == "{a}\u{2028}[0]\u{2029}{b}\n{c}\n")
}

@Test func anEditOverARecordsEndTakesInTheRestOfTheLine() {
    var (text, records) = (shortEditor, shortExpanded())
    edit(&text, &records, NSRange(location: 9, length: 3), "}")
    #expect(text == "{a}\n{\n b\n}c}\n")
    #expect(records.records.first?.range == NSRange(location: 4, length: 8))
    #expect(records.records.first?.isChanged == true)
}

@Test func anEditCoveringARecordRemovesItAndKeepsTheText() {
    var (text, records) = (shortEditor, shortExpanded())
    edit(&text, &records, NSRange(location: 4, length: 6), "[\n1\n]")
    #expect(records.isEmpty)
    #expect(fileText(text, records) == "{a}\n[\n1\n]\n{c}\n")
    (text, records) = (shortEditor, shortExpanded())
    edit(&text, &records, NSRange(location: 3, length: 8), "\n")
    #expect(records.isEmpty)
    #expect(text == "{a}\n{c}\n")
}

/// Two records: "{\n a\n}" at {0,6} and "{\n b\n}" at {7,6}, with loosely spaced originals.
private func twoRecords() -> (String, ExpandedRecords) {
    var records = ExpandedRecords()
    records.add(range: NSRange(location: 0, length: 6), original: "{ \"a\" }")
    records.add(range: NSRange(location: 7, length: 6), original: "{ \"b\" }")
    return ("{\n a\n}\n{\n b\n}\n", records)
}

@Test func deletingTheFirstRecordLeavesTheNextOneUnchanged() {
    var (text, records) = twoRecords()
    edit(&text, &records, NSRange(location: 0, length: 7), "")
    #expect(records.records.map(\.range) == [NSRange(location: 0, length: 6)])
    #expect(records.records.first?.isChanged == false)
    #expect(fileText(text, records) == "{ \"b\" }\n")
}

@Test func deletingTheSecondRecordLeavesTheFirstOneUnchanged() {
    var (text, records) = twoRecords()
    edit(&text, &records, NSRange(location: 6, length: 7), "")
    #expect(records.records.map(\.range) == [NSRange(location: 0, length: 6)])
    #expect(records.records.first?.isChanged == false)
    #expect(fileText(text, records) == "{ \"a\" }\n")
}

@Test func addingOverAnExistingRecordIsRefused() {
    var records = ExpandedRecords()
    records.add(range: NSRange(location: 10, length: 5), original: "x")
    let around = records.add(range: NSRange(location: 5, length: 20), original: "y")
    #expect(!around)
    let inside = records.add(range: NSRange(location: 11, length: 2), original: "y")
    #expect(!inside)
    #expect(records.records.count == 1)
}

@Test func withoutRecordsTheFileTextIsTheEditorText() {
    let mapped = ExpandedRecords().fileText(of: editor, collapse: collapse)
    #expect(mapped.text == editor)
    #expect(mapped.pieces.isEmpty)
}

/// A problem starting before a record, such as a quote above it that the file reads as running into it, is kept up to
/// the record's start: the record's own check, which reads only the record, can't find it.
@Test func problemsRunningIntoARecordAreCutAtItsStart() {
    let mapped = expanded().fileText(of: editor, collapse: collapse)
    let problems = [Diagnostic(range: NSRange(location: 2, length: 4), message: "Runs into the record."),
                    Diagnostic(range: NSRange(location: 1, length: 2), message: "Before it."),
                    Diagnostic(range: NSRange(location: 0, length: 12), severity: .warning, message: "Past it."),
                    Diagnostic(range: NSRange(location: 4, length: 5), message: "In it.")]
    #expect(mapped.editorDiagnostics(problems) == [
        Diagnostic(range: NSRange(location: 2, length: 2), message: "Runs into the record."),
        Diagnostic(range: NSRange(location: 1, length: 2), message: "Before it."),
        Diagnostic(range: NSRange(location: 0, length: 4), severity: .warning, message: "Past it."),
    ])
}

@Test func aBareCarriageReturnBeforeARecordKeepsItsLineBreak() {
    var text = "{a}\n{\n b\n}\n{c}"
    var records = ExpandedRecords()
    records.add(range: NSRange(location: 4, length: 6), original: "{b}")
    edit(&text, &records, NSRange(location: 3, length: 2), "\r")
    #expect(text == "{a}\r\n b\n}\n{c}")
    #expect(records.records.first?.range == NSRange(location: 4, length: 5))
    #expect(fileText(text, records) == "{a}\rb}\n{c}")
}

@Test func joinedKeepsLineSeparatorsInsideStrings() {
    #expect(ExpandedRecords.joined("{\n \"x\u{2028}y\u{2029}z\u{0B}\u{0C}\"\r\n}") == "{ \"x\u{2028}y\u{2029}z\u{0B}\u{0C}\" }")
}

@Test func theFilePrefixStopsEarly() {
    var collapsed = 0
    let records = expanded()
    let prefix = records.filePrefix(of: editor, length: 6) { collapsed += 1; return try collapse($0) }
    #expect(prefix == "{a}\n{b")
    #expect(collapsed == 0) // An unchanged record gives back its original line.
    #expect(records.filePrefix(of: editor, length: 2, collapse: collapse) == "{a")
    #expect(records.filePrefix(of: editor, length: 100, collapse: collapse) == file)
    #expect(ExpandedRecords().filePrefix(of: "é😀x", length: 2, collapse: collapse) == "é")
}

@Test func fileTextKeepsUTF16Offsets() {
    var records = ExpandedRecords()
    let text = "é😀\n{\n b\n}\né\n"
    records.add(range: NSRange(location: 4, length: 6), original: "{b}")
    let mapped = records.fileText(of: text, collapse: collapse)
    #expect(mapped.text == "é😀\n{b}\né\n")
    #expect(mapped.pieces.map(\.editor) == [NSRange(location: 4, length: 6)])
    #expect(mapped.pieces.map(\.file) == [NSRange(location: 4, length: 3)])
}

@Test func aRecordSavedOnTwoLinesCountsBothFileLines() {
    var records = ExpandedRecords()
    let text = "a\nx: 1\ny: 2\n   z\nb\n"
    records.add(range: NSRange(location: 2, length: ("x: 1\ny: 2\n   z" as NSString).length), original: "1,\"2\nz\"")
    let lines = LineIndex(text)
    let mapped = (0..<5).map { records.fileLine(ofEditorLine: $0, lines: lines, savedLineBreaks: { _ in 1 }) }
    #expect(mapped.map(\.line) == [0, 1, 1, 1, 3])
    #expect(mapped.map(\.isFirst) == [true, true, false, false, true])
}

@Test func recordsKeepTheContextTheyWereExpandedWith() {
    var records = ExpandedRecords()
    let context = RecordContext(labels: ["x"], original: "1")
    records.add(range: NSRange(location: 0, length: 4), original: "1", context: context)
    #expect(records.records.first?.context == context)
    // An edit inside the record changes it, so saving collapses it, with its context.
    records.applyEdit(editedRange: NSRange(location: 3, length: 1), delta: 0, in: "x: 2\n" as NSString)
    var seen: [RecordContext] = []
    let file = records.fileText(of: "x: 2\n") { text, context in
        seen.append(context)
        return "2"
    }
    #expect(seen == [context])
    #expect(file.text == "2\n")
}

/// "a\nx: 1\ny: 2\nb\n" with "x: 1\ny: 2" at {2, 9} expanded, where edits at the edges join the record, as for CSV.
private func joining() -> (String, ExpandedRecords) {
    var records = ExpandedRecords()
    records.joinsEditsAtEdges = true
    records.add(range: NSRange(location: 2, length: 9), original: "1,2")
    return ("a\nx: 1\ny: 2\nb\n", records)
}

@Test func editsAtTheEdgesJoinTheRecordWhenAsked() {
    var (text, records) = joining()
    edit(&text, &records, NSRange(location: 11, length: 0), "3")
    #expect(records.records.map(\.range) == [NSRange(location: 2, length: 10)])
    #expect(records.records.first?.isChanged == true)
    edit(&text, &records, NSRange(location: 2, length: 0), "z")
    #expect(text == "a\nzx: 1\ny: 23\nb\n")
    #expect(records.records.map(\.range) == [NSRange(location: 2, length: 11)])
}

@Test func lineBreaksTypedAtTheEdgesStayOutsideAJoiningRecord() {
    var (text, records) = joining()
    edit(&text, &records, NSRange(location: 11, length: 0), "\nw")
    #expect(records.records.map(\.range) == [NSRange(location: 2, length: 9)])
    #expect(records.records.first?.isChanged == true)
    (text, records) = joining()
    edit(&text, &records, NSRange(location: 2, length: 0), "w\n")
    #expect(records.records.map(\.range) == [NSRange(location: 4, length: 9)])
    (text, records) = joining()
    edit(&text, &records, NSRange(location: 11, length: 0), "\r")
    #expect(text == "a\nx: 1\ny: 2\r\nb\n")
    #expect(records.records.map(\.range) == [NSRange(location: 2, length: 9)])
}

@Test func deletingALineBreakNextToAJoiningRecordTakesInTheLine() {
    var (text, records) = joining()
    edit(&text, &records, NSRange(location: 11, length: 1), "")
    #expect(text == "a\nx: 1\ny: 2b\n")
    #expect(records.records.map(\.range) == [NSRange(location: 2, length: 10)])
    (text, records) = joining()
    edit(&text, &records, NSRange(location: 1, length: 1), "")
    #expect(text == "ax: 1\ny: 2\nb\n")
    #expect(records.records.map(\.range) == [NSRange(location: 0, length: 10)])
    #expect(records.records.first?.isChanged == true)
}

@Test func editsNotTouchingAJoiningRecordMoveItOrLeaveIt() {
    var (text, records) = joining()
    edit(&text, &records, NSRange(location: 0, length: 1), "zz")
    #expect(records.records.map(\.range) == [NSRange(location: 3, length: 9)])
    edit(&text, &records, NSRange(location: 13, length: 0), "q")
    #expect(records.records.map(\.range) == [NSRange(location: 3, length: 9)])
    #expect(records.records.first?.isChanged == false)
}

@Test func deletingTheLineBreakBetweenTwoJoiningRecordsMergesThem() {
    var text = "x: 1\nx: 2\n"
    var records = ExpandedRecords()
    records.joinsEditsAtEdges = true
    records.add(range: NSRange(location: 0, length: 4), original: "1")
    records.add(range: NSRange(location: 5, length: 4), original: "2")
    edit(&text, &records, NSRange(location: 4, length: 1), "")
    #expect(records.records.map(\.range) == [NSRange(location: 0, length: 8)])
    #expect(records.records.first?.expanded == nil)
}

@Test func aRecordTypedBackToCanonicallyEquivalentTextIsStillChanged() {
    var text = "\u{E9}e\u{301}\n"
    var records = ExpandedRecords()
    records.add(range: NSRange(location: 0, length: 3), original: "o", expanded: "\u{E9}e\u{301}")
    edit(&text, &records, NSRange(location: 0, length: 1), "e\u{301}")
    edit(&text, &records, NSRange(location: 2, length: 2), "\u{E9}")
    // As long as the expanded text in UTF-16, and equal to it as a String, but not the same text.
    #expect(Array(text.utf16) == Array("e\u{301}\u{E9}\n".utf16))
    #expect(records.records.map(\.range) == [NSRange(location: 0, length: 3)])
    #expect(records.isChanged(records.records[0], in: text as NSString))
}
