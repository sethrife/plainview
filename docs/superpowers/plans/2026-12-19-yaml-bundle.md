# YAML Bundle Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Add a YAML bundle with coloring, collapsing, formatting that keeps comments, validation, Sort Keys and Convert to JSON.

**Architecture:** libyaml reads the data and reports exact positions of every token, so the formatter and sorter only move text and change spacing. Both then read their own result and refuse if data or comments differ. Tree-sitter does coloring and collapsing, because it copes with unfinished text.

**Tech Stack:** Swift 6.4, AppKit, Swift Testing, Yams 6.4 (MIT, for the libyaml it contains), a patched copy of tree-sitter-yaml 0.7.2 (MIT).

**Spec:** `docs/superpowers/specs/2026-12-19-plainview-design.md`

---

## Background

- This is plan 4 of 5. Releases are plan 5.
- `YAMLBundle` imports `CYaml`, the C module inside the Yams package, because Yams itself does not expose tokens or end positions.
- libyaml counts Unicode scalars, editor ranges are UTF-16. `YAMLSource` converts between them.
- libyaml gives lists at the same column as their key no start or end token. The formatter calls these implicit.
- Values follow YAML 1.2, so `yes`, `no` and dates are text and `007` is 7.
- libyaml follows YAML 1.1 and rejects some rare 1.2 syntax. It also reads `{?a: 1}` as the key `a`.
- Collect output in an array of scalars, not in a `String.UnicodeScalarView`. Appending to the view copies it each time, which made formatting a 4.9 MB file take 53 seconds instead of 1.7.

Create a branch before Task 1:

```bash
cd /Users/srife/Projects/Plainview
git switch -c yaml-bundle
```

---

### Task 1: Tab key and re-parsing

YAML does not allow tabs for indentation, so the Tab key would create errors. Re-parsing now starts over when the result contains an error, because Tree-sitter can keep damaged parts of the old tree. The stricter JSON test covers that; it may pass by luck before the change.

**Files (create, or replace with the content shown):**
- `Tests/JSONBundleTests/JSONTests.swift`
- `Tests/PlainviewEditorTests/SyntaxTests.swift`
- `Sources/PlainviewKit/LanguageBundle.swift`
- `Sources/PlainviewKit/Grammar.swift`
- `Sources/PlainviewEditor/FoldingController.swift`

- [ ] **Step 1: Write the failing tests**

`Tests/JSONBundleTests/JSONTests.swift`:

```swift
import Foundation
import Testing
import PlainviewKit
@testable import JSONBundle

private let json = JSONLanguage()

private func format(_ text: String, _ width: Int = 2) throws -> String {
    try #require(json.formatter).format(text, options: FormatOptions(tabWidth: width))
}

private func run(_ id: String, _ text: String) throws -> BundleCommand.Result {
    try #require(json.commands.first { $0.id == id }).run(text, FormatOptions(tabWidth: 2))
}

private func problems(_ text: String) -> [Diagnostic] { json.validator?.validate(text) ?? [] }

/// A random JSON document with random spacing, and the same document without any.
private func randomJSON(depth: Int = 0) -> String {
    func space() -> String { ["", " ", "\n", "\t ", "\r\n"].randomElement()! }
    let scalars = ["1", "-0", "1.50", "1E+9", "12345678901234567890.1", "true", "null", "\"\"", "\"a\\u00e9 \\\\ \\\"\"", "\"é😀, {\"", "\"\\ud800\""]
    let kind = depth > 4 ? 0 : Int.random(in: 0...2)
    switch kind {
    case 1:
        let items = (0..<Int.random(in: 0...4)).map { _ in space() + randomJSON(depth: depth + 1) + space() }
        return "[" + items.joined(separator: ",") + space() + "]"
    case 2:
        let items = (0..<Int.random(in: 0...4)).map { _ in
            space() + ["\"b\"", "\"a\"", "\"a\"", "\"\\u0061\"", "\"z y\""].randomElement()! + space() + ":" + space() + randomJSON(depth: depth + 1)
        }
        return "{" + items.joined(separator: ",") + space() + "}"
    default: return scalars.randomElement()!
    }
}

@Test func formatsWithTheTabWidth() throws {
    #expect(try format(#"{"b":[1,{}, []],"a":"x"}"#) == """
        {
          "b": [
            1,
            {},
            []
          ],
          "a": "x"
        }
        """)
    #expect(try format("[1]\n", 4) == "[\n    1\n]\n")
}

@Test func formattingKeepsTheDataAndIsStable() throws {
    for _ in 0..<2000 {
        let text = randomJSON()
        let compact = JSONWriter.minified(try JSONReader.read(text).value)
        let formatted = try format(text)
        #expect(JSONWriter.minified(try JSONReader.read(formatted).value) == compact)
        #expect(try format(formatted) == formatted)
        // Only spacing outside strings may differ.
        let strip: (String) -> String = { $0.filter { !$0.isWhitespace } }
        #expect(strip(formatted) == strip(text))
    }
}

@Test func exactNumbersAndDuplicateKeysSurvive() throws {
    let text = #"{"a":1.50,"a":12345678901234567890.1e+05}"#
    #expect(try run("json.minify", format(text)) == .replace(text))
}

@Test(arguments: [
    ("{\"a\" 1}", 5), ("{\"a\":1,}", 7), ("[1 2]", 3), ("[1,]", 3), ("{a:1}", 1), ("[01]", 1), ("[1.]", 3), ("[-]", 2),
    ("[tru]", 1), ("[\"a\\x\"]", 3), ("[\"a\nb\"]", 1), ("[1] 2", 4), ("[1", 1), ("// c\n1", 0), ("['a']", 1), ("[\"\\u12g4\"]", 2),
])
func reportsTheFirstError(text: String, location: Int) throws {
    let found = problems(text)
    #expect(found.count == 1)
    #expect(found.first?.severity == .error)
    #expect(found.first?.range.location == location, "\(text): \(found.first?.message ?? "")")
    #expect(throws: Diagnostic.self) { try format(text) }
    for command in json.commands { #expect(throws: Diagnostic.self) { try command.run(text, FormatOptions()) } }
}

@Test func acceptsAndRejectsTheSameTextAsFoundation() {
    let pieces = ["{", "}", "[", "]", ",", ":", "\"a\"", "\"b\"", "1", "-2.5e3", "true", "null", " ", "\n"]
    for _ in 0..<20000 {
        let text = (0..<Int.random(in: 1...9)).map { _ in pieces.randomElement()! }.joined()
        // Foundation accepts a trailing comma in arrays. Strict JSON does not.
        if text.contains(/,\s*\]/) { continue }
        let valid = (try? JSONSerialization.jsonObject(with: Data(text.utf8), options: .fragmentsAllowed)) != nil
        let ours = (try? JSONReader.read(text)) != nil
        #expect(ours == valid, "\(text)")
    }
}

@Test func emptyDocumentsHaveNoProblems() { #expect(problems("").isEmpty && problems(" \n").isEmpty) }

@Test func warnsAboutDuplicateKeysEvenWhenEscaped() {
    let found = problems(#"{"a":1,"\u0061":2,"b":{"a":3}}"#)
    #expect(found.map(\.severity) == [.warning])
    #expect(found.first?.range == NSRange(location: 7, length: 8))
}

@Test func veryDeepNestingIsAnErrorNotACrash() throws {
    #expect(problems(String(repeating: "[", count: 100_000)).count == 1)
    let depth = JSONReader.maximumDepth
    let deepest = String(repeating: "[", count: depth) + String(repeating: "]", count: depth)
    #expect(problems(deepest).isEmpty)
    #expect(try run("json.minify", format(deepest)) == .replace(deepest))
    for command in json.commands { #expect(throws: Never.self) { try command.run(deepest, FormatOptions()) } }
}

@Test func sortsKeysAtEveryLevelAndKeepsDuplicatesInOrder() throws {
    #expect(try run("json.sortKeys", #"{"b":{"d":1,"c":2},"a":1,"B":0,"a":2}"#) == .replace("""
        {
          "B": 0,
          "a": 1,
          "a": 2,
          "b": {
            "c": 2,
            "d": 1
          }
        }
        """))
}

@Test func convertsToYAML() throws {
    let text = #"{"name":"plain view","no":"yes","n":1.50,"list":[1,[2,"a: b"],{"k":[],"j":{"x":null}}],"e":"a\nb","empty":""}"#
    #expect(try run("json.toYAML", text) == .newDraft(text: """
        name: plain view
        "no": "yes"
        "n": 1.50
        list:
          - 1
          - - 2
            - "a: b"
          - k: []
            j:
              x: null
        e: "a\\nb"
        empty: ""

        """, bundleID: "yaml", notice: nil))
    #expect(throws: Diagnostic.self) { try run("json.toYAML", #"{"a":1,"a":2}"#) }
    #expect(throws: Diagnostic.self) { try run("json.toYAML", #"["\ud800"]"#) }
}

@Test func colorsTokens() throws {
    let text = #"{"k": ["s\n", 1, true]}"#
    let grammar = try #require(json.grammar)
    let tree = try #require(SyntaxTree.parse(text, grammar: grammar))
    var kinds: [String: TokenKind] = [:]
    for token in tree.tokens(in: NSRange(location: 0, length: text.utf16.count)) {
        kinds[(text as NSString).substring(with: token.range)] = token.kind
    }
    #expect(kinds == [#""k""#: .key, #""s\n""#: .string, #"\n"#: .escape, "1": .number, "true": .literal])
    #expect(tree.foldRanges().count == 2)
}

/// Edits usually break the text, and undoing them repairs it. Both must look like a fresh parse.
@Test func reparsingAfterEditsMatchesAFreshParse() throws {
    let grammar = try #require(json.grammar)
    for _ in 0..<300 {
        let original = randomJSON()
        let text = NSMutableString(string: original)
        var tree = try #require(SyntaxTree.parse(original, grammar: grammar))
        func replace(_ range: NSRange, with new: String) throws {
            text.replaceCharacters(in: range, with: new)
            let count = new.utf16.count
            tree = tree.edited(NSRange(location: range.location, length: count), delta: count - range.length)
            tree = try #require(SyntaxTree.parse(text as String, grammar: grammar, reusing: tree))
            let fresh = try #require(SyntaxTree.parse(text as String, grammar: grammar))
            let all = NSRange(location: 0, length: text.length)
            #expect(tree.tokens(in: all) == fresh.tokens(in: all), "\(text)")
            #expect(tree.foldRanges() == fresh.foldRanges(), "\(text)")
        }
        var undo: [(range: NSRange, text: String)] = []
        for _ in 0..<4 {
            let start = Int.random(in: 0...text.length)
            let range = NSRange(location: start, length: Int.random(in: 0...min(4, text.length - start)))
            let inserted = ["", "{", "\"", "1", "],", "\n", "é"].randomElement()!
            undo.append((NSRange(location: start, length: inserted.utf16.count), text.substring(with: range)))
            try replace(range, with: inserted)
        }
        for step in undo.reversed() { try replace(step.range, with: step.text) }
    }
}
```

`Tests/PlainviewEditorTests/SyntaxTests.swift`:

```swift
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
```

- [ ] **Step 2: Run the tests and see them fail**

Run: `swift test`
Expected: the build fails because the new code does not exist yet.

- [ ] **Step 3: Implement**

`Sources/PlainviewKit/LanguageBundle.swift`:

```swift
import Foundation

/// Support for one file type. Bundles receive text and return results; they never touch views or files.
public protocol LanguageBundle: Sendable {
    var info: BundleInfo { get }
    var grammar: Grammar? { get }
    var formatter: (any TextFormatter)? { get }
    var validator: (any TextValidator)? { get }
    var commands: [BundleCommand] { get }
}

public struct BundleInfo: Sendable, Hashable, Identifiable {
    public let id: String
    public let name: String
    /// Lowercase, without the dot.
    public let fileExtensions: [String]
    /// How many spaces the Tab key indents by. Nil means it inserts a tab.
    public let indentWidth: Int?

    public init(id: String, name: String, fileExtensions: [String], indentWidth: Int? = nil) {
        self.id = id
        self.name = name
        self.fileExtensions = fileExtensions
        self.indentWidth = indentWidth
    }
}

public struct FormatOptions: Sendable, Equatable {
    public var tabWidth: Int
    public init(tabWidth: Int = 4) { self.tabWidth = tabWidth }
}

/// A problem in the text. Ranges are UTF-16.
public struct Diagnostic: Sendable, Equatable, Error {
    public enum Severity: Sendable { case error, warning }
    public let range: NSRange
    public let severity: Severity
    public let message: String

    public init(range: NSRange, severity: Severity = .error, message: String) {
        self.range = range
        self.severity = severity
        self.message = message
    }
}

/// Throws a `Diagnostic` when the text is invalid, and never changes what the text means.
public protocol TextFormatter: Sendable {
    func format(_ text: String, options: FormatOptions) throws -> String
}

public protocol TextValidator: Sendable {
    func validate(_ text: String) -> [Diagnostic]
}

/// An action such as Minify. `run` throws a `Diagnostic` when the text is invalid.
public struct BundleCommand: Sendable, Identifiable {
    public enum Scope: Sendable { case document, selection }
    public enum Result: Sendable, Equatable {
        case replace(String)
        /// Opens a new draft of the given file type, with an optional message for the user.
        case newDraft(text: String, bundleID: String, notice: String?)
    }

    public let id: String
    public let title: String
    public let scope: Scope
    public let run: @Sendable (String, FormatOptions) throws -> Result

    public init(id: String, title: String, scope: Scope = .document,
                run: @escaping @Sendable (String, FormatOptions) throws -> Result) {
        self.id = id
        self.title = title
        self.scope = scope
        self.run = run
    }
}

/// The bundles built into the app.
public struct BundleRegistry: Sendable {
    public let bundles: [any LanguageBundle]

    public init(_ bundles: [any LanguageBundle]) { self.bundles = bundles }

    public func bundle(id: String) -> (any LanguageBundle)? { bundles.first { $0.info.id == id } }

    public func bundle(forExtension fileExtension: String) -> (any LanguageBundle)? {
        let wanted = fileExtension.lowercased()
        return bundles.first { $0.info.fileExtensions.contains(wanted) }
    }
}
```

`Sources/PlainviewKit/Grammar.swift`:

