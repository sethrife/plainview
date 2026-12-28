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

/// Edits, input methods, wrapping and clicks around a collapsed "window" section.
@MainActor @Suite(.serialized) final class CollapsedEditingTests {
    let editor = EditorView(text: sample, grammar: JSONLanguage().grammar)
    let window: NSWindow
    var textView: NSTextView { editor.textView }
    let headerEnd = (sample as NSString).range(of: "\"window\": {").location + 11
    let nextLine = (sample as NSString).range(of: "  \"tabSize\"").location
    let allLines = [1, 2, 3, 4, 5, 6, 7, 8]
    let collapsedLines = [1, 2, 3, 7, 8]

    init() {
        writingToolsOffForTesting = true
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: 500),
                          styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = editor.scrollView
        window.makeFirstResponder(editor.textView)
        window.layoutIfNeeded()
        editor.controller.toggle(line: 2)
    }

    var shownLines: [Int] { editor.gutter.visibleLines().map { $0.line + 1 } }

    func settle() async {
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
    }

    func placeCaret(_ location: Int) { textView.setSelectedRange(NSRange(location: location, length: 0)) }

    @Test func typingAtTheEndOfTheHeaderKeepsHiddenText() async {
        placeCaret(headerEnd)
        textView.insertText(" ", replacementRange: textView.selectedRange())
        await settle()
        #expect(textView.string == sample.replacingOccurrences(of: "\"window\": {", with: "\"window\": { "))
        #expect(shownLines == collapsedLines)
        textView.undoManager?.undo()
        await settle()
        #expect(textView.string == sample)
    }

    @Test func typingBeforeTheBracketOnTheHeaderLineKeepsItCollapsed() async {
        let key = (sample as NSString).range(of: "window").location
        textView.insertText("my", replacementRange: NSRange(location: key, length: 0))
        await settle()
        #expect(textView.string == sample.replacingOccurrences(of: "window", with: "mywindow"))
        #expect(shownLines == collapsedLines)
    }

    @Test func returnAtTheEndOfTheHeaderKeepsHiddenText() async {
        placeCaret(headerEnd)
        textView.insertNewline(nil)
        await settle()
        #expect(textView.string == sample.replacingOccurrences(of: "\"window\": {", with: "\"window\": {\n"))
        textView.undoManager?.undo()
        await settle()
        #expect(textView.string == sample)
    }

    @Test func deletingBackwardFromTheNextLineRemovesOneCharacterInView() async {
        placeCaret(nextLine)
        textView.deleteBackward(nil)
        await settle()
        #expect(textView.string == (sample as NSString).replacingCharacters(
            in: NSRange(location: nextLine - 1, length: 1), with: ""))
        #expect(shownLines == [1, 2, 3, 4, 5, 6, 7])
        textView.undoManager?.undo()
        await settle()
        #expect(textView.string == sample)
        #expect(shownLines == allLines)
    }

    @Test func deletingForwardFromTheHeaderRemovesOneCharacterInView() async {
        placeCaret(headerEnd)
        textView.deleteForward(nil)
        await settle()
        #expect(textView.string == (sample as NSString).replacingCharacters(
            in: NSRange(location: headerEnd, length: 1), with: ""))
        #expect(shownLines == [1, 2, 3, 4, 5, 6, 7])
    }

    @Test func wordMovementStepsOverCollapsedText() {
        placeCaret(headerEnd)
        textView.moveWordRight(nil)
        #expect(textView.selectedRange().location >= nextLine)
    }

    @Test func extendingTheSelectionDownIncludesCollapsedText() {
        placeCaret(headerEnd)
        textView.moveDownAndModifySelection(nil)
        #expect(textView.selectedRange().location == headerEnd)
        #expect(NSMaxRange(textView.selectedRange()) >= nextLine)
    }

    @Test func extendingTheSelectionRightCrossesCollapsedTextInOneStep() {
        placeCaret(headerEnd)
        textView.moveRightAndModifySelection(nil)
        #expect(textView.selectedRange() == NSRange(location: headerEnd, length: nextLine - headerEnd))
    }

    @Test func shrinkingTheSelectionCrossesCollapsedTextInOneStep() {
        placeCaret(headerEnd)
        textView.moveRightAndModifySelection(nil)
        textView.moveLeftAndModifySelection(nil)
        #expect(textView.selectedRange() == NSRange(location: headerEnd, length: 0))
    }

    @Test func extendingTheSelectionLeftCrossesCollapsedTextInOneStep() {
        placeCaret(nextLine)
        textView.moveLeftAndModifySelection(nil)
        #expect(textView.selectedRange() == NSRange(location: headerEnd, length: nextLine - headerEnd))
        #expect(shownLines == collapsedLines)
    }

    @Test func deletingASelectionAcrossCollapsedTextCanBeUndone() async {
        textView.setSelectedRange(NSRange(location: headerEnd, length: nextLine - headerEnd))
        textView.deleteBackward(nil)
        await settle()
        #expect((textView.string as NSString).length == (sample as NSString).length - (nextLine - headerEnd))
        textView.undoManager?.undo()
        await settle()
        #expect(textView.string == sample)
    }

    @Test func inputMethodAndEmojiAboveKeepTheRangeCollapsed() async {
        textView.setMarkedText("ni", selectedRange: NSRange(location: 2, length: 0),
                               replacementRange: NSRange(location: 1, length: 0))
        await settle()
        #expect(textView.hasMarkedText())
        textView.insertText("你😀", replacementRange: textView.markedRange())
        await settle()
        #expect(textView.string == "{你😀" + sample.dropFirst())
        #expect(shownLines == collapsedLines)
    }

    @Test func gutterFollowsWrappedLines() throws {
        textView.insertText(String(repeating: "word ", count: 60), replacementRange: NSRange(location: 1, length: 0))
        window.setContentSize(NSSize(width: 300, height: 500))
        window.layoutIfNeeded()
        let rows = editor.gutter.visibleLines()
        #expect(rows.map { $0.line + 1 } == collapsedLines)
        #expect(rows[1].y - rows[0].y > rows[0].height * 3)
    }

    @Test(arguments: [("", [1]), ("a", [1]), ("a\n", [1, 2]), ("a\n\n", [1, 2, 3]), ("\n", [1, 2])])
    func gutterNumbersTheEmptyLastLine(text: String, expected: [Int]) {
        let editor = EditorView(text: text)
        window.contentView = editor.scrollView
        window.layoutIfNeeded()
        let rows = editor.gutter.visibleLines()
        #expect(rows.map { $0.line + 1 } == expected)
        #expect(zip(rows, rows.dropFirst()).allSatisfy { $0.y < $1.y })
    }

    @Test func clickingTheControlToggles() throws {
        let gutter = editor.gutter
        func click() throws {
            let row = try #require(gutter.visibleLines().first { $0.line == 2 })
            let point = gutter.convert(NSPoint(x: gutter.ruleThickness - 10, y: row.y + row.height / 2), to: nil)
            let event = try #require(NSEvent.mouseEvent(
                with: .leftMouseDown, location: point, modifierFlags: [], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
            gutter.mouseDown(with: event)
        }
        try click()
        #expect(shownLines == allLines)
        try click()
        #expect(shownLines == collapsedLines)
    }
}
