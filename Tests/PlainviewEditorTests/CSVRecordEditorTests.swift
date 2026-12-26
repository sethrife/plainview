import AppKit
import Testing
import CSVBundle
import PlainviewKit
@testable import PlainviewEditor

private let sample = "id,name\n1,\"a\nb\"\n2,c\n"
private let expandedSample = "id,name\nid:   1\nname: a\n      b\n2,c\n"

@MainActor
private final class CSVFixture {
    let editor: EditorView
    let window: NSWindow
    let records: RecordEditor
    var problems: [Diagnostic] = []
    var textView: NSTextView { editor.textView }

    init(_ text: String = sample) {
        editor = EditorView(text: text)
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: 500),
                          styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = editor.scrollView
        window.makeFirstResponder(editor.textView)
        editor.textView.writingToolsBehavior = .none
        records = RecordEditor(controller: editor.controller)
        records.expander = CSVLanguage.csv.recordExpander
        records.finder = CSVLanguage.csv.recordFinder
        records.onProblem = { [unowned self] in problems.append($0) }
    }

    func offset(of string: String) -> Int { (textView.string as NSString).range(of: string).location }

    func replace(_ string: String, with new: String) {
        textView.insertText(new, replacementRange: (textView.string as NSString).range(of: string))
    }

    func type(_ string: String, at offset: Int) {
        textView.insertText(string, replacementRange: NSRange(location: offset, length: 0))
    }

    func delete(_ range: NSRange) {
        textView.insertText("", replacementRange: range)
    }

    var lineCount: Int { editor.controller.lines.count }
    var marks: [RecordMark?] { (0..<lineCount).map { records.mark(onLine: $0) } }
    var labels: [Int?] { (0..<lineCount).map { records.label(ofLine: $0) } }
    var recordEnd: Int { NSMaxRange(records.records.records[0].range) }
}

/// CSV's expander, noting every text it is asked to collapse.
private final class CollapseSpy: RecordExpander, @unchecked Sendable {
    let base = CSVLanguage.csv.recordExpander!
    var collapsed: [String] = []

    func expand(_ line: String, options: FormatOptions) throws -> String { try base.expand(line, options: options) }
    func collapse(_ text: String) throws -> String {
        collapsed.append(text)
        return try base.collapse(text)
    }
    func validate(_ text: String) -> [Diagnostic] { base.validate(text) }
    var blankLineWarning: String? { base.blankLineWarning }
    func context(forHeader header: String) -> RecordContext { base.context(forHeader: header) }
    func expand(_ record: String, context: RecordContext, options: FormatOptions) throws -> String {
        try base.expand(record, context: context, options: options)
    }
    func collapse(_ text: String, context: RecordContext) throws -> String {
        collapsed.append(text)
        return try base.collapse(text, context: context)
    }
    func validate(_ text: String, context: RecordContext) -> [Diagnostic] {
        collapsed.append(text)
        return base.validate(text, context: context)
    }
    var editsAtEdgesJoin: Bool { base.editsAtEdgesJoin }
    func continuationIndent(context: RecordContext, record: String) -> Int? {
        base.continuationIndent(context: context, record: record)
    }
}

@MainActor @Suite(.serialized) struct CSVRecordEditorTests {
    @Test func onlyTheFirstLineOfARowCanExpand() {
        let fixture = CSVFixture()
        #expect((0..<5).map { fixture.records.mark(onLine: $0) } == [.collapsed, .collapsed, nil, .collapsed, nil])
    }

    @Test func aRowThatSpansLinesExpandsWhole() {
        let fixture = CSVFixture()
        fixture.records.toggle(line: 1)
        #expect(fixture.textView.string == expandedSample)
        #expect(fixture.records.savedText == sample)
        let records = fixture.records
        #expect((0..<6).map { records.mark(onLine: $0) } == [.collapsed, .expanded, nil, nil, .collapsed, nil])
        #expect((0..<6).map { records.label(ofLine: $0) } == [1, 2, nil, nil, 4, 5])
        #expect(records.fileLine(ofEditorLine: 4) == 4)
    }

    @Test func theCaretOnAContinuationLineExpandsItsRow() {
        let fixture = CSVFixture()
        fixture.records.expandRecord(at: fixture.offset(of: "b\""))
        #expect(fixture.textView.string == expandedSample)
    }

    @Test func theCaretAfterTheLastLineBreakExpandsNothing() {
        let fixture = CSVFixture()
        fixture.records.expandRecord(at: (sample as NSString).length)
        #expect(fixture.textView.string == sample)
        #expect(fixture.records.records.isEmpty)
    }

    @Test func aLastRowWithoutALineBreakExpandsWhole() {
        let fixture = CSVFixture("id,name\n1,\"a\nb\"")
        fixture.records.expandRecord(at: fixture.offset(of: "b\""))
        #expect(fixture.textView.string == "id,name\nid:   1\nname: a\n      b")
        #expect(fixture.records.savedText == "id,name\n1,\"a\nb\"")
    }