```swift
import Foundation
import SwiftTreeSitter

/// What a piece of text is, for coloring. Raw values are the capture names used in queries.
public enum TokenKind: String, Sendable, CaseIterable {
    case key, string, number, literal, escape, comment, anchor, tag
}

public struct Token: Sendable, Equatable {
    public let range: NSRange
    public let kind: TokenKind
}

/// A Tree-sitter parser with its coloring rules and the node types that can collapse.
public struct Grammar: Sendable {
    let language: Language
    let highlights: Query
    let foldTypes: Set<String>

    /// Capture names in `highlights` must be `TokenKind` raw values. Later patterns win where they overlap.
    public init(language: Language, highlights: String, foldTypes: Set<String>) throws {
        self.language = language
        self.highlights = try Query(language: language, data: Data(highlights.utf8))
        self.foldTypes = foldTypes
    }
}

/// A parsed document. `edit` keeps positions right until a fresh parse arrives.
public struct SyntaxTree: Sendable {
    let tree: Tree
    let grammar: Grammar

    /// Parses `text`, reusing an earlier tree that was kept up to date with `edit`.
    public static func parse(_ text: String, grammar: Grammar, reusing old: SyntaxTree? = nil) -> SyntaxTree? {
        let parser = Parser()
        guard (try? parser.setLanguage(grammar.language)) != nil,
              let data = text.data(using: .utf16LittleEndian) else { return nil }
        let result = parser.parse(tree: old?.tree) { byte, _ in
            byte < data.count ? data[byte..<min(byte + 65536, data.count)] : nil
        }
        guard let tree = result?.copy() else { return nil }
        // Tree-sitter can reuse damaged parts of an old tree, even after the text is valid again.
        if old != nil, tree.rootNode?.hasError != false { return parse(text, grammar: grammar) }
        return SyntaxTree(tree: tree, grammar: grammar)
    }

    /// Moves everything after an edit. `editedRange` is in the new text; `delta` is the change in length.
    public func edited(_ editedRange: NSRange, delta: Int) -> SyntaxTree {
        // Rows and columns are unused here, so only byte offsets need to be right.
        let edit = InputEdit(
            startByte: editedRange.location * 2, oldEndByte: (NSMaxRange(editedRange) - delta) * 2,
            newEndByte: NSMaxRange(editedRange) * 2, startPoint: .zero, oldEndPoint: .zero, newEndPoint: .zero)
        return tree.edit(edit).map { SyntaxTree(tree: $0, grammar: grammar) } ?? self
    }

    /// Tokens touching `range`, in the order they should be applied.
    public func tokens(in range: NSRange) -> [Token] {
        let cursor = grammar.highlights.execute(in: tree)
        cursor.setRange(range)
        var found: [(order: Int, token: Token)] = []
        while let match = cursor.next() {
            for capture in match.captures {
                guard let kind = capture.name.flatMap(TokenKind.init), capture.range.length > 0 else { continue }
                found.append((match.patternIndex, Token(range: capture.range, kind: kind)))
            }
        }
        return found.sorted { ($0.order, $0.token.range.location) < ($1.order, $1.token.range.location) }.map(\.token)
    }

    /// The smallest range covering everything that parsed differently. `old` must be up to date with `edited`.
    public func changedRange(from old: SyntaxTree) -> NSRange? {
        let ranges = tree.changedRanges(from: old.tree).map(\.bytes)
        guard let start = ranges.map(\.lowerBound).min(), let end = ranges.map(\.upperBound).max() else { return nil }
        return NSRange(location: Int(start) / 2, length: Int(end - start) / 2)
    }

    public func foldRanges() -> [FoldRange] {
        guard let cursor = tree.rootNode?.treeCursor else { return [] }
        var ranges: [FoldRange] = []
        while true {
            if let node = cursor.currentNode, node.childCount > 0, let type = node.nodeType,
               grammar.foldTypes.contains(type) {
                ranges.append(FoldRange(start: node.range.location, end: NSMaxRange(node.range)))
            }
            if cursor.goToFirstChild() { continue }
            while !cursor.gotoNextSibling() {
                if !cursor.gotoParent() { return ranges }
            }
        }
    }
}
```

`Sources/PlainviewEditor/FoldingController.swift`:

```swift
import AppKit
import PlainviewKit

/// Connects a TextKit 2 text view to collapsing, coloring and error underlines.
@MainActor
public final class FoldingController: NSObject {
    public let textView: NSTextView
    public private(set) var state = FoldState()
    public private(set) var lines = LineIndex("")
    public var onChange: (() -> Void)?

    /// Shorter texts parse at once, so colors never lag. Longer ones parse in the background.
    public var immediateParseLimit = 100_000

    /// How many spaces the Tab key indents by. Nil inserts a tab.
    public var indentWidth: Int?

    /// The language used for coloring and collapsing. Nil for plain text.
    public var grammar: Grammar? {
        didSet {
            tree = nil
            state.setFolds([])
            parse(text: textView.string, afterEdit: false)
        }
    }

    /// Problems to underline. They move with edits until new ones are set.
    public var diagnostics: [Diagnostic] = [] {
        didSet {
            guard diagnostics != oldValue else { return }
            for problem in oldValue + diagnostics { refresh(problem.range) }
            onChange?()
        }
    }

    private var tree: SyntaxTree?
    private var editCount = 0
    private var parseTask: Task<Void, Never>?
    private var staleRange: NSRange?
    private let layoutManager: NSTextLayoutManager
    private let contentStorage: NSTextContentStorage

    public init(textView: NSTextView, grammar: Grammar? = nil) {
        guard let layoutManager = textView.textLayoutManager,
              let contentStorage = textView.textContentStorage else {
            preconditionFailure("FoldingController needs a TextKit 2 text view")
        }
        self.textView = textView
        self.grammar = grammar
        self.layoutManager = layoutManager
        self.contentStorage = contentStorage
        super.init()
        contentStorage.delegate = self
        layoutManager.delegate = self
        textView.delegate = self
        textView.textStorage?.delegate = self
        lines = LineIndex(textView.string)
        parse(text: textView.string, afterEdit: false)
    }

    public func toggle(line: Int) {
        guard let fold = state.fold(atLine: line) else { return }
        state.toggle(fold)
        relayout(from: lines.range(ofLine: line).location, to: NSMaxRange(fold.hiddenRange))
        if state.isCollapsed(fold) { moveSelectionOut(of: fold.hiddenRange) }
        onChange?()
    }

    public func collapseAll() { changeAll { $0.collapseAll() } }

    public func expandAll() { changeAll { $0.expandAll() } }

    /// Keeps the text at the top of the view in sight.
    private func changeAll(_ change: (inout FoldState) -> Void) {
        let before = state.hiddenRanges
        let visible = textView.visibleRect
        let top = textView.characterIndexForInsertion(at: NSPoint(x: visible.minX, y: visible.minY + 1))
        change(&state)
        guard state.hiddenRanges != before else { return }
        relayout(from: 0, to: lines.length)
        let selection = textView.selectedRange()
        if let hidden = state.hiddenRange(containing: selection.location)
            ?? state.hiddenRanges.first(where: { NSIntersectionRange($0, selection).length > 0 }) {
            moveSelectionOut(of: hidden)
        }
        let anchor = state.hiddenRange(containing: top).map(endOfHeader(before:)) ?? top
        textView.scrollRangeToVisible(NSRange(location: anchor, length: 0))
        onChange?()
    }

    public func reveal(_ range: NSRange) {
        guard let first = state.hiddenRange(containing: range.location)
            ?? state.hiddenRanges.first(where: { NSIntersectionRange($0, range).length > 0 }) else { return }
        guard state.reveal(range) else { return }
        relayout(from: max(0, first.location - 1), to: max(NSMaxRange(first), NSMaxRange(range)))
        onChange?()
    }

    // MARK: Parsing

    private func parse(text: String, afterEdit: Bool) {
        parseTask?.cancel()
        guard let grammar else {
            if !afterEdit { refresh(NSRange(location: 0, length: lines.length)) }
            return
        }
        if lines.length <= immediateParseLimit {
            guard let new = SyntaxTree.parse(text, grammar: grammar, reusing: tree) else { return }
            install(new, folds: Fold.resolve(new.foldRanges(), in: text, lines: lines))
            return
        }
        parseTask = Task { [weak self] in
            // Waits for a pause in typing.
            if afterEdit { try? await Task.sleep(for: .milliseconds(50)) }
            guard !Task.isCancelled, let self else { return }
            let (text, lines, old, count) = (self.textView.string, self.lines, self.tree, self.editCount)
            let result = await Task.detached(priority: .userInitiated) { () -> (SyntaxTree, [Fold])? in
                guard let new = SyntaxTree.parse(text, grammar: grammar, reusing: old) else { return nil }
                return (new, Fold.resolve(new.foldRanges(), in: text, lines: lines))
            }.value
            // If the text changed meanwhile, a newer parse is already waiting.
            guard !Task.isCancelled, count == self.editCount, let (new, folds) = result else { return }
            self.install(new, folds: folds)
        }
    }

    private func install(_ new: SyntaxTree, folds: [Fold]) {
        let hiddenBefore = state.hiddenRanges
        let changed = tree.map { new.changedRange(from: $0) } ?? NSRange(location: 0, length: lines.length)
        tree = new
        state.setFolds(folds)
        if let changed { refresh(changed) }
        if state.hiddenRanges != hiddenBefore { refresh(NSRange(location: 0, length: lines.length)) }
        onChange?()
    }

    /// Redraws a range once the current edit has finished.
    private func refresh(_ range: NSRange) {
        if let stale = staleRange {
            staleRange = NSUnionRange(stale, range)
            return
        }
        staleRange = range
        DispatchQueue.main.async { [weak self] in
            guard let self, let stale = self.staleRange else { return }
            self.staleRange = nil
            let length = self.textView.textStorage?.length ?? 0
            let start = min(stale.location, length)
            self.relayout(from: start, to: max(start, min(NSMaxRange(stale), length)))
            self.onChange?()
        }
    }

    private func moveSelectionOut(of hidden: NSRange) {
        let selection = textView.selectedRange()
        let caretInside = selection.location >= hidden.location && selection.location < NSMaxRange(hidden)
        guard caretInside || NSIntersectionRange(selection, hidden).length > 0 else { return }
        textView.setSelectedRange(NSRange(location: endOfHeader(before: hidden), length: 0))
    }

    /// When one end of the selection moves into collapsed text, carries it across to the far side.
    /// Returns nil when neither end stayed put, or the moving end is in visible text.
    private func extending(_ old: NSRange, to new: NSRange) -> NSRange? {
        let start = new.location
        let end = NSMaxRange(new)
        if start == old.location, let hidden = state.hiddenRange(containing: end) {
            let target = end > NSMaxRange(old) ? NSMaxRange(hidden) : max(start, endOfHeader(before: hidden))
            return NSRange(location: start, length: target - start)
        }
        if end == NSMaxRange(old), let hidden = state.hiddenRange(containing: start) {
            let target = start < old.location ? endOfHeader(before: hidden) : min(end, NSMaxRange(hidden))
            return NSRange(location: target, length: end - target)
        }
        return nil
    }

    /// The caret position at the end of the visible line before a hidden range.
    private func endOfHeader(before hidden: NSRange) -> Int {
        let string = textView.string as NSString
        var contentsEnd = 0
        string.getLineStart(nil, end: nil, contentsEnd: &contentsEnd,
                            for: NSRange(location: hidden.location - 1, length: 0))
        return contentsEnd
    }

    /// Marks paragraphs as changed so TextKit asks again which ones to show.
    private func relayout(from start: Int, to end: Int) {
        guard let storage = textView.textStorage else { return }
        let range = (storage.string as NSString).lineRange(
            for: NSRange(location: start, length: min(end, storage.length) - start))
        contentStorage.performEditingTransaction {
            storage.edited(.editedAttributes, range: range, changeInLength: 0)
        }
        textView.needsDisplay = true
    }

    private func offset(of location: any NSTextLocation) -> Int {
        contentStorage.offset(from: contentStorage.documentRange.location, to: location)
    }
}

extension FoldingController: @MainActor NSTextContentStorageDelegate {
    /// Colors are added to what is displayed, never to the stored text.
    public func textContentStorage(
        _ textContentStorage: NSTextContentStorage, textParagraphWith range: NSRange
    ) -> NSTextParagraph? {
        guard let storage = textContentStorage.textStorage, range.length > 0 else { return nil }
        let tokens = tree?.tokens(in: range) ?? []
        let problems = diagnostics.filter { NSIntersectionRange($0.range, range).length > 0 }
        guard !tokens.isEmpty || !problems.isEmpty else { return nil }

        let text = NSMutableAttributedString(attributedString: storage.attributedSubstring(from: range))
        func add(_ attributes: [NSAttributedString.Key: Any], _ target: NSRange) {
            let visible = NSIntersectionRange(target, range)
            guard visible.length > 0 else { return }
            text.addAttributes(attributes, range: NSRange(location: visible.location - range.location, length: visible.length))
        }
        for token in tokens { add([.foregroundColor: TokenColors.color(for: token.kind)], token.range) }
        for problem in problems {
            add([.underlineStyle: NSUnderlineStyle([.thick, .patternDot]).rawValue,
                 .underlineColor: problem.severity == .error ? NSColor.systemRed : NSColor.systemOrange], problem.range)
        }
        return NSTextParagraph(attributedString: text)
    }

    public func textContentManager(
        _ textContentManager: NSTextContentManager,
        shouldEnumerate textElement: NSTextElement,
        options: NSTextContentManager.EnumerationOptions
    ) -> Bool {
        guard !state.hiddenRanges.isEmpty, let range = textElement.elementRange else { return true }
        return state.hiddenRange(containing: offset(of: range.location)) == nil
    }
}

extension FoldingController: @MainActor NSTextLayoutManagerDelegate {
    public func textLayoutManager(
        _ textLayoutManager: NSTextLayoutManager,
        textLayoutFragmentFor location: any NSTextLocation,
        in textElement: NSTextElement
    ) -> NSTextLayoutFragment {
        if let range = textElement.elementRange,
           let fold = state.fold(atLine: lines.line(at: offset(of: range.location))),
           state.isCollapsed(fold) {
            let fragment = CollapsedLineFragment(textElement: textElement, range: range)
            fragment.suffix = NSAttributedString(string: fold.suffix, attributes: [
                .font: textView.font ?? .monospacedSystemFont(ofSize: 13, weight: .regular),
                .foregroundColor: NSColor.secondaryLabelColor,
            ])
            return fragment
        }
        return NSTextLayoutFragment(textElement: textElement, range: textElement.elementRange)
    }
}

extension FoldingController: @MainActor NSTextStorageDelegate {
    /// Runs before AppKit widens the range to whole paragraphs, so `editedRange` is exact.
    public func textStorage(
        _ textStorage: NSTextStorage,
        willProcessEditing editedMask: NSTextStorageEditActions,
        range editedRange: NSRange,
        changeInLength delta: Int
    ) {
        guard editedMask.contains(.editedCharacters) else { return }
        editCount += 1
        let linesBefore = lines.count
        lines.update(text: textStorage.string as NSString, editedRange: editedRange, delta: delta)
        diagnostics = diagnostics.compactMap { $0.moved(by: editedRange, delta: delta) }

        let hiddenBefore = state.hiddenRanges
        state.applyEdit(editedRange: editedRange, delta: delta, lineDelta: lines.count - linesBefore)
        if !hiddenBefore.isEmpty { refresh(NSRange(location: 0, length: lines.length)) }
        tree = tree?.edited(editedRange, delta: delta)
        if grammar != nil {
            let text = lines.length <= immediateParseLimit ? textStorage.string : ""
            parse(text: text, afterEdit: true)
        }
        onChange?()
    }
}

extension Diagnostic {
    /// Follows an edit. Nil when the edit touched the problem itself.
    func moved(by editedRange: NSRange, delta: Int) -> Diagnostic? {
        if editedRange.location >= NSMaxRange(range) { return self }
        guard NSMaxRange(editedRange) - delta <= range.location else { return nil }
        let moved = NSRange(location: range.location + delta, length: range.length)
        return Diagnostic(range: moved, severity: severity, message: message)
    }
}

extension FoldingController: NSTextViewDelegate {
    public func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard selector == #selector(NSResponder.insertTab(_:)), let indentWidth else { return false }
        let selection = textView.selectedRange()
        let column = selection.location - lines.starts[lines.line(at: selection.location)]
        textView.insertText(String(repeating: " ", count: indentWidth - column % indentWidth), replacementRange: selection)
        return true
    }

    public func textView(
        _ textView: NSTextView,
        willChangeSelectionFromCharacterRanges oldRanges: [NSValue],
        toCharacterRanges newRanges: [NSValue]
    ) -> [NSValue] {
        guard newRanges.count == 1, let new = newRanges.first?.rangeValue else { return newRanges }
        if new.length > 0, let old = oldRanges.first?.rangeValue,
           let extended = extending(old, to: new) {
            return [NSValue(range: extended)]
        }
        guard let hidden = state.hiddenRange(containing: new.location) else { return newRanges }
        if new.length > 0 {
            // Find selects its match: show it.
            if NSMaxRange(new) <= NSMaxRange(hidden) { reveal(new) }
            return newRanges
        }
        // The caret steps over collapsed text.
        let old = oldRanges.first?.rangeValue.location ?? 0
        let header = endOfHeader(before: hidden)
        let target = old <= header && NSMaxRange(hidden) < lines.length ? NSMaxRange(hidden) : header
        return [NSValue(range: NSRange(location: target, length: 0))]
    }
}
```

- [ ] **Step 4: Run the tests and see them pass**

Run: `swift test`
Expected: all tests pass.

- [ ] **Commit**

```bash
git add -A Package.swift Package.resolved Sources Tests
git commit -m "feat: let languages indent with spaces"
```

### Task 2: YAML bundle

The random tests write documents in many styles and check that formatting and sorting are safe and stable.

