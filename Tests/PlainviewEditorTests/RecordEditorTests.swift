import AppKit
import Testing
import JSONBundle
import PlainviewKit
@testable import PlainviewEditor

private let sample = "{\"a\":1}\n{\"b\": [1, 2]}\n\n{\"c\":3}\n"
private let expandedSample = "{\"a\":1}\n{\n  \"b\": [\n    1,\n    2\n  ]\n}\n\n{\"c\":3}\n"

@MainActor
private final class Fixture {
    let editor: EditorView
    let window: NSWindow
    let records: RecordEditor
    var problems: [Diagnostic] = []
    var notices: [String] = []
    var textView: NSTextView { editor.textView }
    var undo: UndoManager { textView.undoManager! }

    init(_ text: String = sample) {
        editor = EditorView(text: text, grammar: JSONLLanguage().grammar)
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: 500),
                          styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = editor.scrollView
        window.makeFirstResponder(editor.textView)
        // Writing Tools shows its button in a child window after a delay, which crashes if the window is gone by then.
        editor.textView.writingToolsBehavior = .none
        records = RecordEditor(controller: editor.controller)
        records.expander = JSONLLanguage().recordExpander
        records.options = { FormatOptions(tabWidth: 2) }
        records.onProblem = { [unowned self] in problems.append($0) }
        records.onNotice = { [unowned self] in notices.append($0) }
    }

    func offset(of string: String) -> Int { (textView.string as NSString).range(of: string).location }

    func type(_ string: String, at offset: Int) {
        textView.insertText(string, replacementRange: NSRange(location: offset, length: 0))
    }

    /// Ends the current event. The undo manager groups by event and closes its group when the run loop turns,
    /// which never happens inside a test, so without this, separate actions in one test would share one undo step.
    func endEvent() { RunLoop.current.run(until: Date()) }
}