    @Test func aBlankRowDoesNotExpand() {
        let fixture = CSVFixture("id,name\n\n1,2\n")
        #expect((0..<4).map { fixture.records.mark(onLine: $0) } == [.collapsed, nil, .collapsed, nil])
        fixture.records.toggle(line: 1)
        #expect(fixture.textView.string == "id,name\n\n1,2\n")
        #expect(fixture.records.records.isEmpty)
    }

    @Test func undoAndRedoKeepRowStartsRight() {
        let fixture = CSVFixture()
        fixture.records.toggle(line: 1)
        fixture.textView.undoManager?.undo()
        #expect(fixture.textView.string == sample)
        #expect((0..<5).map { fixture.records.mark(onLine: $0) } == [.collapsed, .collapsed, nil, .collapsed, nil])
        fixture.textView.undoManager?.redo()
        #expect(fixture.textView.string == expandedSample)
        #expect((0..<6).map { fixture.records.mark(onLine: $0) } == [.collapsed, .expanded, nil, nil, .collapsed, nil])
        #expect((0..<6).map { fixture.records.label(ofLine: $0) } == [1, 2, nil, nil, 4, 5])
    }

    @Test func linesAfterAnEditedRowFollowItsSavedLineBreaks() {
        let fixture = CSVFixture()
        fixture.records.toggle(line: 1)
        fixture.replace("      b", with: "      b\n      c")
        #expect(fixture.records.savedText == "id,name\n1,\"a\nb\nc\"\n2,c\n")
        #expect((0..<7).map { fixture.records.label(ofLine: $0) } == [1, 2, nil, nil, nil, 5, 6])
    }

    @Test func anEditedRowSavesWithQuotesOnlyWhereNeeded() {
        let fixture = CSVFixture()
        fixture.records.toggle(line: 1)
        fixture.replace("name: a", with: "name: x")
        #expect(fixture.records.savedText == "id,name\n1,\"x\nb\"\n2,c\n")
        fixture.records.toggle(line: 1)
        #expect(fixture.textView.string == "id,name\n1,\"x\nb\"\n2,c\n")
        #expect(fixture.records.records.isEmpty)
    }

    @Test func theHeaderRowExpandsWithNumbers() {
        let fixture = CSVFixture("id,name\n1,2\n")
        fixture.records.toggle(line: 0)
        #expect(fixture.textView.string == "1: id\n2: name\n1,2\n")
    }

    @Test func anEditedLabelKeepsTheRowExpanded() {
        let fixture = CSVFixture()
        fixture.records.toggle(line: 1)
        fixture.replace("name:", with: "nome:")
        fixture.records.toggle(line: 1)
        #expect(fixture.records.records.records.count == 1)
        #expect(fixture.problems.last?.message == "Line 2: This line should start with \"name:\".")
    }

    @Test func rowsKeepTheLabelsTheyWereExpandedWith() {
        let fixture = CSVFixture("id,name\n1,2\n3,4\n")
        fixture.records.toggle(line: 2)
        fixture.records.toggle(line: 0)
        fixture.replace("2: name", with: "2: label")
        #expect(fixture.records.savedText == "id,label\n1,2\n3,4\n")
        #expect(fixture.records.collapseAll())
        #expect(fixture.textView.string == "id,label\n1,2\n3,4\n")
    }

    // MARK: Edits at a row's edges

    @Test func typingAtTheEndOfTheLastValueChangesIt() {
        let fixture = CSVFixture("id,name\n1,\"a\"\n2,c\n")
        fixture.records.toggle(line: 1)
        fixture.type("b", at: fixture.recordEnd)
        #expect(fixture.records.savedText == "id,name\n1,ab\n2,c\n")
        #expect(fixture.labels == [1, 2, nil, 3, 4])
    }

    @Test func typingBeforeTheFirstLabelJoinsTheRowAndShowsTheLabelProblem() {
        let fixture = CSVFixture("id,name\n1,2\n")
        fixture.records.toggle(line: 1)
        fixture.type("x", at: 8)
        #expect(fixture.textView.string == "id,name\nxid:   1\nname: 2\n")
        #expect(fixture.records.records.records.map(\.range) == [NSRange(location: 8, length: 16)])
        #expect(fixture.marks == [.collapsed, .expanded, nil, nil])
        #expect(!fixture.records.savedText.contains("x1,2"))
        #expect(fixture.records.firstProblem?.message == "Line 2: This line should start with \"id:\".")
        fixture.records.toggle(line: 1)
        #expect(fixture.records.records.records.count == 1)
    }

    @Test func backspaceAtTheStartOfAnExpandedRowJoinsThePreviousRowToIt() {
        let fixture = CSVFixture("id,name\n1,2\n3,4\n")
        fixture.records.toggle(line: 2)
        let start = fixture.records.records.records[0].range.location
        fixture.delete(NSRange(location: start - 1, length: 1))
        #expect(fixture.textView.string == "id,name\n1,2id:   3\nname: 4\n")
        #expect(fixture.records.records.records.map(\.range.location) == [8])
        #expect(fixture.marks == [.collapsed, .expanded, nil, nil])
        fixture.records.toggle(line: 1)
        #expect(fixture.problems.last?.message == "Line 2: This line should start with \"id:\".")
        #expect(fixture.records.records.records.count == 1)
        #expect(fixture.records.savedText == "id,name\n1,2id:   3 name: 4\n")
    }