**Files (create, or replace with the content shown):**
- `Package.swift`
- `Tests/YAMLBundleTests/YAMLTests.swift`
- `Sources/YAMLBundle/YAMLSource.swift`
- `Sources/YAMLBundle/YAMLParser.swift`
- `Sources/YAMLBundle/YAMLScalar.swift`
- `Sources/YAMLBundle/YAMLFormatter.swift`
- `Sources/YAMLBundle/YAMLSorter.swift`
- `Sources/YAMLBundle/JSONConverter.swift`
- `Sources/YAMLBundle/YAMLLanguage.swift`

- [ ] **Copy and patch the grammar**

The grammar's own package cannot be used: its manifest looks for `src/scanner.c` in the folder where the build starts, so as a dependency it is built without its scanner. The copy also fixes three faults. Line numbers were 16 bits wide, which broke coloring after line 32,767, and saving the state of deeply nested files could write past the end of its buffer. A comment after `|` or `>` was taken for the end of the string when the text was indented further than the comment.

```bash
rm -rf build/yaml-grammar
git clone -q -c advice.detachedHead=false --depth 1 --branch v0.7.2 https://github.com/tree-sitter-grammars/tree-sitter-yaml build/yaml-grammar
test "$(git -C build/yaml-grammar rev-parse HEAD)" = 7708026449bed86239b1cd5bce6e3c34dbca6415
mkdir -p Sources/TreeSitterYAML/include Sources/TreeSitterYAML/tree_sitter
cp build/yaml-grammar/src/{parser,scanner,schema.core}.c build/yaml-grammar/LICENSE Sources/TreeSitterYAML/
cp build/yaml-grammar/src/tree_sitter/*.h Sources/TreeSitterYAML/tree_sitter/
cp build/yaml-grammar/bindings/swift/TreeSitterYAML/yaml.h Sources/TreeSitterYAML/include/
perl -pi -e 's/\bint16_t\b/int32_t/g; s/size < TREE_SITTER_SERIALIZATION_BUFFER_SIZE/size + 2 * sizeof(int32_t) <= TREE_SITTER_SERIALIZATION_BUFFER_SIZE/; s/valid_symbols\[BL\] && scanner->cur_col <= cur_ind/valid_symbols[BL] && scanner->cur_row != scanner->row && scanner->cur_col <= cur_ind/' Sources/TreeSitterYAML/scanner.c
echo "b644bda4453b0f5fe804c40173f492a1c4b4892f638b2754c101d707c267d9d0  Sources/TreeSitterYAML/scanner.c" | shasum -a 256 -c
rm -rf build/yaml-grammar
```

Expected: `Sources/TreeSitterYAML/scanner.c: OK`

- [ ] **Step 1: Write the failing tests**

`Package.swift`:

```swift
// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Plainview",
    platforms: [.macOS(.v26)],
    dependencies: [
        // The JSON grammar refers to the wrapper by this address. Using another one gives two copies.
        .package(url: "https://github.com/ChimeHQ/SwiftTreeSitter", from: "0.10.0"),
        .package(url: "https://github.com/tree-sitter/tree-sitter-json", from: "0.24.8"),
        .package(url: "https://github.com/jpsim/Yams", from: "6.4.1"),
    ],
    targets: [
        .target(name: "PlainviewKit", dependencies: [.product(name: "SwiftTreeSitter", package: "SwiftTreeSitter")]),
        .target(name: "JSONBundle", dependencies: [
            "PlainviewKit",
            .product(name: "SwiftTreeSitter", package: "SwiftTreeSitter"),
            .product(name: "TreeSitterJSON", package: "tree-sitter-json"),
        ]),
        // A copy, because the grammar's own package leaves out scanner.c when used as a dependency.
        .target(name: "TreeSitterYAML", exclude: ["LICENSE", "schema.core.c"], cSettings: [.headerSearchPath(".")]),
        .target(name: "YAMLBundle", dependencies: [
            "PlainviewKit",
            .product(name: "SwiftTreeSitter", package: "SwiftTreeSitter"),
            "TreeSitterYAML",
            .product(name: "Yams", package: "Yams"),
        ]),
        .target(name: "PlainviewEditor", dependencies: ["PlainviewKit"]),
        .target(name: "PlainviewApp", dependencies: ["PlainviewEditor", "PlainviewKit", "JSONBundle"]),
        .executableTarget(name: "Plainview", dependencies: ["PlainviewApp"]),
        .testTarget(name: "PlainviewKitTests", dependencies: ["PlainviewKit"]),
        .testTarget(name: "JSONBundleTests", dependencies: ["JSONBundle", "PlainviewKit"]),
        .testTarget(name: "YAMLBundleTests", dependencies: ["YAMLBundle", "JSONBundle", "PlainviewKit"]),
        .testTarget(name: "PlainviewEditorTests", dependencies: ["PlainviewEditor", "PlainviewKit", "JSONBundle"]),
        .testTarget(name: "PlainviewAppTests", dependencies: ["PlainviewApp", "PlainviewEditor", "PlainviewKit"]),
    ]
)
```

`Tests/YAMLBundleTests/YAMLTests.swift`:

```swift
import Foundation
import JSONBundle
import PlainviewKit
import Testing
@testable import YAMLBundle

private let yaml = YAMLLanguage()

private func format(_ text: String) throws -> String {
    try #require(yaml.formatter).format(text, options: FormatOptions(tabWidth: 4))
}

private func run(_ id: String, _ text: String) throws -> BundleCommand.Result {
    try #require(yaml.commands.first { $0.id == id }).run(text, FormatOptions(tabWidth: 2))
}

private func sort(_ text: String) throws -> String {
    guard case .replace(let sorted) = try run("yaml.sortKeys", text) else { throw CancellationError() }
    return sorted
}

private func json(_ text: String) throws -> String {
    guard case .newDraft(let json, "json", _) = try run("yaml.toJSON", text) else { throw CancellationError() }
    return json.filter { !$0.isWhitespace }
}

private func problems(_ text: String) -> [Diagnostic] { yaml.validator?.validate(text) ?? [] }

// MARK: Format

@Test func formatFixesIndentationAndSpacing() throws {
    #expect(try format("""
        # top
        zeta:   1   # kept
        list:
        - 1
        -   k :  v  \u{20}
            # about m
            m:  |  # header
                   text
                     more
              # odd


        flow: [1,
         2, # two
            {b: 1,  a: 2}
         ]
        wrapped: one
            two
        """) == """
        # top
        zeta: 1   # kept
        list:
          - 1
          - k: v
            # about m
            m: |  # header
              text
                more
            # odd


        flow: [1,
          2, # two
          {b: 1,  a: 2}
        ]
        wrapped: one
          two
        """)
}

@Test func formatKeepsWhatItShould() throws {
    for text in [
        "", "\n", "# only\n", "a\n", "a: 1", "---\na: 1\n...\n---\n- b\n", "%YAML 1.1\n---\na: 1\n", "a: |2\n    x\n   y\n",
        "a: |+\n  x\n\n\nb: 1\n", "&k a: &v 1\nb: *v\n",
        "? - a\n: - b\n", "- - 1\n  - 2\n", "a: 'x # y'\nb: \"c: d\"\n", "é: 😀 # ü\n",
    ] {
        #expect(try format(text) == text)
    }
    // Without the space, this colon would belong to the alias.
    #expect(try format("- &x a\n- *x : 1\n") == "- &x a\n- *x : 1\n")
}

@Test(arguments: [
    ("a:\n\t- 1", 3, "tabs"), ("a: b: c", 4, "colon"), ("a: \"x", 3, "closing quote"), ("[1, 2", 4, "comma"),
    ("- 1\na: 2", 4, "list item"), ("a: @x", 3, "quotes"), ("a: *x", 3, "anchor"), ("b: 1\n\"b\": 2", 5, "Duplicate"),
    ("😀: \"\\q\"", 5, "escape"), ("a: \u{1B}", 3, "control"),
])
func reportsProblems(text: String, location: Int, word: String) throws {
    let found = problems(text)
    #expect(found.count == 1)
    #expect(found.first?.severity == .error)
    #expect(found.first?.range.location == location)
    #expect(found.first?.message.contains(word) == true, "\(found.first?.message ?? "")")
    #expect(throws: Diagnostic.self) { try format(text) }
    for command in yaml.commands { #expect(throws: Diagnostic.self) { try command.run(text, FormatOptions()) } }
}

@Test func validTextHasNoProblems() {
    for text in ["", " \n", "# c", "a: 1\nb: 1", "1: a\n\"1\": b", "x: &a {p: 1}\ny:\n  <<: *a\n  <<: *a\n", "a\n---\na"] {
        #expect(problems(text).isEmpty, "\(text)")
    }
}

@Test func veryDeepNestingIsAnErrorNotACrash() {
    #expect(problems(String(repeating: "[", count: 100_000)).count == 1)
    let deep = { String(repeating: "[", count: $0) + String(repeating: "]", count: $0) }
    #expect(problems(deep(501)).first?.message.contains("500") == true)
    #expect(problems(deep(499)).isEmpty)
    #expect(throws: Never.self) { try format(deep(499)) }
    for command in yaml.commands { #expect(throws: Never.self) { try command.run(deep(499), FormatOptions()) } }
}

// MARK: Sort Keys

@Test func sortMovesCommentsWithTheirEntries() throws {
    #expect(try sort("""
        # File header

        # about b
        b: 1 # one

        # about a
        a:
          - z: 1
            # about y
            y: |
              text
            # end of item
          - 2
          # deeper
        # end of file
        """) == """
        # File header

        # about a
        a:
          - # about y
            y: |
              text
            z: 1
            # end of item
          - 2
          # deeper

        # about b
        b: 1 # one
        # end of file
        """)
    #expect(try sort("{b: 1, a: {d: x, c}}") == "{a: {c, d: x}, b: 1}")
}

@Test func sortRefusesWhenItIsNotSafe() throws {
    for text in [
        "b: &x 1\na: *x\n", "{b: 1, # one\n a: 2}\n", "? b\n: 1\n? a\n: 2\n",
        "c: &x 1\nb: *x\na: &x 2\n",
    ] {
        #expect(throws: Diagnostic.self, "\(text)") { try sort(text) }
    }
    // Nothing has to move here.
    for text in ["a: &x 1\nb: *x\n", "? a\n: 1\nb: 2\n", "{a: 1, # one\n  b: 2}\n"] { #expect(try sort(text) == text) }
}

// MARK: Convert to JSON

@Test func convertsValues() throws {
    #expect(try json("""
        t: [true, False, yes, ~, null, 2024-01-01]
        n: [1, +1, 007, 0x1F, 0o17, 1., .5, -1.50e+3, 12345678901234567890.10]
        s: ["1", '~', !!str 1, "é\\n\\u0001"]
        1: {}
        """) == """
        {"t":[true,false,"yes",null,null,"2024-01-01"],"n":[1,1,7,31,15,1.0,0.5,-1.50e3,12345678901234567890.10],\
        "s":["1","~","1","é\\n\\u0001"],"1":{}}
        """)
}

@Test func convertFollowsAliasesAndMerges() throws {
    #expect(try json("base: &b {x: 1, y: 2}\nuse:\n  y: 3\n  <<: *b\n") == #"{"base":{"x":1,"y":2},"use":{"y":3,"x":1}}"#)
    // An anchor name can be used again.
    #expect(try json("- &a 1\n- *a\n- &a 2\n- *a\n") == "[1,1,2,2]")
}

@Test func convertSaysWhenCommentsAreLost() throws {
    guard case .newDraft(_, _, let notice) = try run("yaml.toJSON", "a: 1 # c") else { return }
    #expect(notice != nil)
    guard case .newDraft(_, _, let none) = try run("yaml.toJSON", "a: '# c'") else { return }
    #expect(none == nil)
}

@Test func convertRefusesWhatJSONCannotHold() {
    var bomb = "a0: &a0 [1, 1]\n"
    for level in 1...40 { bomb += "a\(level): &a\(level) [*a\(level - 1), *a\(level - 1)]\n" }
    for text in ["a\n---\nb\n", "a: .inf", "a: !Ref b", "[a, b]: 1", "1: a\n\"1\": b", "a: &a [*a]", "a: !!int b", "", bomb] {
        #expect(throws: Diagnostic.self, "\(text.prefix(40))") { try run("yaml.toJSON", text) }
    }
}

// MARK: Coloring and collapsing

@Test func colorsAndFolds() throws {
    let text = "# c\nk: s\nn: 1\nl:\n- true\n- &a !t x\nb: |\n  text\n"
    let grammar = try #require(yaml.grammar)
    let tree = try #require(SyntaxTree.parse(text, grammar: grammar))
    var kinds: [String: TokenKind] = [:]
    for token in tree.tokens(in: NSRange(location: 0, length: text.utf16.count)) {
        kinds[(text as NSString).substring(with: token.range).trimmingCharacters(in: .whitespacesAndNewlines)] = token.kind
    }
    #expect(kinds == ["# c": .comment, "k": .key, "s": .string, "n": .key, "1": .number, "l": .key, "true": .literal,
                      "&a": .anchor, "!t": .tag, "x": .string, "b": .key, "|\n  text": .string])
    let folds = Fold.resolve(tree.foldRanges(), in: text, lines: LineIndex(text))
    #expect(folds.map(\.headerLine) == [3, 6])
    #expect((text as NSString).substring(with: folds[0].hiddenRange) == "- true\n- &a !t x\n")
}

/// The grammar's scanner once counted lines in 16 bits, and wrote past its buffer in deep files.
@Test func colorsVeryLongAndVeryDeepFiles() throws {
    let grammar = try #require(yaml.grammar)
    let long = String(repeating: "- a: 1\n  b: 2\n", count: 35_000)
    let tree = try #require(SyntaxTree.parse(long, grammar: grammar))
    #expect(Fold.resolve(tree.foldRanges(), in: long, lines: LineIndex(long)).count == 35_000)
    let deep = (0..<600).map { String(repeating: " ", count: $0) + "a:\n" }.joined()
    #expect(SyntaxTree.parse(deep, grammar: grammar) != nil)
}

/// The grammar's scanner once took this comment for the end of the string.
@Test func colorsACommentAfterABlockHeader() throws {
    let text = "a: | # c\n            text\nb: 1\n"
    let grammar = try #require(yaml.grammar)
    let tree = try #require(SyntaxTree.parse(text, grammar: grammar))
    func kinds(_ part: String) -> [TokenKind] {
        let range = (text as NSString).range(of: part)
        return tree.tokens(in: range).filter { NSIntersectionRange($0.range, range) == range }.map(\.kind)
    }
    #expect(kinds("# c").last == .comment)
    #expect(kinds("text") == [.string])
    #expect(kinds("b").last == .key)
}

// MARK: Random documents

/// Writes random YAML in a random but valid style.
private struct RandomYAML {
    func blanks(_ range: ClosedRange<Int> = 1...3) -> String { String(repeating: " ", count: .random(in: range)) }
    func comment() -> String { [" # c\(Int.random(in: 0...99))", "", "", "  "].randomElement()! }
    func commentLine(_ column: Int) -> String {
        Int.random(in: 0...5) > 0 ? "" : String(repeating: " ", count: Bool.random() ? column : .random(in: 0...column)) + "# l\(Int.random(in: 0...99))\n"
            + (Bool.random() ? "\n" : "")
    }

    func flow(_ depth: Int) -> String {
        switch depth > 2 ? 0 : Int.random(in: 0...3) {
        case 1: "[" + (0..<Int.random(in: 0...3)).map { _ in flow(depth + 1) }.joined(separator: [",", ", ", ",\n   "].randomElement()!) + "]"
        case 2: "{" + ["b", "a", "c"].shuffled().prefix(.random(in: 0...3)).map { "\($0): " + flow(depth + 1) }.joined(separator: ", ") + "}"
        default: ["1", "x", "\"q # r\"", "'s'", "\"two\n      lines\"", "~", "a-b"].randomElement()!
        }
    }

    /// A value after a key or dash, ending its line.
    func value(_ column: Int, _ depth: Int, inList: Bool) -> String {
        let child = column + .random(in: 1...5)
        let margin = String(repeating: " ", count: child)
        switch depth > 3 ? Int.random(in: 0...3) : Int.random(in: 0...7) {
        case 0: return comment() + "\n"
        case 1: return blanks() + flow(0) + comment() + "\n"
        case 2:
            let header = ["|", ">", "|-", "|+", ">+"].randomElement()! + [" # h", ""].randomElement()!
            let lines = (0..<Int.random(in: 1...3)).map { _ in margin + ["t", "  # no", "a: b", "- c"].randomElement()! + "\n" }
            let first = margin + "t\n"
            return blanks() + header + "\n" + first + lines.joined(separator: ["", "\n"].randomElement()!) + ["", "\n", "\n\n"].randomElement()!
        case 3: return blanks() + ["plain text", "http://x.y/z", "two\n\(margin)lines"].randomElement()! + comment() + "\n"
        case 4, 5: return comment() + "\n" + commentLine(child) + margin + mapping(child, depth + 1)
        case 6 where inList:
            let gap = Int.random(in: 1...4)
            return String(repeating: " ", count: gap) + mapping(column + 1 + gap, depth + 1)
        default:
            let column = inList ? child : column + .random(in: 0...3)
            return comment() + "\n" + commentLine(column) + String(repeating: " ", count: column) + sequence(column, depth + 1)
        }
    }

    /// Both expect the first entry's indentation to be written already.
    func mapping(_ column: Int, _ depth: Int) -> String {
        let keys = ["b", "a", "\"k y\"", "d e", "1", "c"].shuffled().prefix(.random(in: 1...4))
        return keys.enumerated().map { index, key in
            (index == 0 ? "" : commentLine(column) + String(repeating: " ", count: column))
                + key + ["", "", " "].randomElement()! + ":" + value(column, depth, inList: false)
        }.joined()
    }

    func sequence(_ column: Int, _ depth: Int) -> String {
        (0..<Int.random(in: 1...3)).map { index in
            (index == 0 ? "" : commentLine(column) + String(repeating: " ", count: column)) + "-" + value(column, depth, inList: true)
        }.joined()
    }

    func document() -> String {
        commentLine(0) + (Bool.random() ? mapping(0, 0) : sequence(0, 0)) + commentLine(0)
    }
}

@Test func formattingAndSortingRandomDocumentsIsSafeAndStable() throws {
    var checked = 0
    for _ in 0..<1000 {
        let text = RandomYAML().document()
        guard problems(text).isEmpty else { continue }
        checked += 1
        // Both check their own result against the original and throw if anything differs.
        do {
            let formatted = try format(text)
            #expect(try format(formatted) == formatted, "\(text)")
            // Blank lines after a string that keeps them belong to it, so moving entries can be unsafe.
            guard let sorted = try? sort(text) else {
                #expect(text.contains("+"), "\(text)")
                continue
            }
            #expect(try sort(sorted) == sorted, "\(text)")
            #expect(try format(sorted) == sorted, "\(text)")
        } catch { Issue.record("\(error)\n\(text)"); return }
    }
    #expect(checked > 600, "\(checked)")
}

@Test func roundTripsThroughYAML() throws {
    let toYAML = try #require(JSONLanguage().commands.first { $0.id == "json.toYAML" })
    func random(_ depth: Int) -> String {
        switch depth > 3 ? 0 : Int.random(in: 0...2) {
        case 1: return "[" + (0..<Int.random(in: 0...3)).map { _ in random(depth + 1) }.joined(separator: ",") + "]"
        case 2: return "{" + ["\"a\"", "\"1\"", "\"null\"", "\"é:\"", "\"\""].shuffled().prefix(.random(in: 0...4))
            .map { $0 + ":" + random(depth + 1) }.joined(separator: ",") + "}"
        default: return ["1", "-0.50", "1e5", "true", "null", "\"yes\"", "\"#x\"", "\"-\"", "\"a\\nb\"", "\"0x1\"", "\"😀\""].randomElement()!
        }
    }
    for _ in 0..<1000 {
        let original = random(0)
        guard case .newDraft(let text, _, _) = try toYAML.run(original, FormatOptions()) else { return }
        #expect(try json(text) == original)
        #expect(try format(text) == text)
    }
}

/// Edits usually break the text, and undoing them repairs it. Both must look like a fresh parse.
@Test func reparsingAfterEditsMatchesAFreshParse() throws {
    let grammar = try #require(yaml.grammar)
    for _ in 0..<300 {
        let original = RandomYAML().document()
        let text = NSMutableString(string: original)
        var tree = try #require(SyntaxTree.parse(original, grammar: grammar))
        func replace(_ range: NSRange, with new: String) throws {
            text.replaceCharacters(in: range, with: new)
            let count = new.utf16.count
            tree = tree.edited(NSRange(location: range.location, length: count), delta: count - range.length)
            tree = try #require(SyntaxTree.parse(text as String, grammar: grammar, reusing: tree))
            let fresh = try #require(SyntaxTree.parse(text as String, grammar: grammar))
            let all = NSRange(location: 0, length: text.length)
            #expect(tree.tokens(in: all) == fresh.tokens(in: all), "\(text)")
            #expect(tree.foldRanges() == fresh.foldRanges(), "\(text)")
        }
        var undo: [(range: NSRange, text: String)] = []
        for _ in 0..<4 {
            let start = Int.random(in: 0...text.length)
            let range = NSRange(location: start, length: Int.random(in: 0...min(4, text.length - start)))
            let inserted = ["", ": ", "\"", "1", "\n  ", "\n", "é", "- "].randomElement()!
            undo.append((NSRange(location: start, length: inserted.utf16.count), text.substring(with: range)))
            try replace(range, with: inserted)
        }
        for step in undo.reversed() { try replace(step.range, with: step.text) }
    }
}
```

