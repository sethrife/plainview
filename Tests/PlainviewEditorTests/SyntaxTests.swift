import AppKit
import JSONBundle
import Testing
import PlainviewKit
@testable import PlainviewEditor

@MainActor @Suite(.serialized) struct SyntaxTests {
    /// The color or underline shown for the first occurrence of `string`.
    func shown(_ key: NSAttributedString.Key, _ string: String, _ editor: EditorView) -> Any? {
        let controller = editor.controller
        let text = editor.textView.string as NSString
        let target = text.range(of: string)
        let paragraph = text.paragraphRange(for: target)
        guard let storage = editor.textView.textContentStorage,
              let display = controller.textContentStorage(storage, textParagraphWith: paragraph) else { return nil }
        return display.attributedString.attribute(key, at: target.location - paragraph.location, effectiveRange: nil)
    }

    func waitUntil(_ condition: () -> Bool) async -> Bool {
        for _ in 0..<400 {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return false
    }

    @Test func colorsAreShownButNotStored() {
        let editor = EditorView(text: "{\"k\": 1}", grammar: JSONLanguage().grammar)
        #expect(shown(.foregroundColor, "\"k\"", editor) as? NSColor == TokenColors.color(for: .key))
        #expect(shown(.foregroundColor, "1", editor) as? NSColor == TokenColors.color(for: .number))
        let stored = editor.textView.textStorage?.attribute(.foregroundColor, at: 1, effectiveRange: nil) as? NSColor
        #expect(stored == .textColor)
    }

    @Test func colorsFollowEditsAndLanguageChanges() {
        let editor = EditorView(text: "[1]", grammar: JSONLanguage().grammar)
        editor.textView.insertText("true, ", replacementRange: NSRange(location: 1, length: 0))
        #expect(shown(.foregroundColor, "true", editor) as? NSColor == TokenColors.color(for: .literal))
        #expect(shown(.foregroundColor, "1", editor) as? NSColor == TokenColors.color(for: .number))
        editor.controller.grammar = nil
        #expect(shown(.foregroundColor, "true", editor) == nil)
    }

    @Test func longTextsParseInTheBackground() async throws {
        let editor = EditorView(text: "", grammar: nil)
        let controller = editor.controller
        controller.immediateParseLimit = 10
        editor.textView.string = "{\n  \"a\": [\n    1\n  ]\n}"
        controller.grammar = JSONLanguage().grammar
        #expect(controller.state.folds.isEmpty)
        #expect(await waitUntil { controller.state.folds.count == 2 })
        controller.toggle(line: 1)
        let collapsed = try #require(controller.state.hiddenRanges.first)

        // Right after typing, before the new parse arrives, positions have already moved.
        editor.textView.insertText("\n", replacementRange: NSRange(location: 1, length: 0))
        #expect(controller.state.hiddenRanges == [NSRange(location: collapsed.location + 1, length: collapsed.length)])
        #expect(controller.state.fold(atLine: 2) != nil)
        #expect(shown(.foregroundColor, "1", editor) as? NSColor == TokenColors.color(for: .number))

        editor.textView.insertText(" \"b\": {\n},", replacementRange: NSRange(location: 2, length: 0))
        #expect(await waitUntil { controller.state.folds.count == 3 })
        #expect(controller.state.hiddenRanges.count == 1)
    }

    @Test func tabInsertsSpacesWhenTheLanguageWantsThem() {
        let editor = EditorView(text: "a")
        func pressTab(at offset: Int) {
            editor.textView.setSelectedRange(NSRange(location: offset, length: 0))
            editor.textView.doCommand(by: #selector(NSResponder.insertTab(_:)))
        }
        pressTab(at: 0)
        #expect(editor.textView.string == "\ta")
        editor.controller.indentWidth = 2
        pressTab(at: 2)
        #expect(editor.textView.string == "\ta  ")
        pressTab(at: 1)
        #expect(editor.textView.string == "\t a  ")
    }

    @Test func problemsAreUnderlinedAndMoveWithEdits() {
        let editor = EditorView(text: "[1,\n x]", grammar: JSONLanguage().grammar)
        editor.controller.diagnostics = [Diagnostic(range: NSRange(location: 5, length: 1), message: "bad")]
        #expect(shown(.underlineColor, "x", editor) as? NSColor == .systemRed)
        editor.textView.insertText("22", replacementRange: NSRange(location: 1, length: 0))
        #expect(editor.controller.diagnostics.map(\.range.location) == [7])
        editor.textView.insertText("", replacementRange: NSRange(location: 7, length: 1))
        #expect(editor.controller.diagnostics.isEmpty)
    }
}