    @Test func deletingTheLineBreakAfterARowJoinsTheNextRowToItsLastValue() {
        let fixture = CSVFixture("id,name\n1,\"a\nb\"\n2,c\n3,d\n")
        fixture.records.toggle(line: 1)
        fixture.delete(NSRange(location: fixture.recordEnd, length: 1))
        #expect(fixture.records.savedText == "id,name\n1,\"a\nb2,c\"\n3,d\n")
        #expect(fixture.marks == [.collapsed, .expanded, nil, nil, .collapsed, nil])
        #expect(fixture.labels == [1, 2, nil, nil, 4, 5])
    }

    // MARK: Continuation lines

    @Test func aContinuationLineTypedAfterTheLastValueJoinsTheRow() {
        let fixture = CSVFixture()
        fixture.records.toggle(line: 1)
        fixture.type("\n      c", at: fixture.recordEnd)
        #expect(fixture.records.savedText == "id,name\n1,\"a\nb\nc\"\n2,c\n")
        #expect(fixture.labels == [1, 2, nil, nil, nil, 5, 6])
        #expect(fixture.records.collapseAll())
        #expect(fixture.textView.string == "id,name\n1,\"a\nb\nc\"\n2,c\n")
    }

    @Test func aContinuationLineTypedOneKeyAtATimeJoinsTheRowOnceIndented() {
        let fixture = CSVFixture("id,name\n1,2\n")
        fixture.records.toggle(line: 1)
        fixture.type("\n", at: fixture.recordEnd)
        #expect(fixture.records.savedText == "id,name\n1,2\n\n")
        for count in 1...6 {
            fixture.type(" ", at: (fixture.textView.string as NSString).length - 1)
            #expect(fixture.records.records.records[0].range.length == (count < 6 ? 15 : 22), "\(count)")
        }
        fixture.type("3", at: (fixture.textView.string as NSString).length - 1)
        #expect(fixture.textView.string == "id,name\nid:   1\nname: 2\n      3\n")
        #expect(fixture.records.savedText == "id,name\n1,\"2\n3\"\n")
    }

    @Test func anEmptyLineAfterARowJoinsOnlyOnceIndented() {
        let fixture = CSVFixture("id,name\n1,2\n")
        fixture.records.toggle(line: 1)
        fixture.type("\n\n      c", at: fixture.recordEnd)
        #expect(fixture.records.savedText == "id,name\n1,2\n\n      c\n")
        fixture.type("      ", at: fixture.recordEnd + 1)
        #expect(fixture.records.savedText == "id,name\n1,\"2\n\nc\"\n")
    }

    @Test func anIndentedRowAfterAnExpandedRowJoinsOnlyWhenEdited() {
        let text = "id,name\n1,2\n        3,4\n"
        let fixture = CSVFixture(text)
        fixture.records.toggle(line: 1)
        fixture.replace("name: 2", with: "name: 5")
        #expect(fixture.records.savedText == "id,name\n1,5\n        3,4\n")
        #expect(fixture.marks == [.collapsed, .expanded, nil, .collapsed, nil])
    }

    @Test func aContinuationLineStopsAtTheNextExpandedRow() {
        let fixture = CSVFixture("id,name\n1,2\n3,4\n")
        fixture.records.toggle(line: 2)
        fixture.records.toggle(line: 1)
        #expect(fixture.textView.string == "id,name\nid:   1\nname: 2\nid:   3\nname: 4\n")
        fixture.type("\n      x", at: fixture.recordEnd)
        #expect(fixture.records.records.records.count == 2)
        #expect(fixture.records.savedText == "id,name\n1,\"2\nx\"\n3,4\n")
    }

    @Test func theEditorNeverCollapsesARowEndingInALineBreak() {
        let fixture = CSVFixture()
        let spy = CollapseSpy()
        fixture.records.expander = spy
        fixture.records.toggle(line: 1)
        fixture.type("z", at: fixture.recordEnd)
        _ = fixture.records.savedText
        fixture.type("\n", at: fixture.recordEnd)
        _ = fixture.records.savedText
        fixture.type("      y", at: fixture.recordEnd + 1)
        _ = fixture.records.savedText
        _ = fixture.labels
        fixture.type("\r", at: fixture.recordEnd)
        _ = fixture.records.savedText
        fixture.delete(NSRange(location: fixture.recordEnd, length: 1))
        _ = fixture.records.savedText
        fixture.delete(NSRange(location: fixture.recordEnd, length: 1))
        _ = fixture.records.savedText
        _ = fixture.records.firstProblem
        _ = fixture.labels
        #expect(fixture.records.collapseAll())
        #expect(!spy.collapsed.isEmpty)
        for text in spy.collapsed {
            #expect(!(text.hasSuffix("\n") || text.hasSuffix("\r")), "\(text.debugDescription)")
        }
    }
}