- [ ] **Step 2: Run the tests and see them fail**

Run: `swift test`
Expected: the build fails because the new code does not exist yet.

- [ ] **Step 3: Implement**

`Sources/YAMLBundle/YAMLSource.swift`:

```swift
import Foundation
import PlainviewKit

/// Document text as Unicode scalars, the unit libyaml counts in.
struct YAMLSource {
    let scalars: [Unicode.Scalar]
    /// The offset of each line's first scalar.
    let lineStarts: [Int]

    init(_ text: String) {
        scalars = Array(text.unicodeScalars)
        var starts = [0]
        for (index, scalar) in scalars.enumerated() where Self.isBreak(scalar) {
            if scalar == "\r", index + 1 < scalars.count, scalars[index + 1] == "\n" { continue }
            starts.append(index + 1)
        }
        lineStarts = starts
    }

    /// libyaml follows YAML 1.1, which has three more line breaks than usual.
    static func isBreak(_ scalar: Unicode.Scalar) -> Bool {
        scalar == "\n" || scalar == "\r" || scalar == "\u{85}" || scalar == "\u{2028}" || scalar == "\u{2029}"
    }

    static func isBlank(_ scalar: Unicode.Scalar) -> Bool { scalar == " " || scalar == "\t" }

    func line(at offset: Int) -> Int {
        var low = 0
        var high = lineStarts.count
        while high - low > 1 {
            let middle = (low + high) / 2
            if lineStarts[middle] <= offset { low = middle } else { high = middle }
        }
        return low
    }

    func column(of offset: Int) -> Int { offset - lineStarts[line(at: offset)] }

    func start(ofLine line: Int) -> Int { line < lineStarts.count ? lineStarts[line] : scalars.count }

    func isLineStart(_ offset: Int) -> Bool { offset == 0 || Self.isBreak(scalars[offset - 1]) }

    /// The first offset at or after `offset` that is not a space or tab.
    func skipBlanks(_ offset: Int) -> Int {
        var offset = offset
        while offset < scalars.count, Self.isBlank(scalars[offset]) { offset += 1 }
        return offset
    }

    func lineEnd(from offset: Int) -> Int {
        var offset = offset
        while offset < scalars.count, !Self.isBreak(scalars[offset]) { offset += 1 }
        return offset
    }

    func string(_ range: Range<Int>) -> String { String(scalars[range]) }

    /// Converts problems to diagnostics, whose ranges are UTF-16.
    func diagnostics(_ problems: [YAMLProblem]) -> [Diagnostic] {
        if problems.isEmpty { return [] }
        var offsets = [0]
        offsets.reserveCapacity(scalars.count + 1)
        for scalar in scalars { offsets.append(offsets[offsets.count - 1] + (scalar.value > 0xFFFF ? 2 : 1)) }
        return problems.map { problem in
            // Points at the last character when the text ends too early.
            let start = min(problem.range.lowerBound, max(0, scalars.count - 1))
            let end = min(max(problem.range.upperBound, start + 1), scalars.count)
            return Diagnostic(range: NSRange(location: offsets[start], length: offsets[end] - offsets[start]),
                              message: problem.message)
        }
    }
}

extension String {
    /// Collect scalars in an array and convert once. Appending to a string view piece by piece copies it every time.
    init(_ scalars: some Collection<Unicode.Scalar>) {
        var view = String.UnicodeScalarView()
        view.append(contentsOf: scalars)
        self.init(view)
    }
}

/// A problem at a range of scalars.
struct YAMLProblem: Error {
    enum Kind: Equatable { case other, unknownAlias(String) }
    let range: Range<Int>
    let message: String
    var kind = Kind.other
}
```

`Sources/YAMLBundle/YAMLParser.swift`:

```swift
import CYaml
import Foundation

struct YAMLToken {
    enum Kind {
        case other, documentMark, sequenceStart, mappingStart, blockEnd, flowOpen, flowClose, entry, key, value
        /// An alias, anchor or tag.
        case property
        case text, blockText, end
    }
    let kind: Kind
    let start: Int
    let end: Int
}

/// A parsed value, with its place in the text. Aliases are kept, not followed.
struct YAMLNode {
    enum Content {
        case scalar(String, isPlain: Bool)
        /// `target` is where the node with the anchor starts, because a name can be used again.
        case alias(String, target: Int)
        case sequence([YAMLNode])
        case mapping([(key: YAMLNode, value: YAMLNode)])
    }
    var content: Content
    var tag: String?
    var anchor: String?
    /// Starts at the anchor or tag, if there is one.
    let start: Int
    /// The end of the last value inside. A block string includes the blank lines after it.
    var end: Int
    var isFlow = false
}

/// Wraps libyaml, which needs a fixed address.
private final class LibYAML {
    let parser = UnsafeMutablePointer<yaml_parser_t>.allocate(capacity: 1)
    private let input: UnsafeMutableBufferPointer<UInt8>

    init(_ source: YAMLSource) {
        let bytes = Array(String(source.scalars).utf8)
        input = .allocate(capacity: max(1, bytes.count))
        _ = input.initialize(from: bytes)
        yaml_parser_initialize(parser)
        yaml_parser_set_encoding(parser, YAML_UTF8_ENCODING)
        yaml_parser_set_input_string(parser, input.baseAddress, bytes.count)
    }

    deinit {
        yaml_parser_delete(parser)
        parser.deallocate()
        input.deallocate()
    }
}

private func string(_ pointer: UnsafePointer<UInt8>?) -> String? { pointer.map { String(cString: $0) } }

/// A YAML file: its text, values, comments and tokens.
struct YAMLFile {
    static let maximumDepth = 500

    let source: YAMLSource
    private(set) var documents: [YAMLNode] = []
    private(set) var duplicateKeys: [YAMLProblem] = []

    /// Throws a `YAMLProblem` at the first error. Duplicate keys do not throw.
    init(reading text: String) throws {
        source = YAMLSource(text)
        let yaml = LibYAML(source)
        var anchors: [String: Int] = [:]
        while true {
            let event = try next(yaml)
            switch event.type {
            case YAML_STREAM_END_EVENT: return
            case YAML_DOCUMENT_START_EVENT:
                anchors = [:]
                documents.append(try node(from: next(yaml), yaml, depth: 0, anchors: &anchors))
            default: break
            }
        }
    }

    // MARK: Values

    /// What the tree needs from a libyaml event, copied so the event can be freed at once.
    private struct Event {
        let type: yaml_event_type_t
        let start: Int
        let end: Int
        var text = ""
        var anchor: String?
        var tag: String?
        var isPlain = false
        var isFlow = false
    }

    private func next(_ yaml: LibYAML) throws -> Event {
        var raw = yaml_event_t()
        guard yaml_parser_parse(yaml.parser, &raw) == 1 else { throw problem(yaml.parser.pointee) }
        defer { yaml_event_delete(&raw) }
        var event = Event(type: raw.type, start: Int(raw.start_mark.index), end: Int(raw.end_mark.index))
        switch raw.type {
        case YAML_SCALAR_EVENT:
            let scalar = raw.data.scalar
            event.text = String(decoding: UnsafeBufferPointer(start: scalar.value, count: Int(scalar.length)), as: UTF8.self)
            event.isPlain = scalar.style == YAML_PLAIN_SCALAR_STYLE
            (event.anchor, event.tag) = (string(scalar.anchor), string(scalar.tag))
        case YAML_ALIAS_EVENT: event.anchor = string(raw.data.alias.anchor)
        case YAML_SEQUENCE_START_EVENT:
            let sequence = raw.data.sequence_start
            (event.anchor, event.tag) = (string(sequence.anchor), string(sequence.tag))
            event.isFlow = sequence.style == YAML_FLOW_SEQUENCE_STYLE
        case YAML_MAPPING_START_EVENT:
            let mapping = raw.data.mapping_start
            (event.anchor, event.tag) = (string(mapping.anchor), string(mapping.tag))
            event.isFlow = mapping.style == YAML_FLOW_MAPPING_STYLE
        default: break
        }
        return event
    }

    private mutating func node(from event: Event, _ yaml: LibYAML, depth: Int, anchors: inout [String: Int]) throws -> YAMLNode {
        guard depth < Self.maximumDepth else {
            throw YAMLProblem(range: event.start..<event.start + 1, message: "Nested more than \(Self.maximumDepth) levels deep.")
        }
        var node = YAMLNode(content: .sequence([]), tag: event.tag, anchor: event.anchor,
                            start: event.start, end: event.end, isFlow: event.isFlow)
        if event.type == YAML_ALIAS_EVENT {
            let name = event.anchor ?? ""
            guard let target = anchors[name] else {
                throw YAMLProblem(range: event.start..<event.end, message: "No anchor named \(name) comes before this alias.",
                                  kind: .unknownAlias(name))
            }
            node.content = .alias(name, target: target)
            node.anchor = nil
            return node
        }
        if let anchor = event.anchor { anchors[anchor] = event.start }

        switch event.type {
        case YAML_SEQUENCE_START_EVENT:
            var items: [YAMLNode] = []
            while true {
                let event = try next(yaml)
                if event.type == YAML_SEQUENCE_END_EVENT {
                    node.end = node.isFlow ? event.end : items.last?.end ?? node.end
                    break
                }
                items.append(try self.node(from: event, yaml, depth: depth + 1, anchors: &anchors))
            }
            node.content = .sequence(items)
        case YAML_MAPPING_START_EVENT:
            var members: [(key: YAMLNode, value: YAMLNode)] = []
            var seen: Set<[UInt8]> = []
            while true {
                let event = try next(yaml)
                if event.type == YAML_MAPPING_END_EVENT {
                    node.end = node.isFlow ? event.end : members.last.map { max($0.key.end, $0.value.end) } ?? node.end
                    break
                }
                let key = try self.node(from: event, yaml, depth: depth + 1, anchors: &anchors)
                let value = try self.node(from: next(yaml), yaml, depth: depth + 1, anchors: &anchors)
                if !key.isMerge, !seen.insert(Array(key.signature(forKey: true).utf8)).inserted {
                    let name = source.string(key.start..<key.end)
                    duplicateKeys.append(YAMLProblem(range: key.start..<key.end, message: "Duplicate key \(name)."))
                }
                members.append((key, value))
            }
            node.content = .mapping(members)
        default:
            node.content = .scalar(event.text, isPlain: event.isPlain)
        }
        return node
    }

    // MARK: Tokens and comments

    func tokens() throws -> [YAMLToken] {
        let yaml = LibYAML(source)
        var tokens: [YAMLToken] = []
        while true {
            var raw = yaml_token_t()
            guard yaml_parser_scan(yaml.parser, &raw) == 1 else { throw problem(yaml.parser.pointee) }
            defer { yaml_token_delete(&raw) }
            let kind: YAMLToken.Kind = switch raw.type {
            case YAML_VERSION_DIRECTIVE_TOKEN, YAML_TAG_DIRECTIVE_TOKEN, YAML_DOCUMENT_START_TOKEN, YAML_DOCUMENT_END_TOKEN: .documentMark
            case YAML_BLOCK_SEQUENCE_START_TOKEN: .sequenceStart
            case YAML_BLOCK_MAPPING_START_TOKEN: .mappingStart
            case YAML_BLOCK_END_TOKEN: .blockEnd
            case YAML_FLOW_SEQUENCE_START_TOKEN, YAML_FLOW_MAPPING_START_TOKEN: .flowOpen
            case YAML_FLOW_SEQUENCE_END_TOKEN, YAML_FLOW_MAPPING_END_TOKEN: .flowClose
            case YAML_BLOCK_ENTRY_TOKEN: .entry
            case YAML_KEY_TOKEN: .key
            case YAML_VALUE_TOKEN: .value
            case YAML_ALIAS_TOKEN, YAML_ANCHOR_TOKEN, YAML_TAG_TOKEN: .property
            case YAML_SCALAR_TOKEN:
                [YAML_LITERAL_SCALAR_STYLE, YAML_FOLDED_SCALAR_STYLE].contains(raw.data.scalar.style) ? .blockText : .text
            case YAML_STREAM_END_TOKEN: .end
            default: .other
            }
            tokens.append(YAMLToken(kind: kind, start: Int(raw.start_mark.index), end: Int(raw.end_mark.index)))
            if kind == .end { return tokens }
        }
    }

    /// Every comment without trailing spaces, in order. libyaml skips comments, so they are what lies between tokens.
    func comments(_ tokens: [YAMLToken]) -> [Range<Int>] {
        var found: [Range<Int>] = []
        func add(at start: Int) -> Int {
            let lineEnd = source.lineEnd(from: start)
            var end = lineEnd
            while YAMLSource.isBlank(source.scalars[end - 1]) { end -= 1 }
            found.append(start..<end)
            return lineEnd
        }
        var position = 0
        for token in tokens {
            while position < token.start {
                position = source.scalars[position] == "#" ? add(at: position) : position + 1
            }
            if token.kind == .blockText {
                let header = token.start..<source.lineEnd(from: token.start)
                if let start = source.scalars[header].firstIndex(of: "#") { _ = add(at: start) }
            }
            position = max(position, token.end)
        }
        return found
    }

    // MARK: Errors

    private func problem(_ parser: yaml_parser_t) -> YAMLProblem {
        let problem = parser.problem.map { String(cString: $0) } ?? "This isn't valid YAML"
        let context = parser.context.map { String(cString: $0) } ?? ""
        let start = Int(parser.problem_mark.index)
        let contextStart = Int(parser.context_mark.index)
        func at(_ offset: Int, _ message: String) -> YAMLProblem { YAMLProblem(range: offset..<offset + 1, message: message) }

        if parser.error == YAML_READER_ERROR {
            // The reader counts bytes.
            var bytes = 0
            let offset = source.scalars.firstIndex { scalar in
                defer { bytes += UTF8.width(scalar) }
                return bytes >= Int(parser.problem_offset)
            }
            return at(offset ?? source.scalars.count, "YAML doesn't allow this control character.")
        }
        let character = start < source.scalars.count ? source.scalars[start] : nil
        switch problem {
        case "found character that cannot start any token":
            return at(start, character == "\t" ? "YAML doesn't allow tabs for indentation."
                : "Text can't start with \(character.map(String.init) ?? "this"). Put it in quotes.")
        case "mapping values are not allowed in this context":
            return at(start, "A colon isn't allowed here. Check the indentation, or put the text in quotes.")
        case "block sequence entries are not allowed in this context":
            return at(start, "A list item isn't allowed here. Check the indentation.")
        case "did not find expected key": return at(start, "Expected a key here. Check the indentation.")
        case "did not find expected '-' indicator": return at(start, "Expected a list item here. Check the indentation.")
        case "did not find expected <document start>": return at(start, "Expected the document to end here. Check the indentation.")
        case "could not find expected ':'": return at(contextStart, "Expected a colon after this key.")
        case "did not find expected ',' or ']'": return at(start, "Expected a comma or a closing ].")
        case "did not find expected ',' or '}'": return at(start, "Expected a comma or a closing }.")
        case "found unexpected end of stream" where context.contains("quoted"):
            return at(contextStart, "This string has no closing quote.")
        case "found unknown escape character": return at(start, "This escape isn't valid in YAML.")
        case "found undefined tag handle": return at(start, "This tag's prefix isn't defined.")
        default:
            return at(start, problem.prefix(1).uppercased() + problem.dropFirst() + ".")
        }
    }
}

extension YAMLNode {
    /// `<<`, which copies another mapping's entries. It may appear more than once.
    var isMerge: Bool {
        if case .scalar("<<", isPlain: true) = content, tag == nil { true } else { false }
    }

    /// Text that is equal exactly when two nodes mean the same. With `sortsKeys`, the order of keys does not matter.
    /// For keys, anchors do not matter either.
    func signature(sortsKeys: Bool = false, forKey: Bool = false) -> String {
        var output = ""
        write(into: &output, sortsKeys: sortsKeys, forKey: forKey)
        return output
    }

    private func write(into output: inout String, sortsKeys: Bool, forKey: Bool) {
        func add(_ kind: String, _ text: String) { output += "\(kind)\(text.utf8.count):\(text)" }
        if let anchor, !forKey { add("&", anchor) }
        if let tag { add("!", tag) }
        switch content {
        case .scalar(let text, let isPlain):
            // Plain 1 and quoted "1" differ, but plain a and quoted "a" are the same key.
            let isString = !isPlain || (forKey && YAMLScalar(plain: text) == .string)
            add(isString ? "s" : "p", text)
        case .alias(let name, _): add("*", name)
        case .sequence(let items):
            output += "["
            for item in items { item.write(into: &output, sortsKeys: sortsKeys, forKey: forKey) }
            output += "]"
        case .mapping(let members):
            output += "{"
            if sortsKeys || forKey {
                let parts = members.map { member in
                    let key = member.key.signature(sortsKeys: true, forKey: forKey)
                    return Array((key + "=" + member.value.signature(sortsKeys: true, forKey: forKey)).utf8)
                }
                for part in parts.sorted(by: { $0.lexicographicallyPrecedes($1) }) { output += String(decoding: part, as: UTF8.self) }
            } else {
                for member in members {
                    member.key.write(into: &output, sortsKeys: false, forKey: false)
                    member.value.write(into: &output, sortsKeys: false, forKey: false)
                }
            }
            output += "}"
        }
    }
}
```

