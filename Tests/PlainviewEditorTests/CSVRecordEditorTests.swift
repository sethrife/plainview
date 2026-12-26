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
}