@MainActor @Suite(.serialized) struct RecordEditorTests {
    @Test func expandingShowsIndentedJSONAndSavesTheOriginalLine() {
        let fixture = Fixture()
        fixture.records.toggle(line: 1)
        #expect(fixture.textView.string == expandedSample)
        #expect(fixture.records.savedText == sample)
        let records = fixture.records
        #expect((0..<10).map { records.mark(onLine: $0) }
            == [.collapsed, .expanded, nil, nil, nil, nil, nil, nil, .collapsed, nil])
        #expect((0..<10).map { records.label(ofLine: $0) } == [1, 2, nil, nil, nil, nil, nil, 3, 4, 5])
        #expect(records.fileLine(ofEditorLine: 3) == 2)
    }

    @Test func anEditedRecordSavesAsCompactJSON() {
        let fixture = Fixture()
        fixture.records.toggle(line: 1)
        fixture.type(", 3", at: fixture.offset(of: "    2") + 5)
        #expect(fixture.records.savedText == "{\"a\":1}\n{\"b\":[1,2,3]}\n\n{\"c\":3}\n")
        fixture.records.toggle(line: 1)
        #expect(fixture.textView.string == "{\"a\":1}\n{\"b\":[1,2,3]}\n\n{\"c\":3}\n")
        #expect(fixture.records.records.isEmpty)
    }

    @Test func anInvalidRecordStaysExpandedAndKeepsWhatWasTyped() throws {
        let fixture = Fixture()
        fixture.records.toggle(line: 1)
        fixture.type("x", at: fixture.offset(of: "    2") + 5)
        #expect(fixture.records.savedText == "{\"a\":1}\n{ \"b\": [ 1, 2x ] }\n\n{\"c\":3}\n")
        fixture.records.toggle(line: 1)
        #expect(fixture.records.records.records.count == 1)
        let problem = try #require(fixture.problems.first)
        #expect(NSLocationInRange(problem.range.location, try #require(fixture.records.records.records.first).range))
        #expect(fixture.records.firstProblem != nil)
    }

    @Test func undoAndRedoRestoreTheRecords() {
        let fixture = Fixture()
        fixture.records.toggle(line: 1)
        fixture.undo.undo()
        #expect(fixture.textView.string == sample)
        #expect(fixture.records.records.isEmpty)
        fixture.undo.redo()
        #expect(fixture.textView.string == expandedSample)
        #expect(fixture.records.records.records.count == 1)
        #expect(fixture.records.savedText == sample)
        fixture.records.toggle(line: 1)
        #expect(fixture.textView.string == sample)
        fixture.undo.undo()
        #expect(fixture.textView.string == expandedSample)
        #expect(fixture.records.records.records.count == 1)
        #expect(fixture.records.savedText == sample)
    }

    @Test func atMostTenRecordsExpand() {
        let fixture = Fixture((0...10).map { "[\($0)]" }.joined(separator: "\n"))
        for line in (1...10).reversed() { fixture.records.expand(line: line) }
        #expect(fixture.records.records.records.count == 10)
        fixture.records.expand(line: 0)
        #expect(fixture.notices == [RecordEditor.limitNotice])
        #expect(fixture.records.records.records.count == 10)
        #expect(fixture.textView.string.hasPrefix("[0]\n"))
    }

    @Test func invalidAndBlankLinesDoNotExpand() {
        let fixture = Fixture("{x}\n\n[1]")
        fixture.records.expand(line: 0)
        #expect(fixture.problems.count == 1)
        #expect(fixture.problems.first?.range.location == 1)
        fixture.records.expand(line: 1)
        #expect(fixture.textView.string == "{x}\n\n[1]")
        #expect(fixture.records.mark(onLine: 1) == nil)
    }

    @Test func collapseAllIsOneUndoStep() {
        let fixture = Fixture()
        fixture.records.expand(line: 3)
        fixture.endEvent()
        fixture.records.expand(line: 1)
        fixture.endEvent()
        #expect(fixture.records.records.records.count == 2)
        #expect(fixture.records.collapseAll())
        fixture.endEvent()
        #expect(fixture.textView.string == sample)
        fixture.undo.undo()
        #expect(fixture.records.records.records.count == 2)
        #expect(fixture.records.savedText == sample)
    }

    @Test func replacingEverythingClearsTheRecords() {
        let fixture = Fixture()
        fixture.records.expand(line: 1)
        fixture.endEvent()
        fixture.records.replaceAll(with: "[]\n")
        fixture.endEvent()
        #expect(fixture.textView.string == "[]\n")
        #expect(fixture.records.records.isEmpty)
        fixture.undo.undo()
        #expect(fixture.textView.string == expandedSample)
        #expect(fixture.records.records.records.count == 1)
    }

    @Test func problemsMoveToTheEditor() throws {
        let fixture = Fixture("{\"a\":1}\n{\"b\":2}\n{c}\n")
        let validator = try #require(JSONLLanguage().validator)
        fixture.records.expand(line: 1)
        var file = fixture.records.fileText
        var found = fixture.records.editorDiagnostics(validator.validate(file.text), in: file)
        #expect(found.map(\.range.location) == [fixture.offset(of: "{c}") + 1])
        fixture.type("x", at: fixture.offset(of: "2") + 1)
        file = fixture.records.fileText
        found = fixture.records.editorDiagnostics(validator.validate(file.text), in: file)
        #expect(found.count == 2)
        #expect(found.first?.message.hasPrefix("Line") == false)
    }

    @Test func withoutAnExpanderThereAreNoControls() {
        let fixture = Fixture()
        fixture.records.expander = nil
        #expect(fixture.records.mark(onLine: 0) == nil)
        fixture.records.expand(line: 0)
        #expect(fixture.textView.string == sample)
    }

    @Test func retypingTheLineBreakAfterARecordKeepsTheBlankLine() {
        let fixture = Fixture()
        fixture.records.toggle(line: 1)
        let close = fixture.offset(of: "  ]\n}") + 4
        fixture.textView.insertText("}\n", replacementRange: NSRange(location: close, length: 2))
        #expect(fixture.textView.string == expandedSample)
        #expect(fixture.records.savedText == "{\"a\":1}\n{\"b\":[1,2]}\n\n{\"c\":3}\n")
    }

    @Test func replacingSeveralMatchesIsRefusedWhileRecordsAreExpanded() {
        let fixture = Fixture()
        let two = [NSValue(range: NSRange(location: 0, length: 1)), NSValue(range: NSRange(location: 2, length: 1))]
        #expect(fixture.textView.shouldChangeText(inRanges: two, replacementStrings: ["x", "y"]))
        fixture.textView.didChangeText()
        fixture.records.toggle(line: 1)
        #expect(!fixture.textView.shouldChangeText(inRanges: two, replacementStrings: ["x", "y"]))
        #expect(fixture.notices == [RecordEditor.batchNotice])
        #expect(fixture.textView.shouldChangeText(inRanges: [two[0]], replacementStrings: ["x"]))
        fixture.textView.didChangeText()
        #expect(fixture.notices.count == 1)
    }

    @Test func pastingStillWorksWhileRecordsAreExpanded() {
        let fixture = Fixture()
        fixture.records.toggle(line: 1)
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("PlainviewTests-\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        pasteboard.setString(", 3", forType: .string)
        fixture.textView.setSelectedRange(NSRange(location: fixture.offset(of: "    2") + 5, length: 0))
        #expect(fixture.textView.readSelection(from: pasteboard, type: .string))
        #expect(fixture.records.savedText == "{\"a\":1}\n{\"b\":[1,2,3]}\n\n{\"c\":3}\n")
    }
}