`Sources/YAMLBundle/YAMLScalar.swift`:

```swift
/// What unquoted text stands for, following YAML 1.2. So `yes`, `no` and dates are text.
enum YAMLScalar: Equatable {
    case string, null, bool(Bool)
    /// Written the way JSON writes it.
    case number(String)
    /// `.inf`, `.nan` or a number too long to convert.
    case unsupportedNumber

    init(plain text: String) {
        switch text {
        case "", "~", "null", "Null", "NULL": self = .null
        case "true", "True", "TRUE": self = .bool(true)
        case "false", "False", "FALSE": self = .bool(false)
        default: self = Self.parseNumber(text) ?? .string
        }
    }

    private static func parseNumber(_ text: String) -> YAMLScalar? {
        if [".inf", ".Inf", ".INF", "+.inf", "+.Inf", "+.INF", "-.inf", "-.Inf", "-.INF", ".nan", ".NaN", ".NAN"].contains(text) {
            return .unsupportedNumber
        }
        for (prefix, radix) in [("0x", 16), ("0o", 8)] where text.hasPrefix(prefix) {
            let digits = text.dropFirst(2)
            guard !digits.isEmpty, digits.utf8.allSatisfy({ isDigit($0, radix: radix) }) else { return nil }
            return UInt64(digits, radix: radix).map { .number(String($0)) } ?? .unsupportedNumber
        }

        var rest = text.utf8[...]
        func take(_ characters: String) -> Bool {
            guard let next = rest.first, characters.utf8.contains(next) else { return false }
            rest.removeFirst()
            return true
        }
        func digits() -> String {
            let found = rest.prefix { isDigit($0, radix: 10) }
            rest = rest.dropFirst(found.count)
            return String(decoding: found, as: UTF8.self)
        }
        let isNegative = rest.first == UInt8(ascii: "-")
        _ = take("+-")
        let whole = digits()
        let significant = whole.drop { $0 == "0" }
        var result = (isNegative ? "-" : "") + (significant.isEmpty ? "0" : significant)
        if take(".") {
            let fraction = digits()
            if whole.isEmpty, fraction.isEmpty { return nil }
            result += "." + (fraction.isEmpty ? "0" : fraction)
        } else if whole.isEmpty { return nil }
        if take("eE") {
            let sign = rest.first == UInt8(ascii: "-") ? "-" : ""
            _ = take("+-")
            let exponent = digits()
            if exponent.isEmpty { return nil }
            result += "e" + sign + exponent
        }
        return rest.isEmpty ? .number(result) : nil
    }

    private static func isDigit(_ byte: UInt8, radix: Int) -> Bool {
        Character(Unicode.Scalar(byte)).hexDigitValue.map { $0 < radix } ?? false
    }
}
```

`Sources/YAMLBundle/YAMLFormatter.swift`:

```swift
import Foundation
import PlainviewKit

/// Fixes indentation and spacing with small edits, so comments, quotes and blank lines stay.
/// Nested blocks, including lists, are indented by two spaces.
struct YAMLFormatter: TextFormatter {
    /// The usual width for YAML. The tab width setting is for languages that leave the choice open.
    static let indent = 2

    func format(_ text: String, options: FormatOptions) throws -> String {
        try withLargeStack { try YAMLFile.diagnosing(text) { try Self.format($0).text } }
    }

    /// Also returns the formatted file, already read.
    static func format(_ file: YAMLFile) throws -> (text: String, file: YAMLFile) {
        let tokens = try file.tokens()
        var layout = Layout(source: file.source)
        for token in tokens { layout.add(token) }
        let text = String(layout.output)

        // Checks that neither the data nor the comments changed.
        let unsafe = YAMLProblem(range: 0..<1, message: "This file can't be formatted safely, so nothing was changed.")
        guard let result = try? YAMLFile(reading: text), let newTokens = try? result.tokens() else { throw unsafe }
        guard result.documents.map({ $0.signature() }) == file.documents.map({ $0.signature() }),
              result.comments(newTokens).map(result.source.string) == file.comments(tokens).map(file.source.string)
        else { throw unsafe }
        return (text, result)
    }
}

/// Copies tokens to the output with new spacing between them.
private struct Layout {
    private struct Block {
        let isSequence: Bool
        /// A list at the same column as its key, for which libyaml reports no start or end.
        var isImplicit = false
        let oldColumn: Int
        let column: Int
    }

    let source: YAMLSource
    var output: [Unicode.Scalar] = []
    private var blocks: [Block] = []
    /// The blocks that were open at the previous visible token.
    private var blocksBefore: [Block] = []
    private var flowDepth = 0
    private var flowBase = 0
    /// Whether a key starts at the next visible token.
    private var startsKey = false
    private var previous = YAMLToken.Kind.other
    private var position = 0

    init(source: YAMLSource) {
        self.source = source
        output.reserveCapacity(source.scalars.count)
    }

    private var childColumn: Int { (blocks.last?.column ?? -YAMLFormatter.indent) + YAMLFormatter.indent }

    mutating func add(_ token: YAMLToken) {
        trackBlocks(token)
        // Marks without text, such as the end of a block, only change the state.
        guard token.end > token.start || token.kind == .end else {
            if token.kind == .key { startsKey = true }
            return
        }
        let column = self.column(of: token)
        let isFirstOnLine = addGap(before: token, column: column)
        addText(of: token)

        switch token.kind {
        case .flowOpen:
            if flowDepth == 0 {
                let isInList = blocks.last?.isSequence == true
                flowBase = isFirstOnLine ? column : isInList ? childColumn : blocks.last?.column ?? 0
            }
            flowDepth += 1
        case .flowClose: flowDepth -= 1
        default: break
        }
        blocksBefore = blocks
        startsKey = false
        previous = token.kind
        position = token.end
    }

    private mutating func trackBlocks(_ token: YAMLToken) {
        guard flowDepth == 0 else { return }
        switch token.kind {
        case .sequenceStart, .mappingStart:
            blocks.append(Block(isSequence: token.kind == .sequenceStart, oldColumn: source.column(of: token.start), column: childColumn))
        case .entry where blocks.last?.isSequence == false:
            blocks.append(Block(isSequence: true, isImplicit: true, oldColumn: source.column(of: token.start), column: childColumn))
        case .key, .value, .blockEnd:
            if blocks.last?.isImplicit == true { blocks.removeLast() }
            if token.kind == .blockEnd { blocks.removeLast() }
        default: break
        }
    }

    /// Where the token goes if it is the first on its line.
    private func column(of token: YAMLToken) -> Int {
        if flowDepth > 0 { return flowBase + YAMLFormatter.indent * (token.kind == .flowClose ? flowDepth - 1 : flowDepth) }
        switch token.kind {
        case .documentMark, .end: return 0
        case .entry, .key, .value: return blocks.last?.column ?? 0
        default: return startsKey ? blocks.last?.column ?? 0 : childColumn
        }
    }

    // MARK: Between tokens

    /// Writes the spaces, comments and blank lines before a token. Returns whether it is the first on its line.
    private mutating func addGap(before token: YAMLToken, column: Int) -> Bool {
        var start = position
        var isLineStart = source.isLineStart(position)
        while true {
            let content = source.skipBlanks(start)
            let end = min(source.lineEnd(from: content), max(token.start, content))
            if end == token.start, content == token.start {
                if token.kind == .end { return isLineStart }
                if isLineStart { addSpaces(column) } else { addSpacing(start..<content, before: token) }
                return isLineStart
            }
            // The rest of a line, or a whole one: blank or a comment.
            if content < end {
                if isLineStart { addSpaces(commentColumn(source.column(of: content), before: token, column)) }
                var last = end
                while YAMLSource.isBlank(source.scalars[last - 1]) { last -= 1 }
                output.append(contentsOf: source.scalars[(isLineStart ? content : start)..<last])
            }
            guard end < token.start else { return isLineStart } // A comment that ends the file.
            start = addBreak(at: end)
            isLineStart = true
        }
    }

    /// The spaces between two tokens on the same line.
    private mutating func addSpacing(_ gap: Range<Int>, before token: YAMLToken) {
        if flowDepth == 0, [.entry, .key, .value].contains(previous) {
            addSpaces(1)
        } else if flowDepth == 0, token.kind == .value, [.text, .flowClose].contains(previous) {
            return // No space before the colon.
        } else {
            output.append(contentsOf: source.scalars[gap])
        }
    }

    /// Lines a comment up with the next entry if it was before, else with the open block it was in.
    private func commentColumn(_ old: Int, before token: YAMLToken, _ column: Int) -> Int {
        if flowDepth > 0 { return flowBase + YAMLFormatter.indent * flowDepth }
        if token.kind != .end, source.column(of: token.start) == old { return column }
        let open = blocksBefore.last { $0.oldColumn == old } ?? blocksBefore.last { $0.oldColumn <= old }
        return open?.column ?? 0
    }

    private mutating func addSpaces(_ count: Int) { output.append(contentsOf: repeatElement(" ", count: count)) }

    /// Copies the line break at `offset` and returns the offset after it.
    private mutating func addBreak(at offset: Int) -> Int {
        guard offset < source.scalars.count else { return offset }
        let isPair = source.scalars[offset] == "\r" && offset + 1 < source.scalars.count && source.scalars[offset + 1] == "\n"
        let end = offset + (isPair ? 2 : 1)
        output.append(contentsOf: source.scalars[offset..<end])
        return end
    }

    // MARK: Tokens

    private mutating func addText(of token: YAMLToken) {
        var lineEnd = min(source.lineEnd(from: token.start), token.end)
        guard lineEnd < token.end else {
            output.append(contentsOf: source.scalars[token.start..<token.end])
            return
        }
        let isBlock = token.kind == .blockText
        var last = lineEnd
        while isBlock, YAMLSource.isBlank(source.scalars[last - 1]) { last -= 1 }
        output.append(contentsOf: source.scalars[token.start..<last])

        let margins = isBlock ? blockMargins(token, firstLine: token.start..<lineEnd) : nil
        while lineEnd < token.end {
            let start = addBreak(at: lineEnd)
            lineEnd = min(source.lineEnd(from: start), token.end)
            if isBlock {
                addBlockLine(start..<lineEnd, margins)
            } else {
                addWrappedLine(start..<lineEnd)
            }
        }
    }

    /// The old and new indentation of a block string's text. Nil when the text stays where it is.
    private func blockMargins(_ token: YAMLToken, firstLine: Range<Int>) -> (old: Int, new: Int)? {
        guard let block = blocks.last else { return nil }
        let header = source.scalars[firstLine].prefix { $0 != "#" }
        if let digit = header.first(where: { ("1"..."9").contains($0) }) {
            let width = Int(digit.value) - 0x30
            return (block.oldColumn + width, block.column + width)
        }
        var line = source.line(at: token.start) + 1
        while source.start(ofLine: line) < token.end {
            let start = source.start(ofLine: line)
            var content = start
            while content < token.end, source.scalars[content] == " " { content += 1 }
            if content < token.end, !YAMLSource.isBreak(source.scalars[content]) { return (content - start, childColumn) }
            line += 1
        }
        return (Int.max, childColumn) // Only blank lines.
    }

    private mutating func addBlockLine(_ line: Range<Int>, _ margins: (old: Int, new: Int)?) {
        guard let margins else {
            output.append(contentsOf: source.scalars[line])
            return
        }
        let spaces = source.scalars[line].prefix { $0 == " " }.count
        if spaces == line.count, spaces <= margins.old { return } // Blank.
        addSpaces(margins.new)
        output.append(contentsOf: source.scalars[(line.lowerBound + min(spaces, margins.old))..<line.upperBound])
    }

    /// A later line of plain or quoted text, where YAML ignores indentation.
    private mutating func addWrappedLine(_ line: Range<Int>) {
        let content = min(source.skipBlanks(line.lowerBound), line.upperBound)
        if flowDepth == 0, blocks.isEmpty {
            output.append(contentsOf: source.scalars[line])
        } else if content < line.upperBound {
            addSpaces(flowDepth > 0 ? flowBase + YAMLFormatter.indent * flowDepth : childColumn)
            output.append(contentsOf: source.scalars[content..<line.upperBound])
        }
    }
}
```

