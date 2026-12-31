import AppKit
import Testing
import JSONBundle
import PlainviewKit
@testable import PlainviewEditor

private let sample = "{\"a\":1}\n{\"b\": [1, 2]}\n\n{\"c\":3}\n"
private let expandedBody = "{\n  \"b\": [\n    1,\n    2\n  ]\n}"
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
        writingToolsOffForTesting = true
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
    /// The color `string` is laid out with, or nil when it isn't laid out. What is on screen, not what a new layout would
    /// give, as text that isn't laid out again keeps its old colors.
    private func shownColor(of string: String, in textView: NSTextView) -> NSColor? {
        guard let layout = textView.textLayoutManager, let content = layout.textContentManager else { return nil }
        let target = (textView.string as NSString).range(of: string).location
        var color: NSColor?
        layout.enumerateTextLayoutFragments(from: layout.documentRange.location, options: []) { fragment in
            let start = content.offset(from: layout.documentRange.location, to: fragment.rangeInElement.location)
            guard start <= target else { return false }
            guard let line = fragment.textLineFragments.first, target - start < line.attributedString.length else { return true }
            color = line.attributedString.attribute(.foregroundColor, at: target - start, effectiveRange: nil) as? NSColor
            return true
        }
        return color
    }

    /// Waits until `string` is shown in the color of `kind`, or for 3 seconds.
    private func isShown(_ string: String, as kind: TokenKind, in fixture: Fixture) async throws -> Bool {
        for _ in 0..<150 {
            fixture.window.displayIfNeeded()
            if shownColor(of: string, in: fixture.textView) == TokenColors.color(for: kind) { return true }
            try await Task.sleep(for: .milliseconds(20))
        }
        return false
    }

    /// In a file long enough to parse in the background. Expanding only adds white space, which the parser doesn't
    /// count as a change.
    @Test func expandingAndCollapsingKeepTheColorsInALongFile() async throws {
        let fixture = Fixture()
        fixture.editor.controller.immediateParseLimit = 10
        fixture.window.orderFrontRegardless()
        #expect(try await isShown("\"b\"", as: .key, in: fixture))
        fixture.records.toggle(line: 1)
        #expect(fixture.textView.string == expandedSample)
        #expect(try await isShown("\"b\"", as: .key, in: fixture))
        #expect(try await isShown("2\n", as: .number, in: fixture))
        fixture.records.toggle(line: 1)
        #expect(fixture.textView.string == sample)
        #expect(try await isShown("\"b\"", as: .key, in: fixture))
        fixture.window.orderOut(nil)
    }

    /// Without a flash of black. Nothing here waits, so the parse in the background can't be done yet.
    @Test func aRecordInALongFileIsColoredAtOnce() async throws {
        let fixture = Fixture()
        fixture.editor.controller.immediateParseLimit = 10
        fixture.window.orderFrontRegardless()
        #expect(try await isShown("\"b\"", as: .key, in: fixture))
        func shows(_ string: String, as kind: TokenKind) -> Bool {
            fixture.window.displayIfNeeded()
            fixture.textView.textLayoutManager?.textViewportLayoutController.layoutViewport()
            return shownColor(of: string, in: fixture.textView) == TokenColors.color(for: kind)
        }
        fixture.records.toggle(line: 1)
        #expect(fixture.textView.string == expandedSample)
        #expect(shows("\"b\"", as: .key))
        #expect(shows("2\n", as: .number))
        // Another record, and edits before and in the first, all before the parse.
        fixture.records.toggle(line: 8)
        #expect(fixture.textView.string.contains("\n  \"c\": 3\n}"))
        #expect(shows("\"c\"", as: .key))
        #expect(shows("3\n", as: .number))
        fixture.type(" ", at: 1)
        fixture.type(" ", at: fixture.offset(of: "2\n"))
        #expect(shows("\"b\"", as: .key))
        #expect(shows("2\n", as: .number))
        #expect(shows("\"c\"", as: .key))
        // Once parsed, as before; then collapsing, undo and redo.
        #expect(try await isShown("2\n", as: .number, in: fixture))
        try await Task.sleep(for: .milliseconds(300))
        #expect(shows("2\n", as: .number))
        fixture.records.toggle(line: 8)
        #expect(shows("\"c\"", as: .key))
        fixture.endEvent()
        try await Task.sleep(for: .milliseconds(300))
        fixture.undo.undo()
        #expect(fixture.textView.string.contains("\n  \"c\""))
        #expect(shows("\"c\"", as: .key))
        try await Task.sleep(for: .milliseconds(300))
        fixture.undo.redo()
        #expect(!fixture.textView.string.contains("\n  \"c\""))
        #expect(shows("\"c\"", as: .key))
        fixture.window.orderOut(nil)
    }

    /// As Format does, with another edit before the first is parsed.
    @Test func replacingTheTextKeepsTheColorsInALongFile() async throws {
        let fixture = Fixture()
        fixture.editor.controller.immediateParseLimit = 10
        fixture.window.orderFrontRegardless()
        #expect(try await isShown("\"c\"", as: .key, in: fixture))
        fixture.records.replaceAll(with: "{ \"a\": 1 }\n{ \"b\": [ 1, 2 ] }\n\n{ \"c\": 3 }\n")
        fixture.type(" ", at: 1)
        for key in ["\"a\"", "\"b\"", "\"c\""] { #expect(try await isShown(key, as: .key, in: fixture)) }
        fixture.window.orderOut(nil)
    }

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
        #expect(fixture.records.firstProblem?.message.hasPrefix("Line 2: ") == true)
        #expect(problem.message.hasPrefix("Line 2: "))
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
        #expect(fixture.problems.first?.message.hasPrefix("Line 1: ") == true)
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
        // The record's own problem names its file line, like the file's problems do.
        #expect(found.map { $0.message.prefix(8) } == ["Line 2: ", "Line 3: "])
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
        // Typed back as it was expanded, so its original line.
        #expect(fixture.records.savedText == sample)
    }

    @Test func replacingSeveralMatchesIsRefusedWhileRecordsAreExpanded() {
        let fixture = Fixture()
        let two = [NSValue(range: NSRange(location: 0, length: 1)), NSValue(range: NSRange(location: 2, length: 1))]
        #expect(fixture.textView.shouldChangeText(inRanges: two, replacementStrings: ["x", "y"]))
        fixture.textView.didChangeText()
        fixture.records.toggle(line: 1)
        #expect(!fixture.textView.shouldChangeText(inRanges: two, replacementStrings: ["x", "y"]))
        #expect(fixture.notices == ["Collapse the expanded records first to edit several places at once."])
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

    @Test func collapseAllWithOnlyInvalidRecordsMakesNoUndoStep() {
        let fixture = Fixture()
        fixture.records.toggle(line: 1)
        fixture.endEvent()
        fixture.type("x", at: fixture.offset(of: "    2") + 5)
        fixture.endEvent()
        #expect(!fixture.records.collapseAll())
        fixture.endEvent()
        #expect(fixture.problems.count == 1)
        fixture.undo.undo()
        #expect(fixture.textView.string == expandedSample)
        #expect(fixture.records.records.records.count == 1)
    }

    @Test func undoAndRedoFollowTypingAroundARecord() {
        let fixture = Fixture()
        let record = NSRange(location: 9, length: expandedBody.utf16.count)
        fixture.type("z", at: 0)
        fixture.endEvent()
        fixture.records.toggle(line: 1)
        fixture.endEvent()
        fixture.type(", 3", at: fixture.offset(of: "    2") + 5)
        fixture.endEvent()
        #expect(fixture.records.records.records.first?.range == NSRange(location: 9, length: record.length + 3))

        fixture.undo.undo()
        #expect(fixture.textView.string == "z" + expandedSample)
        #expect(fixture.records.records.records.map(\.range) == [record])
        #expect(fixture.records.savedText == "z" + sample)
        fixture.undo.undo()
        #expect(fixture.textView.string == "z" + sample)
        #expect(fixture.records.records.isEmpty)
        fixture.undo.undo()
        #expect(fixture.textView.string == sample)
        #expect(fixture.records.records.isEmpty)

        fixture.undo.redo()
        #expect(fixture.textView.string == "z" + sample)
        #expect(fixture.records.records.isEmpty)
        fixture.undo.redo()
        #expect(fixture.textView.string == "z" + expandedSample)
        #expect(fixture.records.records.records.map(\.range) == [record])
        #expect(fixture.records.savedText == "z" + sample)
    }

    @Test func undoAndRedoFollowExpandTypeAndCollapse() {
        let fixture = Fixture()
        let typed = expandedSample.replacingOccurrences(of: "    2\n", with: "    2, 3\n")
        let collapsed = "{\"a\":1}\n{\"b\":[1,2,3]}\n\n{\"c\":3}\n"
        fixture.records.toggle(line: 1)
        fixture.endEvent()
        fixture.type(", 3", at: fixture.offset(of: "    2") + 5)
        fixture.endEvent()
        fixture.records.toggle(line: 1)
        fixture.endEvent()
        #expect(fixture.textView.string == collapsed)
        #expect(fixture.records.records.isEmpty)

        fixture.undo.undo()
        #expect(fixture.textView.string == typed)
        #expect(fixture.records.records.records.first?.isChanged == true)
        #expect(fixture.records.savedText == collapsed)
        fixture.undo.undo()
        #expect(fixture.textView.string == expandedSample)
        #expect(fixture.records.records.records.count == 1)
        fixture.undo.undo()
        #expect(fixture.textView.string == sample)
        #expect(fixture.records.records.isEmpty)

        fixture.undo.redo()
        #expect(fixture.textView.string == expandedSample)
        #expect(fixture.records.records.records.first?.isChanged == false)
        #expect(fixture.records.savedText == sample)
        fixture.undo.redo()
        #expect(fixture.textView.string == typed)
        #expect(fixture.records.savedText == collapsed)
        fixture.undo.redo()
        #expect(fixture.textView.string == collapsed)
        #expect(fixture.records.records.isEmpty)
    }

    @Test func aPartialCollapseAllCollapsesTheValidRecordsAndUndoesInOneStep() {
        let fixture = Fixture()
        fixture.records.expand(line: 3)
        fixture.endEvent()
        fixture.records.expand(line: 1)
        fixture.endEvent()
        fixture.type("x", at: fixture.offset(of: "    2") + 5)
        fixture.endEvent()
        let before = fixture.textView.string
        #expect(!fixture.records.collapseAll())
        fixture.endEvent()
        #expect(fixture.textView.string.hasSuffix("\n\n{\"c\":3}\n"))
        #expect(fixture.records.records.records.count == 1)
        let problem = fixture.problems.last
        #expect(problem.map { NSLocationInRange($0.range.location, fixture.records.records.records[0].range) } == true)
        fixture.undo.undo()
        #expect(fixture.textView.string == before)
        #expect(fixture.records.records.records.count == 2)
    }

    @Test func aRefusedChangeMakesNoUndoStep() {
        let fixture = Fixture()
        fixture.editor.controller.allowsChange = { _ in false }
        fixture.records.expand(line: 1)
        #expect(fixture.textView.string == sample)
        #expect(fixture.records.records.isEmpty)
        #expect(!fixture.undo.canUndo)
    }

    @Test func changingTheExpanderWorksOutTheFileTextAgain() {
        let fixture = Fixture()
        fixture.records.toggle(line: 1)
        fixture.type(", 3", at: fixture.offset(of: "    2") + 5)
        #expect(fixture.records.fileText.text == "{\"a\":1}\n{\"b\":[1,2,3]}\n\n{\"c\":3}\n")
        fixture.records.expander = nil
        #expect(fixture.records.fileText.text == "{\"a\":1}\n{ \"b\": [ 1, 2, 3 ] }\n\n{\"c\":3}\n")
    }

    @Test func negativeLinesAreIgnored() {
        let fixture = Fixture()
        fixture.records.toggle(line: -1)
        fixture.records.expand(line: -1)
        #expect(fixture.textView.string == sample)
    }

    @Test func undoStepsAreNamed() {
        let fixture = Fixture()
        fixture.records.toggle(line: 1)
        fixture.endEvent()
        #expect(fixture.undo.undoActionName == "Expand Record")
        fixture.records.toggle(line: 1)
        fixture.endEvent()
        #expect(fixture.undo.undoActionName == "Collapse Record")
        fixture.records.expand(line: 1)
        fixture.endEvent()
        fixture.records.collapseAll()
        fixture.endEvent()
        #expect(fixture.undo.undoActionName == "Collapse All Records")
        fixture.records.replaceAll(with: "[]\n")
        fixture.endEvent()
        #expect(fixture.undo.undoActionName == "")
    }

    /// Removes or replaces `range` as the user would, through the text view, and checks that undo brings the record back.
    private func checkUndoBringsTheRecordBack(_ fixture: Fixture, change: () -> Void) {
        fixture.records.toggle(line: 1)
        fixture.endEvent()
        change()
        fixture.endEvent()
        let changed = fixture.textView.string
        #expect(fixture.records.records.isEmpty)
        #expect(fixture.records.savedText == changed)
        fixture.undo.undo()
        #expect(fixture.textView.string == expandedSample)
        #expect(fixture.records.records.records.map(\.range) == [NSRange(location: 8, length: expandedBody.utf16.count)])
        #expect(fixture.records.savedText == sample)
        fixture.undo.redo()
        #expect(fixture.textView.string == changed)
        #expect(fixture.records.records.isEmpty)
        fixture.undo.undo()
        #expect(fixture.records.savedText == sample)
    }

    @Test func undoingADeletedRecordBringsItBack() {
        let fixture = Fixture()
        checkUndoBringsTheRecordBack(fixture) {
            fixture.textView.setSelectedRange(NSRange(location: 8, length: expandedBody.utf16.count))
            fixture.textView.delete(nil)
            #expect(fixture.textView.string == "{\"a\":1}\n\n\n{\"c\":3}\n")
        }
    }

    @Test func undoingADeletionAroundARecordBringsItBack() {
        let fixture = Fixture()
        checkUndoBringsTheRecordBack(fixture) {
            fixture.textView.setSelectedRange(NSRange(location: 0, length: 8 + expandedBody.utf16.count + 1))
            fixture.textView.delete(nil)
            #expect(fixture.textView.string == "\n{\"c\":3}\n")
        }
    }

    @Test func undoingTypingOverARecordBringsItBack() {
        let fixture = Fixture()
        checkUndoBringsTheRecordBack(fixture) {
            fixture.type("z", at: fixture.offset(of: "{\"c\""))
            fixture.endEvent()
            fixture.undo.undo()
            fixture.endEvent()
            fixture.textView.setSelectedRange(NSRange(location: 8, length: expandedBody.utf16.count))
            fixture.textView.insertText("x", replacementRange: fixture.textView.selectedRange())
            #expect(fixture.textView.string == "{\"a\":1}\nx\n\n{\"c\":3}\n")
        }
    }

    /// NSTextView undoes a change to several places as one edit over everything between them, without asking first.
    /// That is safe because such a change is only allowed with no records expanded, and undo runs in order,
    /// so every record expanded since is collapsed again before the change itself is undone.
    @Test func undoingAChangeToSeveralPlacesKeepsTheRecordsRight() {
        let fixture = Fixture()
        let ranges = [NSRange(location: fixture.offset(of: "1}"), length: 1), NSRange(location: fixture.offset(of: "3}"), length: 1)]
        #expect(fixture.textView.shouldChangeText(inRanges: ranges.map { NSValue(range: $0) }, replacementStrings: ["7", "9"]))
        fixture.textView.textStorage?.beginEditing()
        fixture.textView.textStorage?.replaceCharacters(in: ranges[1], with: "9")
        fixture.textView.textStorage?.replaceCharacters(in: ranges[0], with: "7")
        fixture.textView.textStorage?.endEditing()
        fixture.textView.didChangeText()
        fixture.endEvent()
        let batch = "{\"a\":7}\n{\"b\": [1, 2]}\n\n{\"c\":9}\n"
        #expect(fixture.textView.string == batch)
        fixture.records.toggle(line: 1)
        fixture.endEvent()
        fixture.undo.undo()
        #expect(fixture.textView.string == batch)
        #expect(fixture.records.records.isEmpty)
        fixture.undo.undo()
        #expect(fixture.textView.string == sample)
        #expect(fixture.records.records.isEmpty)
        fixture.undo.redo()
        #expect(fixture.textView.string == batch)
        fixture.undo.redo()
        #expect(fixture.records.records.records.count == 1)
        #expect(fixture.records.savedText == batch)
    }

    @Test func theSavedPrefixIsTheStartOfTheFileText() {
        let fixture = Fixture()
        #expect(fixture.records.savedPrefix(5) == "{\"a\":")
        fixture.records.toggle(line: 1)
        #expect(fixture.records.savedPrefix(12) == String(sample.prefix(12)))
        #expect(fixture.records.savedPrefix(4096) == sample)
        #expect(fixture.records.savedPrefix(3) == "{\"a")
    }

    @Test func recordsKeepWorkingWithoutAnExpander() {
        let fixture = Fixture()
        fixture.records.toggle(line: 1)
        fixture.records.expander = nil
        #expect(fixture.records.mark(onLine: 1) == .expanded)
        #expect(fixture.records.mark(onLine: 0) == nil)
        let file = fixture.records.fileText
        let after = Diagnostic(range: NSRange(location: (sample as NSString).range(of: "{\"c\"").location, length: 1), message: "After.")
        #expect(fixture.records.editorDiagnostics([after], in: file).map(\.range.location) == [fixture.offset(of: "{\"c\"")])
        fixture.records.toggle(line: 1)
        #expect(fixture.textView.string == sample)
        #expect(fixture.records.records.isEmpty)
    }

    @Test func blankLinesHaveNoControl() {
        let fixture = Fixture("[1]\n \t\u{0B}\u{A0}\n[2]\n")
        #expect((0..<3).map { fixture.records.mark(onLine: $0) } == [.collapsed, nil, .collapsed])
    }

    @Test func theGutterControlsWorkWithAccessibility() throws {
        let fixture = Fixture()
        fixture.window.layoutIfNeeded()
        fixture.editor.gutter.layoutSubtreeIfNeeded()
        let gutter = fixture.editor.gutter
        // Pressing the ruler itself would show AppKit's ruler marker sheet.
        #expect(!gutter.accessibilityPerformPress())
        let controls = try #require(gutter.accessibilityChildren() as? [NSAccessibilityElement])
        let labels = controls.compactMap { $0.accessibilityLabel() }
        #expect(labels.contains("Expand record on line 2"))
        let control = try #require(controls.first { $0.accessibilityLabel() == "Expand record on line 2" })
        #expect(control.accessibilityRole() == .button)
        // On screen, line 2's control is below line 1's.
        let first = try #require(controls.first { $0.accessibilityLabel() == "Expand record on line 1" })
        #expect(control.accessibilityFrame().maxY <= first.accessibilityFrame().minY)
        #expect(gutter.accessibilityHitTest(NSPoint(x: control.accessibilityFrame().midX,
                                                    y: control.accessibilityFrame().midY)) as? NSAccessibilityElement === control)
        #expect(control.accessibilityPerformPress())
        #expect(fixture.textView.string == expandedSample)
        let after = try #require(gutter.accessibilityChildren() as? [NSAccessibilityElement])
        #expect(after.contains { $0.accessibilityLabel() == "Collapse record on line 2" })
    }

    /// Backspace at the start of an expanded record leaves it starting mid-line, as edits at a JSONL record's edges
    /// stay outside it. Its line then shows ▾, which collapses it, and nothing expands over it.
    @Test func undoingADeletionFromInsideARecordAcrossItsEndBringsItBack() {
        let fixture = Fixture("{\"a\":1}\n{\"b\":2}\n")
        fixture.records.toggle(line: 0)
        fixture.endEvent()
        let expanded = fixture.textView.string
        let before = fixture.records.records.records.map(\.range)
        fixture.textView.insertText("", replacementRange: NSRange(location: NSMaxRange(before[0]) - 1, length: 3))
        fixture.endEvent()
        let changed = (fixture.textView.string, fixture.records.records.records.map(\.range), fixture.records.savedText)
        fixture.undo.undo()
        fixture.endEvent()
        #expect(fixture.textView.string == expanded)
        #expect(fixture.records.records.records.map(\.range) == before)
        #expect(fixture.records.savedText == "{\"a\":1}\n{\"b\":2}\n")
        fixture.undo.redo()
        fixture.endEvent()
        #expect((fixture.textView.string, fixture.records.records.records.map(\.range), fixture.records.savedText) == changed)
    }

    @Test func typingInsideAndAroundARecordIsOneUndoStep() {
        for place in ["inside", "at the end", "after the line break"] {
            let fixture = Fixture()
            fixture.records.toggle(line: 1)
            fixture.endEvent()
            fixture.undo.removeAllActions()
            let record = fixture.records.records.records[0].range
            let caret = switch place {
            case "inside": record.location + 1
            case "at the end": NSMaxRange(record)
            default: NSMaxRange(record) + 1
            }
            fixture.textView.setSelectedRange(NSRange(location: caret, length: 0))
            for character in ["a", "b", "c"] {
                fixture.textView.insertText(character, replacementRange: fixture.textView.selectedRange())
                fixture.endEvent()
            }
            fixture.textView.deleteBackward(nil)
            fixture.endEvent()
            var steps = 0
            while fixture.undo.canUndo, steps < 10 {
                fixture.undo.undo()
                fixture.endEvent()
                steps += 1
            }
            #expect(steps == 1, "\(place)")
            #expect(fixture.textView.string == expandedSample, "\(place)")
            #expect(fixture.records.records.records.map(\.range) == [record], "\(place)")
        }
    }

    @Test func backspaceAtTheStartOfAnExpandedRecordThenToggle() {
        let fixture = Fixture("3\n5\n")
        fixture.records.toggle(line: 1)
        #expect(fixture.records.records.records.map(\.range) == [NSRange(location: 2, length: 1)])
        fixture.textView.insertText("", replacementRange: NSRange(location: 1, length: 1))
        #expect(fixture.textView.string == "35\n")
        #expect(fixture.records.records.records.map(\.range) == [NSRange(location: 1, length: 1)])
        #expect(fixture.records.mark(onLine: 0) == .expanded)
        fixture.records.expand(line: 0)
        #expect(fixture.textView.string == "35\n")
        #expect(fixture.records.records.records.count == 1)
        fixture.records.toggle(line: 0)
        #expect(fixture.textView.string == "35\n")
        #expect(fixture.records.records.isEmpty)
        #expect(fixture.records.savedText == "35\n")
    }
}
