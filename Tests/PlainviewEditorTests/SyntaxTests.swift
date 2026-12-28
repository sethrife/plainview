import AppKit
import CSVBundle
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

    /// Whether `string` shows in the normal text color.
    func isPlain(_ string: String, _ editor: EditorView) -> Bool {
        let color = shown(.foregroundColor, string, editor)
        return color == nil || color as? NSColor == .textColor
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

    @Test func aTokenizerColorsTextWithoutAGrammar() {
        let editor = EditorView(text: "name,age\nAda,36\n")
        editor.controller.tokenizer = CSVLanguage.csv.tokenizer
        #expect(shown(.foregroundColor, "name", editor) as? NSColor == TokenColors.color(for: .key))
        #expect(shown(.foregroundColor, ",", editor) as? NSColor == TokenColors.color(for: .comment))
        #expect(shown(.foregroundColor, "36", editor) as? NSColor == TokenColors.color(for: .number))
        #expect(isPlain("Ada", editor))
    }

    @Test func tokenizerColorsFollowEdits() {
        let editor = EditorView(text: "name,age\nAda,36\n")
        editor.controller.tokenizer = CSVLanguage.csv.tokenizer
        editor.textView.insertText("x", replacementRange: NSRange(location: ("name,age\nAda,36" as NSString).length, length: 0))
        #expect(isPlain("36x", editor))
        editor.controller.tokenizer = nil
        #expect(shown(.foregroundColor, "name", editor) == nil)
    }

    @Test func expandedRangesAreColoredAsExpandedRows() {
        let editor = EditorView(text: "id\nid: 7\n")
        editor.controller.expandedRanges = { [NSRange(location: 3, length: 5)] }
        editor.controller.tokenizer = CSVLanguage.csv.tokenizer
        #expect(shown(.foregroundColor, "id:", editor) as? NSColor == TokenColors.color(for: .key))
        #expect(shown(.foregroundColor, "7", editor) as? NSColor == TokenColors.color(for: .number))
    }

    @Test func longTextsTokenizeInTheBackground() async {
        let editor = EditorView(text: "")
        editor.controller.immediateParseLimit = 10
        editor.textView.string = "name,age\nAda,36\n"
        editor.controller.tokenizer = CSVLanguage.csv.tokenizer
        #expect(await waitUntil { shown(.foregroundColor, "36", editor) as? NSColor == TokenColors.color(for: .number) })
    }

    @Test func tokensMoveWithEditsUntilTheBackgroundRunCatchesUp() async {
        let editor = EditorView(text: "")
        editor.controller.immediateParseLimit = 10
        editor.textView.string = "name,age\nAda,36\n"
        editor.controller.tokenizer = CSVLanguage.csv.tokenizer
        #expect(await waitUntil { shown(.foregroundColor, "36", editor) as? NSColor == TokenColors.color(for: .number) })
        editor.textView.insertText("Bo,1\n", replacementRange: NSRange(location: 9, length: 0))
        // Before the new run: tokens after the edit moved, the header kept its place.
        #expect(shown(.foregroundColor, "36", editor) as? NSColor == TokenColors.color(for: .number))
        #expect(shown(.foregroundColor, "name", editor) as? NSColor == TokenColors.color(for: .key))
        #expect(isPlain("1", editor))
        #expect(await waitUntil { shown(.foregroundColor, "1", editor) as? NSColor == TokenColors.color(for: .number) })
        #expect(shown(.foregroundColor, "36", editor) as? NSColor == TokenColors.color(for: .number))
    }

    @Test func changingTheTokenizerRecolors() {
        let editor = EditorView(text: "a\tb,c\n1\t2,3\n")
        editor.controller.tokenizer = CSVLanguage.csv.tokenizer
        #expect(shown(.foregroundColor, ",", editor) as? NSColor == TokenColors.color(for: .comment))
        #expect(isPlain("2,3", editor))
        editor.controller.tokenizer = CSVLanguage.tsv.tokenizer
        #expect(shown(.foregroundColor, "\t", editor) as? NSColor == TokenColors.color(for: .comment))
        #expect(isPlain("2,3", editor))
        #expect(shown(.foregroundColor, "1", editor) as? NSColor == TokenColors.color(for: .number))
    }

    @Test func aGrammarWinsOverATokenizer() {
        let editor = EditorView(text: "[1, true]")
        editor.controller.tokenizer = CSVLanguage.csv.tokenizer
        #expect(shown(.foregroundColor, "[1", editor) as? NSColor == TokenColors.color(for: .key))
        #expect(shown(.foregroundColor, "true", editor) as? NSColor == TokenColors.color(for: .key))
        editor.controller.grammar = JSONLanguage().grammar
        #expect(shown(.foregroundColor, "true", editor) as? NSColor == TokenColors.color(for: .literal))
        #expect(isPlain(",", editor))
        editor.textView.insertText(" ", replacementRange: NSRange(location: 1, length: 0))
        #expect(shown(.foregroundColor, "true", editor) as? NSColor == TokenColors.color(for: .literal))
        editor.controller.grammar = nil
        #expect(shown(.foregroundColor, "true", editor) as? NSColor == TokenColors.color(for: .key))
        #expect(shown(.foregroundColor, ",", editor) as? NSColor == TokenColors.color(for: .comment))
    }

    @Test func tokensFollowEditsOrGoWhenTouched() {
        let token = Token(range: NSRange(location: 10, length: 4), kind: .number)
        // Before the token: moves.
        #expect(token.moved(by: NSRange(location: 2, length: 3), delta: 3)?.range == NSRange(location: 13, length: 4))
        #expect(token.moved(by: NSRange(location: 2, length: 0), delta: -8)?.range == NSRange(location: 2, length: 4))
        // Right before or after it: moves or stays.
        #expect(token.moved(by: NSRange(location: 10, length: 1), delta: 1)?.range == NSRange(location: 11, length: 4))
        #expect(token.moved(by: NSRange(location: 14, length: 1), delta: 1) == token)
        // Inside or across it: gone.
        #expect(token.moved(by: NSRange(location: 11, length: 1), delta: 1) == nil)
        #expect(token.moved(by: NSRange(location: 9, length: 0), delta: -2) == nil)
    }

    @Test func editsKeepTokensSortedAndInTheText() async {
        var generator = SystemRandomNumberGenerator()
        let editor = EditorView(text: "")
        editor.controller.immediateParseLimit = 0
        editor.textView.string = String(repeating: "name,\"a\nb\",3\n1,2,3.5\n", count: 20)
        editor.controller.tokenizer = CSVLanguage.csv.tokenizer
        #expect(await waitUntil { !editor.controller.plainTokens.isEmpty })
        // With no pause between them, every edit only moves the tokens.
        for _ in 0..<200 {
            let length = (editor.textView.string as NSString).length
            let location = Int.random(in: 0...length, using: &generator)
            let range = NSRange(location: location, length: Int.random(in: 0...min(3, length - location), using: &generator))
            let insert = ["", "x", ",", "\"", "\n", "12"].randomElement(using: &generator)!
            let before = editor.controller.plainTokens
            editor.textView.insertText(insert, replacementRange: range)
            let tokens = editor.controller.plainTokens
            let edited = NSRange(location: location, length: insert.utf16.count)
            #expect(tokens == before.compactMap { $0.moved(by: edited, delta: insert.utf16.count - range.length) })
            let newLength = (editor.textView.string as NSString).length
            #expect(zip(tokens, tokens.dropFirst()).allSatisfy { NSMaxRange($0.range) <= $1.range.location })
            #expect(tokens.allSatisfy { $0.range.location >= 0 && NSMaxRange($0.range) <= newLength })
        }
    }

    @Test func changedRangeCoversOnlyDifferingTokens() {
        func token(_ location: Int, _ length: Int, _ kind: TokenKind = .number) -> Token {
            Token(range: NSRange(location: location, length: length), kind: kind)
        }
        let old = [token(0, 2, .key), token(5, 1), token(9, 2)]
        #expect(FoldingController.changedRange(from: old, to: old) == nil)
        #expect(FoldingController.changedRange(from: old, to: [token(0, 2, .key), token(5, 2), token(9, 2)])
                == NSRange(location: 5, length: 2))
        #expect(FoldingController.changedRange(from: old, to: [token(0, 2, .key), token(9, 2)]) == NSRange(location: 5, length: 1))
        #expect(FoldingController.changedRange(from: [], to: old) == NSRange(location: 0, length: 11))
        #expect(FoldingController.changedRange(from: old, to: []) == NSRange(location: 0, length: 11))
        #expect(FoldingController.changedRange(from: old, to: [token(0, 2, .key), token(3, 1), token(5, 1), token(9, 2)])
                == NSRange(location: 3, length: 1))
        #expect(FoldingController.changedRange(from: old, to: [token(1, 3), token(9, 2)]) == NSRange(location: 0, length: 6))
    }

    // MARK: What TextKit shows

    /// An editor in a window, so TextKit lays out and keeps the colored paragraphs, with texts over 10 characters
    /// colored in the background.
    func windowedEditor(_ text: String) -> (EditorView, NSWindow) {
        writingToolsOffForTesting = true
        let editor = EditorView(text: "")
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.titled],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = editor.scrollView
        editor.controller.immediateParseLimit = 10
        editor.textView.string = text
        return (editor, window)
    }

    /// The color TextKit has kept for the first occurrence of `string`, which is what's drawn until it is told to redraw.
    func displayed(_ string: String, _ editor: EditorView) -> NSColor? {
        let storage = editor.textView.textContentStorage!
        let target = (editor.textView.string as NSString).range(of: string).location
        var color: NSColor?
        storage.enumerateTextElements(from: storage.documentRange.location, options: []) { element in
            guard let paragraph = element as? NSTextParagraph, let range = paragraph.elementRange else { return true }
            let start = storage.offset(from: storage.documentRange.location, to: range.location)
            let end = storage.offset(from: storage.documentRange.location, to: range.endLocation)
            guard target >= start, target < end else { return true }
            color = paragraph.attributedString.attribute(.foregroundColor, at: target - start, effectiveRange: nil) as? NSColor
            return false
        }
        return color
    }

    /// Whether `shows` comes to hold within about two seconds, laying out what TextKit shows before each look, as
    /// colors worked out in the background arrive a while after the change.
    func settle(_ editor: EditorView, until shows: () -> Bool) async -> Bool {
        let layout = editor.textView.textLayoutManager!
        for _ in 0..<400 {
            layout.ensureLayout(for: layout.documentRange)
            if shows() { return true }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return false
    }

    /// What the window does when the separator changes: the new tokenizer, then no grammar again.
    @Test func changingTheSeparatorOfALongTextRedrawsRowsThatLoseTheirColors() async {
        for clearsGrammarFirst in [false, true] {
            let (editor, window) = windowedEditor("a,b\n1,2\nx,y\n")
            defer { window.close() }
            editor.controller.tokenizer = CSVLanguage.csv.tokenizer
            #expect(await settle(editor) { displayed("2", editor) == TokenColors.color(for: .number) })
            let semicolons = CSVLanguage.csv.configured(separator: ";", firstRowIsHeader: true).tokenizer
            if clearsGrammarFirst { editor.controller.grammar = nil }
            editor.controller.tokenizer = semicolons
            if !clearsGrammarFirst { editor.controller.grammar = nil }
            // The new tokens have arrived, none a number, and the row that had one is drawn without it.
            #expect(await settle(editor) {
                let tokens = editor.controller.plainTokens
                return !tokens.isEmpty && tokens.allSatisfy { $0.kind != .number }
                    && displayed("2", editor) != TokenColors.color(for: .number)
            }, "clears grammar first: \(clearsGrammarFirst)")
        }
    }

    @Test func noGrammarAgainKeepsTheTokensDrawn() async {
        let (editor, window) = windowedEditor("a,b\n1,2\nx,y\n")
        defer { window.close() }
        let tokenizer = FixedTokenizer()
        tokenizer.tokens = [Token(range: NSRange(location: 6, length: 1), kind: .number)]
        editor.controller.tokenizer = tokenizer
        #expect(await settle(editor) { displayed("2", editor) == TokenColors.color(for: .number) })
        // Only the last row has a token now, so only a diff from the tokens drawn redraws the row before it.
        tokenizer.tokens = [Token(range: NSRange(location: 8, length: 1), kind: .key)]
        editor.controller.grammar = nil
        editor.controller.tokenizer = tokenizer
        #expect(await settle(editor) {
            displayed("x", editor) == TokenColors.color(for: .key) && displayed("2", editor) != TokenColors.color(for: .number)
        })
    }
}

extension Token {
    /// Follows an edit, as the editor moves its tokens: nil when the edit touched the token itself.
    func moved(by editedRange: NSRange, delta: Int) -> Token? {
        if editedRange.location >= NSMaxRange(range) { return self }
        guard NSMaxRange(editedRange) - delta <= range.location else { return nil }
        return Token(range: NSRange(location: range.location + delta, length: range.length), kind: kind)
    }
}

/// Gives whatever tokens it is set to.
private final class FixedTokenizer: Tokenizer, @unchecked Sendable {
    var tokens: [Token] = []
    func tokens(in text: String, expanded: [NSRange]) -> [Token] { tokens }
}