`Sources/YAMLBundle/YAMLSorter.swift`:

```swift
import Foundation
import PlainviewKit

/// Sorts every mapping by key by moving whole entries, with their comments.
struct YAMLSorter {
    private let source: YAMLSource
    private let comments: [Range<Int>]

    static func sort(_ original: YAMLFile) throws -> String {
        // Formatting first puts comments and entries at known columns.
        var (text, file) = try YAMLFormatter.format(original)
        // Every entry needs its own line break to be movable.
        let addsBreak = !file.source.isLineStart(file.source.scalars.count)
        if addsBreak {
            text += "\n"
            file = try YAMLFile(reading: text)
        }
        let comments = file.comments(try file.tokens())
        let sorter = YAMLSorter(source: file.source, comments: comments)
        var output: [Unicode.Scalar] = []
        var position = 0
        for document in file.documents { try sorter.render(document, from: &position, into: &output) }
        output.append(contentsOf: file.source.scalars[position...])
        if addsBreak { output.removeLast() }

        let result = String(output)
        try sorter.check(result, against: original)
        return result
    }

    /// Checks that only the order changed.
    private func check(_ result: String, against original: YAMLFile) throws {
        let unsafe = YAMLProblem(range: 0..<1, message: "These keys can't be sorted safely, so nothing was changed.")
        let file: YAMLFile
        do { file = try YAMLFile(reading: result) } catch let problem as YAMLProblem {
            guard case .unknownAlias(let name) = problem.kind else { throw unsafe }
            throw YAMLProblem(range: 0..<1, message: "Sorting would put the alias \(name) before its anchor, so nothing was changed.")
        }
        // With a repeated anchor name, an alias could silently change its meaning.
        for document in original.documents {
            if let name = document.repeatedAnchor() {
                throw YAMLProblem(range: 0..<1, message: "The anchor \(name) is defined twice, so sorting isn't safe.")
            }
        }
        func sortedComments(_ file: YAMLFile) throws -> [String] { file.comments(try file.tokens()).map(file.source.string).sorted() }
        guard file.documents.map({ $0.signature(sortsKeys: true) }) == original.documents.map({ $0.signature(sortsKeys: true) }),
              try sortedComments(file) == sortedComments(original) else { throw unsafe }
    }

    /// Copies the text from `position` to the end of `node`, with the mappings in it sorted.
    private func render(_ node: YAMLNode, from position: inout Int, into output: inout [Unicode.Scalar]) throws {
        switch node.content {
        case .scalar, .alias: break
        case .sequence(let items):
            for item in items { try render(item, from: &position, into: &output) }
        case .mapping(let members):
            if members.isEmpty { return }
            let entries = node.isFlow ? flowEntries(members) : blockEntries(members)
            let order = try sortedOrder(members, entries, isFlow: node.isFlow)
            if order == Array(members.indices) {
                for member in members { try render(member.value, from: &position, into: &output) }
                return
            }
            output.append(contentsOf: source.scalars[position..<entries[0].lowerBound])
            let column = source.column(of: members[0].key.start)
            for (slot, index) in order.enumerated() {
                if slot > 0 { output.append(contentsOf: source.scalars[entries[slot - 1].upperBound..<entries[slot].lowerBound]) }
                var start = entries[index].lowerBound
                if !node.isFlow {
                    // The first entry may follow a dash. Every other one starts its line.
                    if source.isLineStart(start) { start = source.skipBlanks(start) }
                    if source.isLineStart(entries[slot].lowerBound) { output.append(contentsOf: repeatElement(" ", count: column)) }
                }
                try render(members[index].value, from: &start, into: &output)
                output.append(contentsOf: source.scalars[start..<entries[index].upperBound])
            }
            position = entries[entries.count - 1].upperBound
        }
    }

    private func sortedOrder(_ members: [(key: YAMLNode, value: YAMLNode)], _ entries: [Range<Int>], isFlow: Bool) throws -> [Int] {
        let keys = members.map { member -> [UInt32] in
            let text = if case .scalar(let text, _) = member.key.content { text } else { source.string(member.key.start..<member.key.end) }
            return text.unicodeScalars.map(\.value)
        }
        let order = members.indices.sorted { keys[$0] == keys[$1] ? $0 < $1 : keys[$0].lexicographicallyPrecedes(keys[$1]) }
        if order == Array(members.indices) { return order }
        if isFlow, let comment = comments.first(where: { $0.lowerBound >= entries[0].lowerBound && $0.upperBound <= entries[entries.count - 1].upperBound }) {
            throw YAMLProblem(range: comment, message: "Can't sort around this comment, because it isn't clear which key it belongs to.")
        }
        if !isFlow, let complex = members.first(where: { !isFollowedByColon($0.key) }) {
            throw YAMLProblem(range: complex.key.start..<complex.key.end, message: "Can't sort keys written with a question mark.")
        }
        return order
    }

    private func isFollowedByColon(_ key: YAMLNode) -> Bool {
        let next = source.skipBlanks(key.end)
        return next < source.scalars.count && source.scalars[next] == ":"
    }

    // MARK: What belongs to an entry

    private func flowEntries(_ members: [(key: YAMLNode, value: YAMLNode)]) -> [Range<Int>] {
        members.map { key, value in
            if value.end > value.start { return key.start..<value.end }
            let colon = source.skipBlanks(key.end)
            return key.start..<(colon < source.scalars.count && source.scalars[colon] == ":" ? colon + 1 : key.end)
        }
    }

    /// Whole lines: the entry, the comments above it at its own column, and deeper comments below it.
    /// Blank lines between entries belong to neither and stay where they are.
    private func blockEntries(_ members: [(key: YAMLNode, value: YAMLNode)]) -> [Range<Int>] {
        let column = source.column(of: members[0].key.start)
        var entries: [Range<Int>] = []
        for (key, value) in members {
            let keyLine = source.line(at: key.start)
            var start: Int
            if let previous = entries.last {
                var line = source.line(at: previous.upperBound)
                while line < keyLine, isBlank(line) { line += 1 }
                start = source.start(ofLine: line)
            } else if source.skipBlanks(source.start(ofLine: keyLine)) < key.start {
                start = key.start // After a dash.
            } else {
                var line = keyLine
                while line > 0, commentColumn(line - 1) == column { line -= 1 }
                start = source.start(ofLine: line)
            }
            entries.append(start..<end(of: max(key.end, value.end), value, column: column))
        }
        return entries
    }

    private func end(of contentEnd: Int, _ value: YAMLNode, column: Int) -> Int {
        var line = source.line(at: max(0, contentEnd - 1)) + 1
        // Blank lines after a block string only matter if it keeps them.
        if let last = value.lastScalar, !keepsBlankLines(last) {
            while line > 1, isBlank(line - 1) { line -= 1 }
        }
        var next = line
        while source.start(ofLine: next) < source.scalars.count {
            if let comment = commentColumn(next), comment > column { line = next + 1 } else if !isBlank(next) { break }
            next += 1
        }
        return source.start(ofLine: line)
    }

    private func keepsBlankLines(_ node: YAMLNode) -> Bool {
        guard node.end > node.start else { return true }
        // The header of a block string, such as `|+`, follows any anchor and tag.
        let header = source.scalars[node.start..<min(source.lineEnd(from: node.start), node.end)].prefix { $0 != "#" }
        return header.split(whereSeparator: YAMLSource.isBlank).last.map { ($0.first == "|" || $0.first == ">") && $0.contains("+") } ?? false
    }

    private func isBlank(_ line: Int) -> Bool {
        let start = source.start(ofLine: line)
        let content = source.skipBlanks(start)
        return start < source.scalars.count && (content == source.scalars.count || YAMLSource.isBreak(source.scalars[content]))
    }

    /// The column of a comment that has the line to itself.
    private func commentColumn(_ line: Int) -> Int? {
        let start = source.start(ofLine: line)
        let content = source.skipBlanks(start)
        return content < source.scalars.count && source.scalars[content] == "#" ? content - start : nil
    }
}

private extension YAMLNode {
    /// The scalar that ends this node's text.
    var lastScalar: YAMLNode? {
        switch content {
        case .scalar: self
        case .alias: nil
        case .sequence(let items): isFlow ? nil : items.last?.lastScalar
        case .mapping(let members): isFlow ? nil : members.last?.value.lastScalar
        }
    }

    func repeatedAnchor() -> String? {
        var seen: Set<String> = []
        func visit(_ node: YAMLNode) -> String? {
            if let anchor = node.anchor, !seen.insert(anchor).inserted { return anchor }
            switch node.content {
            case .scalar, .alias: return nil
            case .sequence(let items): return items.lazy.compactMap(visit).first
            case .mapping(let members): return members.lazy.compactMap { visit($0.key) ?? visit($0.value) }.first
            }
        }
        return visit(self)
    }
}
```

`Sources/YAMLBundle/JSONConverter.swift`:

```swift
import Foundation

/// Writes a YAML document as JSON, following aliases and `<<` merges. Refuses what JSON cannot hold.
struct JSONConverter {
    /// Aliases inside aliases can grow a small file enormously.
    static let maximumCopies = 1_000_000

    private indirect enum Value {
        case literal(String)
        case array([Value])
        case object([(key: String, value: Value)])
    }

    private let source: YAMLSource
    /// Nodes with an anchor, by where they start.
    private var anchors: [Int: YAMLNode] = [:]
    /// Aliases being followed, to notice one that contains itself.
    private var open: Set<Int> = []
    private var copies = 0

    static func convert(_ file: YAMLFile, indent: Int) throws -> String {
        guard let document = file.documents.first else {
            throw YAMLProblem(range: 0..<1, message: "The document is empty.")
        }
        if file.documents.count > 1 {
            let second = file.documents[1].start
            throw YAMLProblem(range: second..<second + 1, message: "JSON can't hold more than one document.")
        }
        var converter = JSONConverter(source: file.source)
        converter.collectAnchors(document)
        var output = ""
        write(try converter.value(document), margin: "\n", indent: String(repeating: " ", count: indent), into: &output)
        return output + "\n"
    }

    private init(source: YAMLSource) { self.source = source }

    private mutating func collectAnchors(_ node: YAMLNode) {
        if node.anchor != nil { anchors[node.start] = node }
        switch node.content {
        case .scalar, .alias: break
        case .sequence(let items): for item in items { collectAnchors(item) }
        case .mapping(let members): for member in members { collectAnchors(member.key); collectAnchors(member.value) }
        }
    }

    private func problem(_ node: YAMLNode, _ message: String) -> YAMLProblem {
        YAMLProblem(range: node.start..<max(node.end, node.start + 1), message: message)
    }

    private mutating func value(_ node: YAMLNode) throws -> Value {
        if !open.isEmpty {
            copies += 1
            if copies > Self.maximumCopies { throw problem(node, "The aliases in this file make the JSON too large.") }
        }
        switch node.content {
        case .scalar: return .literal(try scalar(node).json)
        case .alias(_, let target): return try following(target, node) { try $0.value($1) }
        case .sequence(let items):
            try checkTag(node, "seq")
            return .array(try items.map { try value($0) })
        case .mapping(let members):
            try checkTag(node, "map")
            return .object(try object(members))
        }
    }

    private mutating func following<Result>(_ start: Int, _ alias: YAMLNode, _ work: (inout JSONConverter, YAMLNode) throws -> Result) throws -> Result {
        guard let target = anchors[start] else { throw problem(alias, "This alias has no anchor.") }
        guard open.insert(start).inserted else { throw problem(alias, "This alias contains itself, which JSON can't hold.") }
        defer { open.remove(start) }
        return try work(&self, target)
    }

    private mutating func object(_ members: [(key: YAMLNode, value: YAMLNode)]) throws -> [(key: String, value: Value)] {
        var result: [(key: String, value: Value)] = []
        var seen: Set<[UInt8]> = []
        // An entry's own keys win over merged ones, wherever they are.
        for member in members where !member.key.isMerge {
            let key = try keyText(member.key)
            guard seen.insert(Array(key.utf8)).inserted else {
                throw problem(member.key, "In JSON this key would be the same as another one, \"\(key)\".")
            }
        }
        for member in members {
            if member.key.isMerge {
                for (key, value) in try merged(member.value) where seen.insert(Array(key.utf8)).inserted { result.append((key, value)) }
            } else {
                result.append((try keyText(member.key), try value(member.value)))
            }
        }
        return result
    }

    /// The entries a `<<` key brings in. With a list, earlier mappings win.
    private mutating func merged(_ node: YAMLNode) throws -> [(key: String, value: Value)] {
        switch node.content {
        case .alias(_, let target): return try following(target, node) { try $0.merged($1) }
        case .mapping(let members): return try object(members)
        case .sequence(let items): return try items.flatMap { try merged($0) }
        case .scalar: throw problem(node, "Only a mapping can be merged with <<.")
        }
    }

    private mutating func keyText(_ node: YAMLNode) throws -> String {
        switch node.content {
        case .scalar: return try scalar(node).text
        case .alias(_, let target): return try following(target, node) { try $0.keyText($1) }
        case .sequence, .mapping: throw problem(node, "JSON only allows text as a key.")
        }
    }

    private func checkTag(_ node: YAMLNode, _ allowed: String...) throws {
        guard let tag = node.tag, tag != "!", !allowed.contains(where: { tag == "tag:yaml.org,2002:" + $0 }) else { return }
        throw problem(node, "JSON can't hold the tag \(tag.replacingOccurrences(of: "tag:yaml.org,2002:", with: "!!")).")
    }

    /// `text` is the form used for keys.
    private func scalar(_ node: YAMLNode) throws -> (json: String, text: String) {
        guard case .scalar(let text, let isPlain) = node.content else { return ("null", "null") }
        try checkTag(node, "str", "int", "float", "bool", "null")
        let isText = node.tag.map { $0 == "!" || $0.hasSuffix(":str") } ?? !isPlain
        switch isText ? .string : YAMLScalar(plain: text) {
        case .string:
            if let tag = node.tag, !isText { throw problem(node, "This value doesn't fit its tag, !!\(tag.split(separator: ":").last ?? "").") }
            return (Self.quoted(text), text)
        case .null: return ("null", "null")
        case .bool(let value): return ("\(value)", "\(value)")
        case .number(let number): return (number, number)
        case .unsupportedNumber: throw problem(node, "JSON can't hold the number \(text).")
        }
    }

    // MARK: Writing

    private static func write(_ value: Value, margin: String, indent: String, into output: inout String) {
        let inner = margin + indent
        switch value {
        case .literal(let text): output += text
        case .array(let items):
            if items.isEmpty { output += "[]"; return }
            for (index, item) in items.enumerated() {
                output += (index == 0 ? "[" : ",") + inner
                write(item, margin: inner, indent: indent, into: &output)
            }
            output += margin + "]"
        case .object(let members):
            if members.isEmpty { output += "{}"; return }
            for (index, member) in members.enumerated() {
                output += (index == 0 ? "{" : ",") + inner + quoted(member.key) + ": "
                write(member.value, margin: inner, indent: indent, into: &output)
            }
            output += margin + "}"
        }
    }

    static func quoted(_ text: String) -> String {
        var output = "\""
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\"": output += "\\\""
            case "\\": output += "\\\\"
            case "\n": output += "\\n"
            case "\r": output += "\\r"
            case "\t": output += "\\t"
            case _ where scalar.value < 0x20: output += String(format: "\\u%04x", scalar.value)
            default: output.unicodeScalars.append(scalar)
            }
        }
        return output + "\""
    }
}
```

