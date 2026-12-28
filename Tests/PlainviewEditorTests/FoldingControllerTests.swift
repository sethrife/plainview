import AppKit
import Testing
import JSONBundle
import PlainviewKit
@testable import PlainviewEditor

private let sample = """
{
  "name": "plainview",
  "window": {
    "width": 900,
    "height": 600
  },
  "tabSize": 2
}
"""

@MainActor
private final class Fixture {
    let editor: EditorView
    let window: NSWindow
    var textView: NSTextView { editor.textView }

    init(_ text: String = sample) {
        writingToolsOffForTesting = true
        editor = EditorView(text: text, grammar: JSONLanguage().grammar)
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: 500),
                          styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = editor.scrollView
        window.makeFirstResponder(editor.textView)
        window.layoutIfNeeded()
    }

    /// One-based line numbers currently shown in the gutter.
    var shownLines: [Int] { editor.gutter.visibleLines().map { $0.line + 1 } }

    func offset(of string: String) -> Int { (textView.string as NSString).range(of: string).location }

    /// Waits until work already queued on the main queue, such as the deferred refresh, has run.
    func settle() async {
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
    }
}

@MainActor @Suite(.serialized) struct FoldingControllerTests {
    @Test func staysOnTextKit2() {
        let fixture = Fixture()
        fixture.editor.controller.toggle(line: 2)
        _ = fixture.shownLines
        #expect(fixture.textView.textLayoutManager != nil)
    }

    @Test func collapseAllAndExpandAllMoveTheCaretOut() {
        let fixture = Fixture()
        fixture.textView.setSelectedRange(NSRange(location: fixture.offset(of: "900"), length: 0))
        fixture.editor.controller.collapseAll()
        #expect(fixture.shownLines == [1, 2, 3, 7, 8])
        #expect(fixture.textView.selectedRange() == NSRange(location: fixture.offset(of: "\n    \"width\""), length: 0))
        #expect(fixture.textView.string == sample)
        fixture.editor.controller.expandAll()
        #expect(fixture.shownLines == [1, 2, 3, 4, 5, 6, 7, 8])
    }

    @Test func collapsingHidesLinesAndExpandingRestoresThem() {
        let fixture = Fixture()
        #expect(fixture.shownLines == [1, 2, 3, 4, 5, 6, 7, 8])
        fixture.editor.controller.toggle(line: 2)
        #expect(fixture.shownLines == [1, 2, 3, 7, 8])
        fixture.editor.controller.toggle(line: 2)
        #expect(fixture.shownLines == [1, 2, 3, 4, 5, 6, 7, 8])
    }

    @Test func followingLineMovesUpWhenCollapsed() throws {
        let fixture = Fixture()
        let before = try #require(fixture.editor.gutter.visibleLines().first { $0.line == 3 })
        fixture.editor.controller.toggle(line: 2)
        let after = try #require(fixture.editor.gutter.visibleLines().first { $0.line == 6 })
        #expect(abs(before.y - after.y) < 0.5)
    }

    @Test func collapsingNeverChangesText() {
        let fixture = Fixture()
        fixture.editor.controller.toggle(line: 2)
        #expect(fixture.textView.string == sample)
        #expect(fixture.textView.undoManager?.canUndo != true)
    }

    @Test(arguments: [false, true])
    func copyingCopiesEverything(collapsed: Bool) {
        let fixture = Fixture()
        if collapsed { fixture.editor.controller.toggle(line: 2) }
        fixture.textView.selectAll(nil)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let types = fixture.textView.writablePasteboardTypes
        board.declareTypes(types, owner: nil)
        #expect(fixture.textView.writeSelection(to: board, types: types))
        #expect(board.string(forType: .string) == sample)
    }

    @Test func selectingHiddenTextExpandsIt() {
        let fixture = Fixture()
        fixture.editor.controller.toggle(line: 2)
        fixture.textView.setSelectedRange((sample as NSString).range(of: "height"))
        #expect(fixture.shownLines == [1, 2, 3, 4, 5, 6, 7, 8])
        #expect(fixture.textView.selectedRange() == (sample as NSString).range(of: "height"))
    }

    @Test func arrowKeysStepOverCollapsedText() {
        let fixture = Fixture()
        fixture.editor.controller.toggle(line: 2)
        let headerEnd = fixture.offset(of: "\"window\": {") + 11
        let nextLine = fixture.offset(of: "  \"tabSize\"")
        fixture.textView.setSelectedRange(NSRange(location: headerEnd, length: 0))
        fixture.textView.moveRight(nil)
        #expect(fixture.textView.selectedRange().location == nextLine)
        fixture.textView.moveLeft(nil)
        #expect(fixture.textView.selectedRange().location == headerEnd)
        fixture.textView.moveDown(nil)
        #expect(fixture.editor.controller.lines.line(at: fixture.textView.selectedRange().location) == 6)
    }

    @Test func collapsingMovesTheCaretOutOfHiddenText() {
        let fixture = Fixture()
        fixture.textView.setSelectedRange(NSRange(location: fixture.offset(of: "900"), length: 0))
        fixture.editor.controller.toggle(line: 2)
        #expect(fixture.textView.selectedRange().location == fixture.offset(of: "\"window\": {") + 11)
    }

    @Test func typingAboveKeepsTheRangeCollapsed() async {
        let fixture = Fixture()
        fixture.editor.controller.toggle(line: 2)
        fixture.textView.insertText("\n", replacementRange: NSRange(location: 1, length: 0))
        await fixture.settle()
        #expect(fixture.shownLines == [1, 2, 3, 4, 8, 9])
    }

    @Test func undoingAHiddenEditExpandsIt() async {
        let fixture = Fixture()
        fixture.textView.insertText("1", replacementRange: NSRange(location: fixture.offset(of: "900"), length: 0))
        fixture.editor.controller.toggle(line: 2)
        fixture.textView.undoManager?.undo()
        await fixture.settle()
        #expect(fixture.textView.string == sample)
        #expect(fixture.shownLines == [1, 2, 3, 4, 5, 6, 7, 8])
    }

    @Test func reportsEveryEditExactly() {
        let fixture = Fixture()
        var edits: [(NSRange, Int)] = []
        fixture.editor.controller.onEdit = { edits.append(($0, $1)) }
        fixture.textView.insertText("xy", replacementRange: NSRange(location: 3, length: 1))
        #expect(edits.count == 1)
        #expect(edits.first?.0 == NSRange(location: 3, length: 2))
        #expect(edits.first?.1 == 1)
    }

    @Test func lineLabelsCanBeLeftOut() {
        let controller = Fixture().editor.controller
        #expect(controller.number(ofLine: 4) == 5)
        controller.lineLabel = { $0 == 4 ? nil : $0 + 10 }
        #expect(controller.number(ofLine: 4) == nil)
        #expect(controller.number(ofLine: 1) == 11)
    }

    @Test func clickingARecordControlTogglesTheRecordNotTheFold() throws {
        let fixture = Fixture()
        let controller = fixture.editor.controller
        var toggled: [Int] = []
        controller.recordMark = { $0 == 2 ? .collapsed : nil }
        controller.onRecordToggle = { toggled.append($0) }
        fixture.editor.gutter.clickControl(onLine: 2)
        #expect(toggled == [2])
        let fold = try #require(controller.state.fold(atLine: 2))
        #expect(!controller.state.isCollapsed(fold))
        fixture.editor.gutter.clickControl(onLine: 0)
        #expect(toggled == [2])
        #expect(controller.state.isCollapsed(try #require(controller.state.fold(atLine: 0))))
    }
}