`Sources/YAMLBundle/YAMLLanguage.swift`:

```swift
import Foundation
import PlainviewKit
import SwiftTreeSitter
import TreeSitterYAML

/// YAML support. libyaml reads the data; Tree-sitter colors and collapses, because it copes with unfinished text.
public struct YAMLLanguage: LanguageBundle {
    public let info = BundleInfo(id: "yaml", name: "YAML", fileExtensions: ["yaml", "yml"], indentWidth: YAMLFormatter.indent)
    public let grammar: Grammar?
    public let formatter: (any TextFormatter)? = YAMLFormatter()
    public let validator: (any TextValidator)? = YAMLValidator()

    public init() {
        grammar = try? Grammar(
            language: Language(language: tree_sitter_yaml()),
            highlights: """
                [(string_scalar) (double_quote_scalar) (single_quote_scalar) (block_scalar)] @string
                [(integer_scalar) (float_scalar) (timestamp_scalar)] @number
                [(boolean_scalar) (null_scalar)] @literal
                (block_mapping_pair key: (flow_node [(plain_scalar) (double_quote_scalar) (single_quote_scalar)] @key))
                (flow_mapping (flow_pair key: (flow_node [(plain_scalar) (double_quote_scalar) (single_quote_scalar)] @key)))
                (flow_sequence (flow_pair key: (flow_node [(plain_scalar) (double_quote_scalar) (single_quote_scalar)] @key)))
                (escape_sequence) @escape
                [(anchor) (alias)] @anchor
                [(tag) (yaml_directive) (tag_directive) (reserved_directive)] @tag
                (comment) @comment
                """,
            foldTypes: ["block_mapping_pair", "block_sequence_item", "flow_mapping", "flow_sequence"])
    }

    public let commands = [
        BundleCommand(id: "yaml.sortKeys", title: "Sort Keys") { text, _ in
            try withLargeStack { .replace(try YAMLFile.diagnosing(text) { try YAMLSorter.sort($0) }) }
        },
        BundleCommand(id: "yaml.toJSON", title: "Convert to JSON") { text, options in
            try withLargeStack {
                try YAMLFile.diagnosing(text) { file in
                    let json = try JSONConverter.convert(file, indent: options.tabWidth)
                    let hasComments = try !file.comments(file.tokens()).isEmpty
                    return .newDraft(text: json, bundleID: "json",
                                     notice: hasComments ? "JSON has no comments, so they were left out. The YAML file still has them." : nil)
                }
            }
        },
    ]
}

struct YAMLValidator: TextValidator {
    func validate(_ text: String) -> [Diagnostic] {
        let found = try? withLargeStack { () -> [Diagnostic] in
            do {
                let file = try YAMLFile(reading: text)
                return file.source.diagnostics(file.duplicateKeys)
            } catch let problem as YAMLProblem { return YAMLSource(text).diagnostics([problem]) }
        }
        return found ?? []
    }
}

extension YAMLFile {
    /// Reads valid text and runs `work`. Every problem is thrown as a `Diagnostic`.
    static func diagnosing<Result>(_ text: String, _ work: (YAMLFile) throws -> Result) throws -> Result {
        do {
            let file = try YAMLFile(reading: text)
            if let duplicate = file.duplicateKeys.first { throw duplicate }
            return try work(file)
        } catch let problem as YAMLProblem { throw YAMLSource(text).diagnostics([problem])[0] }
    }
}
```

- [ ] **Step 4: Run the tests and see them pass**

Run: `swift test`
Expected: all tests pass.

- [ ] **Commit**

```bash
git add -A Package.swift Package.resolved Sources Tests
git commit -m "feat: add YAML bundle"
```

### Task 3: YAML in the app

Registers the bundle. Convert to YAML now opens a YAML draft.

**Files (create, or replace with the content shown):**
- `Package.swift`
- `Tests/PlainviewAppTests/LanguageTests.swift`
- `Sources/PlainviewApp/BuiltInBundles.swift`
- `Sources/PlainviewApp/DocumentWindowController.swift`

- [ ] **Step 1: Write the failing tests**

`Package.swift`:

```swift
// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Plainview",
    platforms: [.macOS(.v26)],
    dependencies: [
        // The JSON grammar refers to the wrapper by this address. Using another one gives two copies.
        .package(url: "https://github.com/ChimeHQ/SwiftTreeSitter", from: "0.10.0"),
        .package(url: "https://github.com/tree-sitter/tree-sitter-json", from: "0.24.8"),
        .package(url: "https://github.com/jpsim/Yams", from: "6.4.1"),
    ],
    targets: [
        .target(name: "PlainviewKit", dependencies: [.product(name: "SwiftTreeSitter", package: "SwiftTreeSitter")]),
        .target(name: "JSONBundle", dependencies: [
            "PlainviewKit",
            .product(name: "SwiftTreeSitter", package: "SwiftTreeSitter"),
            .product(name: "TreeSitterJSON", package: "tree-sitter-json"),
        ]),
        // A copy, because the grammar's own package leaves out scanner.c when used as a dependency.
        .target(name: "TreeSitterYAML", exclude: ["LICENSE", "schema.core.c"], cSettings: [.headerSearchPath(".")]),
        .target(name: "YAMLBundle", dependencies: [
            "PlainviewKit",
            .product(name: "SwiftTreeSitter", package: "SwiftTreeSitter"),
            "TreeSitterYAML",
            .product(name: "Yams", package: "Yams"),
        ]),
        .target(name: "PlainviewEditor", dependencies: ["PlainviewKit"]),
        .target(name: "PlainviewApp", dependencies: ["PlainviewEditor", "PlainviewKit", "JSONBundle", "YAMLBundle"]),
        .executableTarget(name: "Plainview", dependencies: ["PlainviewApp"]),
        .testTarget(name: "PlainviewKitTests", dependencies: ["PlainviewKit"]),
        .testTarget(name: "JSONBundleTests", dependencies: ["JSONBundle", "PlainviewKit"]),
        .testTarget(name: "YAMLBundleTests", dependencies: ["YAMLBundle", "JSONBundle", "PlainviewKit"]),
        .testTarget(name: "PlainviewEditorTests", dependencies: ["PlainviewEditor", "PlainviewKit", "JSONBundle"]),
        .testTarget(name: "PlainviewAppTests", dependencies: ["PlainviewApp", "PlainviewEditor", "PlainviewKit"]),
    ]
)
```

`Tests/PlainviewAppTests/LanguageTests.swift`:

```swift
import AppKit
import Testing
import PlainviewEditor
import PlainviewKit
@testable import PlainviewApp

extension AppTests {
    @MainActor @Suite(.serialized) final class LanguageTests {
        let folder = FileManager.default.temporaryDirectory
            .appending(path: "plainview-language-\(UUID().uuidString)").resolvingSymlinksInPath()

        init() throws {
            _ = testController
            AppSettings.shared.disabledBundles = []
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }

        func open(_ contents: String, name: String = "a.json") throws -> (Document, DocumentWindowController) {
            let url = folder.appending(path: name)
            try Data(contents.utf8).write(to: url)
            let document = try Document(contentsOf: url, ofType: "public.data")
            testController.addDocument(document)
            document.makeWindowControllers()
            let window = try #require(document.windowControllers.first as? DocumentWindowController)
            return (document, window)
        }

        func waitUntil(_ condition: () -> Bool) async -> Bool {
            for _ in 0..<400 {
                if condition() { return true }
                try? await Task.sleep(for: .milliseconds(5))
            }
            return false
        }

        func command(_ id: String, _ window: DocumentWindowController) throws -> BundleCommand {
            try #require(window.bundle?.commands.first { $0.id == id })
        }

        @Test func extensionChoosesTheBundleAndTheUserCanOverride() throws {
            let (document, window) = try open("{}", name: "a.JSON")
            #expect(window.status.typeID == "json")
            document.chooseType(Document.plainTextID)
            #expect(window.status.typeID == "plain")
            #expect(window.bundle == nil)
            let (_, plain) = try open("{}", name: "a.txt")
            #expect(plain.status.typeID == "plain")
        }

        @Test func disabledBundlesOpenAsPlainText() async throws {
            let (_, window) = try open("{}")
            AppSettings.shared.disabledBundles = ["json"]
            defer { AppSettings.shared.disabledBundles = [] }
            #expect(await waitUntil { window.status.typeID == "plain" })
            let (_, second) = try open("{}", name: "b.json")
            #expect(second.status.typeID == "plain")
        }

        @Test func draftsRememberTheirType() throws {
            let url = try testController.drafts.create()
            try Data("{}".utf8).write(to: url)
            let draft = try testController.openDraft(url, display: false)
            #expect(draft.bundle == nil)
            draft.chooseType("json")
            draft.close()
            let again = try testController.openDraft(url, display: false)
            #expect(again.bundle?.info.id == "json")
            again.close()
            try FileManager.default.removeItem(at: url)
            #expect(!testController.drafts.all().contains { $0.lastPathComponent == "Types.plist" })
        }

        @Test func validityFollowsTheText() async throws {
            let (_, window) = try open("[1]")
            #expect(await waitUntil { window.status.validity == "Valid" })
            window.surface.textView.insertText(",", replacementRange: NSRange(location: 2, length: 0))
            #expect(await waitUntil { window.status.diagnostics?.count == 1 })
            let editor = try #require(window.surface as? EditorView)
            #expect(editor.controller.diagnostics.count == 1)
        }

        @Test func formatIsOneUndoStepAndKeepsTheCaret() async throws {
            let text = #"{"a":1,"b":[true]}"#
            let (document, window) = try open(text)
            let textView = window.surface.textView
            textView.setSelectedRange((text as NSString).range(of: "true"))
            await window.format()
            #expect(textView.string == "{\n    \"a\": 1,\n    \"b\": [\n        true\n    ]\n}")
            #expect(textView.selectedRange().location == (textView.string as NSString).range(of: "[").location + 1)
            #expect(document.hasUnautosavedChanges)
            document.undoManager?.undo()
            #expect(textView.string == text)
            #expect(document.undoManager?.canUndo == false)
        }

        @Test func formattingInvalidTextOnlyShowsTheProblem() async throws {
            let (document, window) = try open("[1,\n 2 3]")
            await window.format()
            #expect(window.surface.textView.string == "[1,\n 2 3]")
            #expect(!document.hasUnautosavedChanges)
            #expect(window.surface.textView.selectedRange() == NSRange(location: 7, length: 1))
            #expect(window.status.diagnostics?.count == 1)
        }

        @Test func formattingTextThatChangedMeanwhileIsDiscarded() async throws {
            let (_, window) = try open("[1]")
            async let formatting: Void = window.format()
            await Task.yield()
            window.surface.textView.insertText("2", replacementRange: NSRange(location: 2, length: 0))
            await formatting
            let text = window.surface.textView.string
            // Either the edit came first and was formatted, or the older result was dropped. Never a mix.
            #expect(text == "[12]" || text == "[\n    12\n]")
        }

        @Test func convertOpensADraftAndLeavesTheOriginal() async throws {
            let (_, window) = try open(#"{"a":1}"#)
            await window.run(try command("json.toYAML", window))
            #expect(window.surface.textView.string == #"{"a":1}"#)
            let draft = try #require(testController.documents.compactMap { $0 as? Document }.first { $0.text == "a: 1\n" })
            #expect(draft.isPlainviewDraft)
            #expect(draft.bundle?.info.id == "yaml")
            draft.close()
            try FileManager.default.removeItem(at: try #require(draft.fileURL))
        }

        @Test func convertingYAMLSaysThatCommentsAreLost() async throws {
            let (_, window) = try open("a: 1 # one\n", name: "a.yml")
            #expect(window.status.typeID == "yaml")
            #expect((window.surface as? EditorView)?.controller.indentWidth == 2)
            await window.run(try command("yaml.toJSON", window))
            let draft = try #require(testController.documents.compactMap { $0 as? Document }.first { $0.text == "{\n    \"a\": 1\n}\n" })
            #expect(draft.bundle?.info.id == "json")
            guard case .notice = draft.problem else { Issue.record("no notice"); return }
            draft.close()
            try FileManager.default.removeItem(at: try #require(draft.fileURL))
        }

        @Test func languageMenuIsNamedAfterTheType() throws {
            let (document, window) = try open("{}")
            let menu = MainMenu(controller: testController)
            menu.updateLanguageMenu(for: window)
            #expect(menu.languageMenu.title == "JSON")
            #expect(menu.languageMenu.items.map(\.title) == ["Format", "", "Minify", "Sort Keys", "Convert to YAML"])
            document.chooseType(Document.plainTextID)
            menu.updateLanguageMenu(for: window)
            #expect(menu.languageMenu.title == "Plain Text")
        }

        @Test func toolbarButtonsWorkAndFollowTheType() async throws {
            let (document, window) = try open(#"{"a":[1]}"#)
            let items = try #require(window.window?.toolbar?.items.filter { $0.action != nil })
            #expect(items.map(\.label) == ["Format", "Collapse All", "Expand All"])
            #expect(items.compactMap(\.image).count == 3)
            #expect(items.compactMap(\.toolTip).count == 3)
            func press(_ index: Int) { NSApplication.shared.sendAction(items[index].action!, to: items[index].target, from: items[index]) }

            press(0)
            let formatted = "{\n    \"a\": [\n        1\n    ]\n}"
            #expect(await waitUntil { window.surface.textView.string == formatted })
            let controller = try #require(window.surface as? EditorView).controller
            let edits = document.hasUnautosavedChanges
            press(1)
            #expect(controller.state.hiddenRanges.count == 1)
            press(2)
            #expect(controller.state.hiddenRanges.isEmpty)
            #expect(window.surface.textView.string == formatted)
            #expect(document.hasUnautosavedChanges == edits)

            for item in items { item.validate() }
            #expect(items.map(\.isEnabled) == [true, true, true])
            document.chooseType(Document.plainTextID)
            for item in items { item.validate() }
            #expect(items.map(\.isEnabled) == [false, false, false])
        }

        @Test func viewMenuHasTheCollapseCommands() throws {
            let menu = MainMenu(controller: testController).menu
            let view = try #require(menu.items.first { $0.title == "View" }?.submenu)
            #expect(view.items.map(\.title) == ["Command Palette…", "", "Collapse All", "Expand All"])
            #expect(PaletteEntry.shortcut(of: view.items[2]) == "⌥⇧⌘←")
            #expect(PaletteEntry.shortcut(of: view.items[3]) == "⌥⇧⌘→")
        }

        @Test func noticesStayUntilDismissed() async throws {
            let (document, window) = try open("[]")
            document.show(notice: "Comments were removed.")
            window.surface.textView.insertText(" ", replacementRange: NSRange(location: 1, length: 0))
            await withCheckedContinuation { done in document.saveNow { done.resume() } }
            #expect(window.status.problem == .notice("Comments were removed."))
            document.dismissNotice()
            #expect(window.status.problem == nil)
        }

        @Test func paletteFindsCommandsByWords() {
            let entries = ["File: Open…", "JSON: Sort Keys", "Edit: Find: Find Next"].enumerated()
                .map { PaletteEntry(id: $0.offset, title: $0.element, shortcut: "", item: nil) }
            #expect(PaletteEntry.matching("sort js", in: entries).map(\.id) == [1])
            #expect(PaletteEntry.matching("", in: entries).count == 3)
            #expect(PaletteEntry.matching("zzz", in: entries).isEmpty)
        }
    }
}
```

- [ ] **Step 2: Run the tests and see them fail**

Run: `swift test`
Expected: the two YAML tests fail, because the app does not know the type yet.

- [ ] **Step 3: Implement**

`Sources/PlainviewApp/BuiltInBundles.swift`:

```swift
import JSONBundle
import PlainviewKit
import YAMLBundle

extension BundleRegistry {
    /// Every bundle compiled into the app.
    public static let builtIn = BundleRegistry([JSONLanguage(), YAMLLanguage()])
}
```

`Sources/PlainviewApp/DocumentWindowController.swift`:

```swift
import AppKit
import Observation
import PlainviewEditor
import PlainviewKit
import SwiftUI

/// Lets the status bar, which is created first, call the window controller.
@MainActor
private final class StatusActions {
    var showFirstProblem: (() -> Void)?
}

/// Shows one document: problem banner, editing area and status bar.
public final class DocumentWindowController: NSWindowController {
    /// Larger files use `LargeTextView`. TextKit 2 becomes very slow somewhere above 6 MB.
    static let largeFileLimit = 5_000_000

    public private(set) var surface: any TextSurface
    let status = WindowStatus()
    private let source: Document
    private let settings: AppSettings
    private let stack = NSStackView()
    private var isReloading = false
    private var editCount = 0
    private var validation: Task<Void, Never>?
    private var toolbar: WindowToolbar?
    private let banner: NSView
    let statusBar: NSView

    init(document: Document, settings: AppSettings = .shared) {
        source = document
        self.settings = settings
        surface = Self.makeSurface(text: document.text)
        banner = NSHostingView(rootView: ProblemBanner(status: status, document: document))
        let actions = StatusActions()
        statusBar = NSHostingView(rootView: StatusBar(
            status: status, chooseType: { document.chooseType($0) }, showFirstProblem: { actions.showFirstProblem?() }))

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 760, height: 560),
            styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.tabbingMode = .preferred
        window.tabbingIdentifier = "PlainviewDocument"
        // Drafts reopen through `DocumentController`; saved files are not reopened.
        window.isRestorable = false
        window.center()
        super.init(window: window)
        shouldCascadeWindows = true

        stack.orientation = .vertical
        stack.spacing = 0
        stack.alignment = .leading
        stack.distribution = .fill
        stack.addArrangedSubview(banner)
        stack.addArrangedSubview(surface.scrollView)
        stack.addArrangedSubview(statusBar)
        for view in [banner, statusBar] { fillWidth(view) }
        banner.isHidden = true
        window.contentView = stack
        let toolbar = WindowToolbar(target: self)
        self.toolbar = toolbar
        window.toolbarStyle = .unifiedCompact
        window.toolbar = toolbar.toolbar

        actions.showFirstProblem = { [weak self] in self?.showFirstProblem() }
        document.onTypeChange = { [weak self] in self?.applyType() }
        document.onStateChange = { [weak self] in self?.refreshStatus() }
        document.onReload = { [weak self] in self?.reload() }
        connectSurface()
        observeSettings()
        applyType()
        refreshStatus()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not supported") }

    private static func makeSurface(text: String) -> any TextSurface {
        text.utf16.count > largeFileLimit ? LargeTextView(text: text) : EditorView(text: text)
    }

    private func fillWidth(_ view: NSView) {
        view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
    }

    // MARK: Connecting the text view

    private func connectSurface() {
        let textView = surface.textView
        source.textSource = { [unowned textView] in textView.string }
        let center = NotificationCenter.default
        // The storage reports every change. The text view's own notification can miss undo.
        center.addObserver(self, selector: #selector(storageChanged(_:)),
                           name: NSTextStorage.didProcessEditingNotification, object: textView.textStorage)
        center.addObserver(self, selector: #selector(selectionChanged),
                           name: NSTextView.didChangeSelectionNotification, object: textView)
        surface.scrollView.setContentHuggingPriority(.defaultLow, for: .vertical)
        fillWidth(surface.scrollView)
        textView.setSelectedRange(NSRange(location: 0, length: 0))
        settings.apply(to: textView, in: surface.scrollView)
        window?.initialFirstResponder = textView
        window?.makeFirstResponder(textView)
    }

    /// Replaces the text after the file was reloaded, keeping the caret where possible.
    private func reload() {
        isReloading = true
        defer { isReloading = false }
        let text = source.reloadedText
        let caret = min(surface.textView.selectedRange().location, text.utf16.count)
        if (surface is LargeTextView) == (text.utf16.count > Self.largeFileLimit) {
            surface.textView.string = text
        } else {
            NotificationCenter.default.removeObserver(self, name: nil, object: surface.textView)
            NotificationCenter.default.removeObserver(self, name: nil, object: surface.textView.textStorage)
            let index = stack.arrangedSubviews.firstIndex(of: surface.scrollView) ?? 1
            surface.scrollView.removeFromSuperview()
            surface = Self.makeSurface(text: text)
            stack.insertArrangedSubview(surface.scrollView, at: index)
            connectSurface()
        }
        surface.textView.setSelectedRange(NSRange(location: caret, length: 0))
        settings.apply(to: surface.textView, in: surface.scrollView)
        source.undoManager?.removeAllActions()
        applyType()
        refreshStatus()
    }

    @objc private func storageChanged(_ notification: Notification) {
        guard !isReloading, let storage = notification.object as? NSTextStorage,
              storage.editedMask.contains(.editedCharacters) else { return }
        source.textDidChange()
        editCount += 1
        scheduleValidation()
        // The text view is still in the middle of this edit, so the interface updates afterwards.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.refreshStatus()
            if self.source.isPlainviewDraft { self.synchronizeWindowTitleWithDocumentName() }
        }
    }

    // MARK: Language features

    /// The bundle in use. Large files have none.
    var bundle: (any LanguageBundle)? { surface is EditorView ? source.bundle : nil }

    private func applyType() {
        status.typeID = bundle?.info.id ?? Document.plainTextID
        window?.toolbar?.validateVisibleItems()
        guard let editor = surface as? EditorView else { return }
        editor.controller.grammar = bundle?.grammar
        editor.controller.indentWidth = bundle?.info.indentWidth
        editor.controller.diagnostics = []
        status.diagnostics = nil
        validate()
        NotificationCenter.default.post(name: Self.typeDidChange, object: self)
    }

    static let typeDidChange = Notification.Name("PlainviewTypeDidChange")

    private func scheduleValidation() {
        validation?.cancel()
        validation = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            if !Task.isCancelled { self?.validate() }
        }
    }

    private func validate() {
        validation?.cancel()
        guard let validator = bundle?.validator else { return }
        let text = surface.textView.string
        let count = editCount
        validation = Task { [weak self] in
            let found = await Task.detached(priority: .utility) { validator.validate(text) }.value
            guard let self, !Task.isCancelled, count == self.editCount else { return }
            self.show(found)
        }
    }

    private func show(_ diagnostics: [Diagnostic]) {
        status.diagnostics = diagnostics
        (surface as? EditorView)?.controller.diagnostics = diagnostics
    }

    private func showFirstProblem() {
        guard let problems = status.diagnostics else { return }
        if let first = problems.first(where: { $0.severity == .error }) ?? problems.first { go(to: first) }
    }

    private func go(to problem: Diagnostic) {
        let length = surface.textView.string.utf16.count
        let start = min(problem.range.location, length)
        let range = NSRange(location: start, length: min(problem.range.length, length - start))
        (surface as? EditorView)?.controller.reveal(range)
        surface.textView.setSelectedRange(range)
        surface.textView.scrollRangeToVisible(range)
        window?.makeFirstResponder(surface.textView)
    }

    /// Formats the document. Does nothing if the type has no formatter.
    func format() async {
        guard let formatter = bundle?.formatter else { return }
        await transform(keepsCharacters: true) { .replace(try formatter.format($0, options: $1)) }
    }

    @objc func formatDocument(_ sender: Any?) { Task { await format() } }

    @objc func collapseAll(_ sender: Any?) { (surface as? EditorView)?.controller.collapseAll() }

    @objc func expandAll(_ sender: Any?) { (surface as? EditorView)?.controller.expandAll() }

    private func isAvailable(_ action: Selector?) -> Bool {
        switch action {
        case #selector(formatDocument(_:)): bundle?.formatter != nil
        case #selector(collapseAll(_:)), #selector(expandAll(_:)): bundle?.grammar != nil
        default: true
        }
    }

    func run(_ command: BundleCommand) async {
        await transform(selectionOnly: command.scope == .selection, command.run)
    }

    /// Runs `work` in the background, then applies the result as one undo step.
    /// An invalid document stays as it is, and the problem is shown instead.
    private func transform(
        selectionOnly: Bool = false, keepsCharacters: Bool = false,
        _ work: @escaping @Sendable (String, FormatOptions) throws -> BundleCommand.Result
    ) async {
        let textView = surface.textView
        let all = NSRange(location: 0, length: textView.string.utf16.count)
        let selected = textView.selectedRange()
        let target = selectionOnly && selected.length > 0 ? selected : all
        let text = (textView.string as NSString).substring(with: target)
        let options = FormatOptions(tabWidth: settings.tabWidth)
        let count = editCount
        let result = await Task.detached(priority: .userInitiated) { Result { try work(text, options) } }.value
        guard count == editCount else { return } // The text changed meanwhile.

        switch result {
        case .success(.replace(let new)):
            guard new != text, textView.shouldChangeText(in: target, replacementString: new) else { return }
            let caret = keepsCharacters ? Self.matchingCaret(selected.location, in: text, new) : selected.location
            textView.textStorage?.replaceCharacters(in: target, with: new)
            textView.didChangeText()
            textView.setSelectedRange(NSRange(location: min(caret, textView.string.utf16.count), length: 0))
            textView.scrollRangeToVisible(textView.selectedRange())
        case .success(.newDraft(let new, let bundleID, let notice)):
            guard let controller = NSDocumentController.shared as? DocumentController else { return }
            do {
                let draft = try controller.openDraft(text: new, type: bundleID, display: window?.isVisible == true)
                if let notice { draft.show(notice: notice) }
            } catch { controller.presentError(error) }
        case .failure(let problem as Diagnostic):
            NSSound.beep()
            let moved = Diagnostic(range: NSRange(location: problem.range.location + target.location, length: problem.range.length),
                                   severity: problem.severity, message: problem.message)
            show([moved])
            go(to: moved)
        case .failure(let error):
            NSDocumentController.shared.presentError(error)
        }
    }

    /// Finds the same place after only spacing changed, by counting the other characters before it.
    static func matchingCaret(_ caret: Int, in old: String, _ new: String) -> Int {
        func isSpace(_ unit: UInt16) -> Bool { unit == 0x20 || (0x09...0x0D).contains(unit) }
        var remaining = old.utf16.prefix(caret).count { !isSpace($0) }
        if remaining == 0 { return 0 }
        for (offset, unit) in new.utf16.enumerated() where !isSpace(unit) {
            remaining -= 1
            if remaining == 0 { return offset + 1 }
        }
        return new.utf16.count
    }

    @objc private func selectionChanged() { refreshPosition() }

    // MARK: Status

    private func refreshStatus() {
        status.encoding = source.format.encodingName
        status.lineEnding = source.format.lineEnding.rawValue
        status.isLarge = surface is LargeTextView
        status.problem = source.problem
        status.canConvertToUTF8 = source.format.encoding == .windowsCP1252
        banner.isHidden = source.problem == nil
        refreshPosition()
    }

    private func refreshPosition() {
        guard let editor = surface as? EditorView else {
            status.position = nil
            return
        }
        let caret = editor.textView.selectedRange().location
        let lines = editor.controller.lines
        let line = lines.line(at: caret)
        let before = NSRange(location: lines.starts[line], length: caret - lines.starts[line])
        let column = (editor.textView.string as NSString).substring(with: before).count
        status.position = (line + 1, column + 1)
    }

    private func observeSettings() {
        withObservationTracking {
            _ = (settings.fontName, settings.fontSize, settings.tabWidth, settings.wrapsLines, settings.disabledBundles)
        } onChange: { [weak self] in
            DispatchQueue.main.async {
                guard let self else { return }
                self.settings.apply(to: self.surface.textView, in: self.surface.scrollView)
                if self.status.typeID != (self.bundle?.info.id ?? Document.plainTextID) { self.applyType() }
                self.observeSettings()
            }
        }
    }

    /// The + button in the tab bar.
    public override func newWindowForTab(_ sender: Any?) {
        NSDocumentController.shared.newDocument(sender)
    }
}

extension DocumentWindowController: NSToolbarItemValidation, NSMenuItemValidation {
    public func validateToolbarItem(_ item: NSToolbarItem) -> Bool { isAvailable(item.action) }

    public func validateMenuItem(_ item: NSMenuItem) -> Bool { isAvailable(item.action) }
}
```

- [ ] **Step 4: Run the tests and see them pass**

Run: `swift test`
Expected: all tests pass.

- [ ] **Commit**

```bash
git add -A Package.swift Package.resolved Sources Tests
git commit -m "feat: support YAML in the app"
```

### Task 4: Check the app

**Files:**
- Create: `docs/superpowers/results/yaml-bundle.md`

- [ ] **Step 1: Build and take pictures**

```bash
scripts/build-app.sh
printf '# Server\nname:   web\nports:\n- 80\n- 443 # secure\nnote: |\n   two\n   lines\nname: again\n' > build/sample.yaml
build/Plainview.app/Contents/MacOS/Plainview --snapshot build/sample.yaml build/yaml-light.png
build/Plainview.app/Contents/MacOS/Plainview --snapshot build/sample.yaml build/yaml-dark.png --dark
```

Expected: colored tokens, − controls on `ports` and `note`, and a red dot and underline on the second `name`.

- [ ] **Step 2: Repeat the data safety checks**

Type and quit at once, undo and quit at once, force quit after autosave, close a tab at once, and change an open file from outside. Nothing may be lost or overwritten.

- [ ] **Step 3: Try it by hand**

Run: `build/Plainview.app/Contents/MacOS/Plainview -DraftsFolder "$PWD/build/drafts" `

1. Open a YAML file with comments. Colors appear, and − and + collapse sections.
2. Format fixes indentation and keeps every comment. One Undo restores the text.
3. Press Tab at the start of a line. It inserts two spaces.
4. Break the indentation. The error appears in the status bar, and clicking it goes there.
5. Sort Keys moves comments with their entries.
6. Convert to JSON opens a JSON draft and says that comments were left out.
7. In a JSON file, Convert to YAML opens a YAML draft with colors.

- [ ] **Step 4: Record the results and show the user**

```bash
git add docs
git commit -m "docs: record YAML bundle results"
```

Get the user's decision before merging into `main` locally. Do not push; the project is local only.
