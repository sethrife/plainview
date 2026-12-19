# JSON Bundle Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Add the bundle interface and a JSON bundle with coloring, collapsing, formatting, validation and commands.

**Architecture:** Bundles implement `LanguageBundle` in `PlainviewKit` and only turn text into results. The editor parses with Tree-sitter and draws colors and underlines without storing them in the text. The app chooses the bundle, runs formatting, validation and commands in the background, and applies each result as one undo step.

**Tech Stack:** Swift 6.4, AppKit, SwiftUI, Swift Testing, SwiftTreeSitter 0.10 (BSD), tree-sitter-json 0.24 (MIT).

**Spec:** `docs/superpowers/specs/2026-12-19-plainview-design.md`

---

## Background

- This is plan 3 of 5. YAML is plan 4. Until then, Convert to YAML opens a draft shown as plain text.
- Texts up to 100,000 characters parse at once. Longer ones parse in the background, and `FoldState` and `SyntaxTree.edited` keep positions right until the new parse arrives.
- `willProcessEditing` reports the exact edit. `didProcessEditing` widens it to whole paragraphs, so it is not used.
- Never change document or window state in the middle of a text edit. Laying out a text view then crashes.
- JSON work is recursive, so it runs through `withLargeStack`. Nesting deeper than 500 levels is reported as an error.
- `JSONReader` is strict. Foundation's reader accepts a trailing comma in arrays, so it is no substitute.
- The first build downloads the two packages from GitHub.

Create a branch before Task 1:

```bash
cd /Users/srife/Projects/Plainview
git switch -c json-bundle
```

---

### Task 1: Bundle interface and syntax tree

Folds now move themselves after an edit, because a new parse may arrive later.

**Files (create, or replace with the content shown):**
- `Package.swift`
- `Tests/PlainviewKitTests/BundleRegistryTests.swift`
- `Tests/PlainviewKitTests/FoldStateTests.swift`
- `Sources/PlainviewKit/LanguageBundle.swift`
- `Sources/PlainviewKit/Grammar.swift`
- `Sources/PlainviewKit/LargeStack.swift`
- `Sources/PlainviewKit/Fold.swift`
- `Sources/PlainviewKit/FoldState.swift`

- [ ] **Step 1: Write the failing tests**

`Package.swift`:

```swift
// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Plainview",
    platforms: [.macOS(.v26)],
    dependencies: [
        .package(url: "https://github.com/ChimeHQ/SwiftTreeSitter", from: "0.10.0"),
    ],
    targets: [
        .target(name: "PlainviewKit", dependencies: [.product(name: "SwiftTreeSitter", package: "SwiftTreeSitter")]),
        .target(name: "PlainviewEditor", dependencies: ["PlainviewKit"]),
        .target(name: "PlainviewApp", dependencies: ["PlainviewEditor", "PlainviewKit"]),
        .executableTarget(name: "Plainview", dependencies: ["PlainviewApp"]),
        .executableTarget(name: "FoldingPrototype", dependencies: ["PlainviewEditor"]),
        .testTarget(name: "PlainviewKitTests", dependencies: ["PlainviewKit"]),
        .testTarget(name: "PlainviewEditorTests", dependencies: ["PlainviewEditor", "PlainviewKit"]),
        .testTarget(name: "PlainviewAppTests", dependencies: ["PlainviewApp", "PlainviewEditor", "PlainviewKit"]),
    ]
)
```

`Tests/PlainviewKitTests/BundleRegistryTests.swift`:

```swift
import Testing
import PlainviewKit

private struct Minimal: LanguageBundle {
    let info = BundleInfo(id: "x", name: "X", fileExtensions: ["x", "xx"])
    let grammar: Grammar? = nil
    let formatter: (any TextFormatter)? = nil
    let validator: (any TextValidator)? = nil
    let commands: [BundleCommand] = []
}

@Test func registryMatchesExtensionsIgnoringCase() {
    let registry = BundleRegistry([Minimal()])
    #expect(registry.bundle(forExtension: "XX")?.info.id == "x")
    #expect(registry.bundle(forExtension: "txt") == nil)
    #expect(registry.bundle(forExtension: "") == nil)
    #expect(registry.bundle(id: "x")?.info.name == "X")
}
```

`Tests/PlainviewKitTests/FoldStateTests.swift`:

```swift
import Foundation
import Testing
import PlainviewKit

private let text = "{\n  a: {\n   b\n  }\n}"

private func makeState(_ text: String = text) -> FoldState {
    var state = FoldState()
    let string = text as NSString
    let outer = string.range(of: "{").location
    let inner = string.range(of: "a: {").location + 3
    let innerEnd = string.range(of: "  }").location + 3
    state.setFolds(Fold.resolve(
        [FoldRange(start: inner, end: innerEnd), FoldRange(start: outer, end: string.length)],
        in: text, lines: LineIndex(text)))
    return state
}

@Test func toggleCollapsesAndExpands() throws {
    var state = makeState()
    let inner = try #require(state.fold(atLine: 1))
    state.toggle(inner)
    #expect(state.isCollapsed(inner))
    #expect(state.hiddenRanges == [inner.hiddenRange])
    state.toggle(inner)
    #expect(state.hiddenRanges.isEmpty)
}

@Test func nestedCollapsesMergeAndInnerSurvivesOuter() throws {
    var state = makeState()
    let outer = try #require(state.fold(atLine: 0))
    let inner = try #require(state.fold(atLine: 1))
    state.toggle(inner)
    state.toggle(outer)
    #expect(state.hiddenRanges == [outer.hiddenRange])
    state.toggle(outer)
    #expect(state.hiddenRanges == [inner.hiddenRange])
}

@Test func hiddenRangeLookupUsesHalfOpenBounds() throws {
    var state = makeState()
    let inner = try #require(state.fold(atLine: 1))
    state.toggle(inner)
    #expect(state.hiddenRange(containing: inner.hiddenRange.location - 1) == nil)
    #expect(state.hiddenRange(containing: inner.hiddenRange.location) == inner.hiddenRange)
    #expect(state.hiddenRange(containing: NSMaxRange(inner.hiddenRange)) == nil)
}

@Test func revealExpandsEveryEnclosingFold() throws {
    var state = makeState()
    state.toggle(try #require(state.fold(atLine: 0)))
    state.toggle(try #require(state.fold(atLine: 1)))
    let hit = (text as NSString).range(of: "b")
    #expect(state.reveal(hit) == true)
    #expect(state.hiddenRanges.isEmpty)
    #expect(state.reveal(hit) == false)
}

@Test func editBeforeACollapsedFoldMovesIt() throws {
    var state = makeState()
    state.toggle(try #require(state.fold(atLine: 1)))
    let edited = "{\nxx  a: {\n   b\n  }\n}"
    state.applyEdit(editedRange: NSRange(location: 2, length: 2), delta: 2)
    state.setFolds(makeState(edited).folds)
    let inner = try #require(state.fold(atLine: 1))
    #expect(state.isCollapsed(inner))
}

@Test func foldsMoveThemselvesUntilTheNextParse() throws {
    var state = makeState()
    let inner = try #require(state.fold(atLine: 1))
    state.toggle(inner)
    // Two lines added at the top.
    state.applyEdit(editedRange: NSRange(location: 0, length: 2), delta: 2, lineDelta: 2)
    let moved = try #require(state.fold(atLine: 3))
    #expect(moved.id == inner.id + 2)
    #expect(state.isCollapsed(moved))
    #expect(state.hiddenRanges == [NSRange(location: inner.hiddenRange.location + 2, length: inner.hiddenRange.length)])
}

@Test func editInsideHiddenTextExpandsTheFold() throws {
    var state = makeState()
    state.toggle(try #require(state.fold(atLine: 1)))
    let location = (text as NSString).range(of: "b").location
    let edited = "{\n  a: {\n   xb\n  }\n}"
    state.applyEdit(editedRange: NSRange(location: location, length: 1), delta: 1)
    state.setFolds(makeState(edited).folds)
    #expect(state.hiddenRanges.isEmpty)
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

    public init(id: String, name: String, fileExtensions: [String]) {
        self.id = id
        self.name = name
        self.fileExtensions = fileExtensions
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
        return result?.copy().map { SyntaxTree(tree: $0, grammar: grammar) }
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

`Sources/PlainviewKit/LargeStack.swift`:

```swift
import Foundation

/// Runs recursive work on a thread with plenty of stack. Background threads normally have about 500 KB,
/// which deeply nested documents can exhaust.
public func withLargeStack<Value: Sendable>(_ work: @escaping @Sendable () throws -> Value) throws -> Value {
    let box = ResultBox<Value>()
    let done = DispatchSemaphore(value: 0)
    let thread = Thread {
        box.result = Result(catching: work)
        done.signal()
    }
    thread.stackSize = 64 << 20
    thread.qualityOfService = .userInitiated
    thread.start()
    done.wait()
    return try box.result!.get()
}

/// Safe to share because the semaphore orders the one write before the one read.
private final class ResultBox<Value>: @unchecked Sendable {
    var result: Result<Value, any Error>?
}
```

`Sources/PlainviewKit/Fold.swift`:

```swift
import Foundation

/// A collapsible region as a parser reports it, in UTF-16 offsets.
public struct FoldRange: Hashable, Sendable {
    /// Offset of the first character, such as `{`.
    public let start: Int
    /// Offset just past the last character, such as `}`.
    public let end: Int

    public init(start: Int, end: Int) {
        self.start = start
        self.end = end
    }
}

/// A collapsible region resolved to whole lines.
public struct Fold: Hashable, Sendable {
    /// Offset of the opening character. Identifies the fold.
    public internal(set) var id: Int
    public internal(set) var headerLine: Int
    /// The whole lines to hide when collapsed.
    public internal(set) var hiddenRange: NSRange
    /// Text drawn after the header line when collapsed, such as ` … },`.
    public let suffix: String

    /// Resolves parser ranges to folds, sorted by line, with at most one per header line.
    public static func resolve(_ ranges: [FoldRange], in text: String, lines: LineIndex) -> [Fold] {
        var longest: [Int: FoldRange] = [:]
        for range in ranges {
            let header = lines.line(at: range.start)
            guard lines.line(at: max(range.start, range.end - 1)) > header else { continue }
            if let known = longest[header], known.end >= range.end { continue }
            longest[header] = range
        }

        let string = text as NSString
        return longest.compactMap { header, range in
            let last = lines.line(at: range.end - 1)
            // A closing line that opens another fold, such as `}, {`, must stay visible.
            let keepsLastLine = longest[last] != nil
            let lastHidden = keepsLastLine ? last - 1 : last
            guard lastHidden > header else { return nil }

            let start = lines.range(ofLine: header + 1).location
            let hidden = NSRange(location: start, length: NSMaxRange(lines.range(ofLine: lastHidden)) - start)
            var suffix = " …"
            if !keepsLastLine {
                let closing = string.substring(with: lines.range(ofLine: last))
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if let first = closing.first, "}])".contains(first) { suffix += " " + closing }
            }
            return Fold(id: range.start, headerLine: header, hiddenRange: hidden, suffix: suffix)
        }
        .sorted { $0.headerLine < $1.headerLine }
    }
}
```

`Sources/PlainviewKit/FoldState.swift`:

```swift
import Foundation

/// Tracks which folds are collapsed. Never changes the text.
public struct FoldState: Sendable {
    public private(set) var folds: [Fold] = []
    private var collapsed: Set<Int> = []
    /// Hidden ranges, sorted and merged.
    public private(set) var hiddenRanges: [NSRange] = []

    public init() {}

    public func fold(atLine line: Int) -> Fold? {
        var low = 0
        var high = folds.count
        while low < high {
            let middle = (low + high) / 2
            if folds[middle].headerLine < line { low = middle + 1 } else { high = middle }
        }
        return low < folds.count && folds[low].headerLine == line ? folds[low] : nil
    }

    public func isCollapsed(_ fold: Fold) -> Bool { collapsed.contains(fold.id) }

    public mutating func toggle(_ fold: Fold) {
        if collapsed.remove(fold.id) == nil { collapsed.insert(fold.id) }
        rebuild()
    }

    /// Replaces the folds, dropping collapsed entries that no longer exist.
    public mutating func setFolds(_ newFolds: [Fold]) {
        folds = newFolds
        collapsed.formIntersection(newFolds.map(\.id))
        rebuild()
    }

    /// Moves every fold to follow an edit, until freshly parsed folds arrive through `setFolds`.
    /// Folds whose hidden text was edited, or joined to the header line, expand.
    /// `editedRange` is in the new text; `delta` and `lineDelta` are the changes in length and line count.
    public mutating func applyEdit(editedRange: NSRange, delta: Int, lineDelta: Int = 0) {
        let start = editedRange.location
        let oldEnd = NSMaxRange(editedRange) - delta
        var stillCollapsed: Set<Int> = []
        folds = folds.compactMap { fold in
            var moved = fold
            let hidden = fold.hiddenRange
            if oldEnd <= fold.id {
                moved.id += delta
                moved.headerLine += lineDelta
                moved.hiddenRange.location += delta
            } else if start <= fold.id {
                return nil // The opening character itself was replaced.
            } else if oldEnd < hidden.location {
                moved.hiddenRange.location += delta
            } else if start < NSMaxRange(hidden) {
                guard start >= hidden.location, oldEnd <= NSMaxRange(hidden) else { return nil }
                moved.hiddenRange.length += delta
                return moved
            }
            if collapsed.contains(fold.id) { stillCollapsed.insert(moved.id) }
            return moved
        }
        collapsed = stillCollapsed
        rebuild()
    }

    /// Expands every fold hiding any part of `range`. Returns whether anything changed.
    public mutating func reveal(_ range: NSRange) -> Bool {
        let before = collapsed.count
        for fold in folds where collapsed.contains(fold.id) {
            let hidden = fold.hiddenRange
            if range.location < NSMaxRange(hidden) && max(NSMaxRange(range), range.location + 1) > hidden.location {
                collapsed.remove(fold.id)
            }
        }
        guard collapsed.count != before else { return false }
        rebuild()
        return true
    }

    /// The hidden range containing `offset`, if any.
    public func hiddenRange(containing offset: Int) -> NSRange? {
        var low = 0
        var high = hiddenRanges.count
        while low < high {
            let middle = (low + high) / 2
            if NSMaxRange(hiddenRanges[middle]) <= offset { low = middle + 1 } else { high = middle }
        }
        guard low < hiddenRanges.count, hiddenRanges[low].location <= offset else { return nil }
        return hiddenRanges[low]
    }

    private mutating func rebuild() {
        var merged: [NSRange] = []
        for fold in folds where collapsed.contains(fold.id) {
            if let last = merged.last, fold.hiddenRange.location <= NSMaxRange(last) {
                merged[merged.count - 1] = NSUnionRange(last, fold.hiddenRange)
            } else {
                merged.append(fold.hiddenRange)
            }
        }
        hiddenRanges = merged
    }
}
```

- [ ] **Step 4: Run the tests and see them pass**

Run: `swift test`
Expected: all tests pass.

- [ ] **Commit**

```bash
git add -A Package.swift Package.resolved Sources Tests
git commit -m "feat: add bundle interface and syntax tree"
```

### Task 2: JSON bundle

The random tests check that formatting never changes data, that incremental parsing matches a fresh parse, and that the reader agrees with Foundation.

**Files (create, or replace with the content shown):**
- `Package.swift`
- `Tests/JSONBundleTests/JSONTests.swift`
- `Sources/JSONBundle/JSONReader.swift`
- `Sources/JSONBundle/JSONWriter.swift`
- `Sources/JSONBundle/YAMLWriter.swift`
- `Sources/JSONBundle/JSONLanguage.swift`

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
    ],
    targets: [
        .target(name: "PlainviewKit", dependencies: [.product(name: "SwiftTreeSitter", package: "SwiftTreeSitter")]),
        .target(name: "JSONBundle", dependencies: [
            "PlainviewKit",
            .product(name: "SwiftTreeSitter", package: "SwiftTreeSitter"),
            .product(name: "TreeSitterJSON", package: "tree-sitter-json"),
        ]),
        .target(name: "PlainviewEditor", dependencies: ["PlainviewKit"]),
        .target(name: "PlainviewApp", dependencies: ["PlainviewEditor", "PlainviewKit", "JSONBundle"]),
        .executableTarget(name: "Plainview", dependencies: ["PlainviewApp"]),
        .executableTarget(name: "FoldingPrototype", dependencies: ["PlainviewEditor"]),
        .testTarget(name: "PlainviewKitTests", dependencies: ["PlainviewKit"]),
        .testTarget(name: "JSONBundleTests", dependencies: ["JSONBundle", "PlainviewKit"]),
        .testTarget(name: "PlainviewEditorTests", dependencies: ["PlainviewEditor", "PlainviewKit", "JSONBundle"]),
        .testTarget(name: "PlainviewAppTests", dependencies: ["PlainviewApp", "PlainviewEditor", "PlainviewKit"]),
    ]
)
```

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

@Test func reparsingAfterEditsMatchesAFreshParse() throws {
    let grammar = try #require(json.grammar)
    for _ in 0..<300 {
        let text = NSMutableString(string: randomJSON())
        var tree = try #require(SyntaxTree.parse(text as String, grammar: grammar))
        for _ in 0..<4 {
            let start = Int.random(in: 0...text.length)
            let removed = Int.random(in: 0...min(4, text.length - start))
            let inserted = ["", "{", "\"", "1", "],", "\n", "é"].randomElement()!
            text.replaceCharacters(in: NSRange(location: start, length: removed), with: inserted)
            let count = inserted.utf16.count
            tree = tree.edited(NSRange(location: start, length: count), delta: count - removed)
            tree = try #require(SyntaxTree.parse(text as String, grammar: grammar, reusing: tree))
        }
        let fresh = try #require(SyntaxTree.parse(text as String, grammar: grammar))
        let all = NSRange(location: 0, length: text.length)
        #expect(tree.tokens(in: all) == fresh.tokens(in: all))
        #expect(tree.foldRanges() == fresh.foldRanges())
    }
}
```

- [ ] **Step 2: Run the tests and see them fail**

Run: `swift test`
Expected: the build fails because the new code does not exist yet.

- [ ] **Step 3: Implement**

`Sources/JSONBundle/JSONReader.swift`:

```swift
import Foundation
import PlainviewKit

/// A JSON value that remembers the exact source text of strings and numbers.
indirect enum JSONValue {
    case literal(String)
    case string(JSONString)
    case array([JSONValue])
    case object([(key: JSONString, value: JSONValue)])
}

struct JSONString {
    /// Source text, including the quotes.
    let raw: String
    let range: NSRange
    /// The text it stands for. Nil when it holds half of a surrogate pair, which no Swift string can.
    let decoded: String?
}

/// Reads strict JSON. Throws a `Diagnostic` at the first error.
struct JSONReader {
    static let maximumDepth = 500

    private let units: [UInt16]
    private var position = 0
    private var depth = 0
    private(set) var warnings: [Diagnostic] = []

    init(_ text: String) { units = Array(text.utf16) }

    static func read(_ text: String) throws -> (value: JSONValue, warnings: [Diagnostic]) {
        var reader = JSONReader(text)
        let value = try reader.readDocument()
        return (value, reader.warnings)
    }

    private mutating func readDocument() throws -> JSONValue {
        skipSpace()
        guard position < units.count else { throw problem("The document is empty.") }
        let value = try readValue()
        skipSpace()
        if position < units.count { throw problem("Unexpected text after the end of the JSON.") }
        return value
    }

    private mutating func readValue() throws -> JSONValue {
        guard let unit = current else { throw problem("Expected a value.") }
        switch unit {
        case UInt16(ascii: "{"): return try nested { try $0.readObject() }
        case UInt16(ascii: "["): return try nested { try $0.readArray() }
        case UInt16(ascii: "\""): return .string(try readString())
        case UInt16(ascii: "-"), UInt16(ascii: "0")...UInt16(ascii: "9"): return .literal(try readNumber())
        default: return .literal(try readWord())
        }
    }

    private mutating func nested(_ read: (inout JSONReader) throws -> JSONValue) throws -> JSONValue {
        guard depth < Self.maximumDepth else { throw problem("Nested more than \(Self.maximumDepth) levels deep.") }
        depth += 1
        defer { depth -= 1 }
        return try read(&self)
    }

    private mutating func readObject() throws -> JSONValue {
        position += 1
        var members: [(key: JSONString, value: JSONValue)] = []
        var seen: Set<[UInt8]> = []
        skipSpace()
        if take("}") { return .object([]) }
        while true {
            guard current == UInt16(ascii: "\"") else {
                throw problem(current == UInt16(ascii: "}") ? "Remove the comma before this bracket." : "Expected a key in double quotes.")
            }
            let key = try readString()
            // Bytes, because Swift treats differently composed accents as equal and JSON does not.
            if !seen.insert(Array((key.decoded ?? key.raw).utf8)).inserted {
                warnings.append(Diagnostic(range: key.range, severity: .warning, message: "Duplicate key \(key.raw)."))
            }
            skipSpace()
            guard take(":") else { throw problem("Expected a colon after the key.") }
            skipSpace()
            members.append((key, try readValue()))
            skipSpace()
            if take("}") { return .object(members) }
            guard take(",") else { throw problem("Expected a comma or a closing }.") }
            skipSpace()
        }
    }

    private mutating func readArray() throws -> JSONValue {
        position += 1
        var items: [JSONValue] = []
        skipSpace()
        if take("]") { return .array([]) }
        while true {
            if current == UInt16(ascii: "]") { throw problem("Remove the comma before this bracket.") }
            items.append(try readValue())
            skipSpace()
            if take("]") { return .array(items) }
            guard take(",") else { throw problem("Expected a comma or a closing ].") }
            skipSpace()
        }
    }

    private mutating func readString() throws -> JSONString {
        let start = position
        position += 1
        var decoded: [UInt16] = []
        while let unit = current {
            switch unit {
            case UInt16(ascii: "\""):
                position += 1
                return JSONString(raw: text(from: start), range: NSRange(location: start, length: position - start),
                                  decoded: String(validating: decoded, as: UTF16.self))
            case UInt16(ascii: "\\"): decoded.append(try readEscape())
            case 0..<0x20:
                throw unit == 0x0A || unit == 0x0D
                    ? Diagnostic(range: NSRange(location: start, length: position - start), message: "This string has no closing quote.")
                    : problem("Control characters in strings must be escaped.")
            default:
                decoded.append(unit)
                position += 1
            }
        }
        throw Diagnostic(range: NSRange(location: start, length: position - start), message: "This string has no closing quote.")
    }

    private mutating func readEscape() throws -> UInt16 {
        let simple: [UInt16: UInt16] = [
            UInt16(ascii: "\""): 0x22, UInt16(ascii: "\\"): 0x5C, UInt16(ascii: "/"): 0x2F, UInt16(ascii: "b"): 0x08,
            UInt16(ascii: "f"): 0x0C, UInt16(ascii: "n"): 0x0A, UInt16(ascii: "r"): 0x0D, UInt16(ascii: "t"): 0x09,
        ]
        guard position + 1 < units.count else { throw problem("Unfinished escape.") }
        let unit = units[position + 1]
        if let value = simple[unit] {
            position += 2
            return value
        }
        guard unit == UInt16(ascii: "u"), position + 6 <= units.count,
              units[(position + 2)..<(position + 6)].allSatisfy({ Self.isHexDigit($0) }),
              let value = UInt16(String(decoding: units[(position + 2)..<(position + 6)], as: UTF16.self), radix: 16) else {
            throw Diagnostic(range: NSRange(location: position, length: 2), message: "This escape isn't valid in JSON.")
        }
        position += 6
        return value
    }

    private static func isHexDigit(_ unit: UInt16) -> Bool {
        (0x30...0x39).contains(unit) || (0x41...0x46).contains(unit) || (0x61...0x66).contains(unit)
    }

    private mutating func readNumber() throws -> String {
        let start = position
        _ = take("-")
        if !take("0") { try readDigits() }
        if take(".") { try readDigits() }
        if take("e") || take("E") {
            if !take("+") { _ = take("-") }
            try readDigits()
        }
        if let unit = current, Self.isWordUnit(unit) {
            throw Diagnostic(range: NSRange(location: start, length: position - start + 1), message: "This number isn't valid in JSON.")
        }
        return text(from: start)
    }

    private mutating func readDigits() throws {
        let start = position
        while let unit = current, (0x30...0x39).contains(unit) { position += 1 }
        if position == start { throw problem("Expected a digit.") }
    }

    private mutating func readWord() throws -> String {
        let start = position
        while let unit = current, Self.isWordUnit(unit) { position += 1 }
        let word = text(from: start)
        if ["true", "false", "null"].contains(word) { return word }
        if word.isEmpty {
            let isComment = current == UInt16(ascii: "/") || current == UInt16(ascii: "#")
            throw problem(isComment ? "JSON doesn't allow comments." : "Expected a value.")
        }
        throw Diagnostic(range: NSRange(location: start, length: position - start), message: "Text values need double quotes.")
    }

    private static func isWordUnit(_ unit: UInt16) -> Bool {
        (0x30...0x39).contains(unit) || (0x41...0x5A).contains(unit) || (0x61...0x7A).contains(unit) || unit == 0x5F
    }

    // MARK: Helpers

    private var current: UInt16? { position < units.count ? units[position] : nil }

    private mutating func skipSpace() {
        while let unit = current, unit == 0x20 || unit == 0x09 || unit == 0x0A || unit == 0x0D { position += 1 }
    }

    private mutating func take(_ character: Unicode.Scalar) -> Bool {
        guard current == UInt16(ascii: character) else { return false }
        position += 1
        return true
    }

    private func text(from start: Int) -> String { String(decoding: units[start..<position], as: UTF16.self) }

    private func problem(_ message: String) -> Diagnostic {
        // Point at the last character when the text ends too early.
        let location = min(position, max(0, units.count - 1))
        return Diagnostic(range: NSRange(location: location, length: units.isEmpty ? 0 : 1), message: message)
    }
}

extension UInt16 {
    init(ascii scalar: Unicode.Scalar) { self = UInt16(UInt8(ascii: scalar)) }
}
```

`Sources/JSONBundle/JSONWriter.swift`:

```swift
import Foundation

/// Writes JSON values, copying strings and numbers exactly as they were.
enum JSONWriter {
    static func pretty(_ value: JSONValue, indent: Int) -> String {
        var output = ""
        write(value, indent: String(repeating: " ", count: indent), margin: "\n", into: &output)
        return output
    }

    static func minified(_ value: JSONValue) -> String {
        var output = ""
        write(value, indent: nil, margin: "", into: &output)
        return output
    }

    /// Sorts every object by key. Duplicate keys keep their order, because the last one usually wins.
    static func sorted(_ value: JSONValue) -> JSONValue {
        switch value {
        case .literal, .string: value
        case .array(let items): .array(items.map(sorted))
        case .object(let members):
            .object(members.enumerated().sorted { left, right in
                let a = Array((left.element.key.decoded ?? left.element.key.raw).unicodeScalars.map(\.value))
                let b = Array((right.element.key.decoded ?? right.element.key.raw).unicodeScalars.map(\.value))
                return a == b ? left.offset < right.offset : a.lexicographicallyPrecedes(b)
            }.map { ($0.element.key, sorted($0.element.value)) })
        }
    }

    /// `indent` is nil for minified output.
    private static func write(_ value: JSONValue, indent: String?, margin: String, into output: inout String) {
        let inner = indent.map { margin + $0 } ?? ""
        switch value {
        case .literal(let text): output += text
        case .string(let string): output += string.raw
        case .array(let items):
            if items.isEmpty { output += "[]"; return }
            output += "["
            for (index, item) in items.enumerated() {
                if index > 0 { output += "," }
                output += inner
                write(item, indent: indent, margin: inner, into: &output)
            }
            output += margin + "]"
        case .object(let members):
            if members.isEmpty { output += "{}"; return }
            output += "{"
            for (index, member) in members.enumerated() {
                if index > 0 { output += "," }
                output += inner + member.key.raw + (indent == nil ? ":" : ": ")
                write(member.value, indent: indent, margin: inner, into: &output)
            }
            output += margin + "}"
        }
    }
}
```

`Sources/JSONBundle/YAMLWriter.swift`:

```swift
import Foundation
import PlainviewKit

/// Writes JSON values as block-style YAML.
enum YAMLWriter {
    static func write(_ value: JSONValue) throws -> String {
        var output = ""
        try write(value, margin: "", startsLine: true, into: &output)
        return output
    }

    /// `startsLine` is true when the output is already at the right column for a block's first entry.
    private static func write(_ value: JSONValue, margin: String, startsLine: Bool, into output: inout String) throws {
        switch value {
        case .literal(let text): output += text + "\n"
        case .string(let string): output += try scalar(string) + "\n"
        case .array(let items):
            if items.isEmpty { output += "[]\n"; return }
            for (index, item) in items.enumerated() {
                output += index == 0 && startsLine ? "- " : margin + "- "
                try write(item, margin: margin + "  ", startsLine: true, into: &output)
            }
        case .object(let members):
            if members.isEmpty { output += "{}\n"; return }
            var seen: Set<[UInt8]> = []
            for (index, member) in members.enumerated() {
                guard seen.insert(Array((member.key.decoded ?? member.key.raw).utf8)).inserted else {
                    throw Diagnostic(range: member.key.range, message: "YAML doesn't allow the duplicate key \(member.key.raw).")
                }
                output += (index == 0 && startsLine ? "" : margin) + (try scalar(member.key)) + ":"
                if isBlock(member.value) {
                    output += "\n"
                    try write(member.value, margin: margin + "  ", startsLine: false, into: &output)
                } else {
                    output += " "
                    try write(member.value, margin: margin, startsLine: true, into: &output)
                }
            }
        }
    }

    private static func isBlock(_ value: JSONValue) -> Bool {
        switch value {
        case .literal, .string: false
        case .array(let items): !items.isEmpty
        case .object(let members): !members.isEmpty
        }
    }

    /// Words YAML readers may take for something other than text.
    private static let reserved: Set<String> = ["true", "false", "null", "yes", "no", "on", "off", "y", "n"]

    private static func scalar(_ string: JSONString) throws -> String {
        guard let text = string.decoded else {
            throw Diagnostic(range: string.range, message: "This string contains half a character, which YAML can't store.")
        }
        return isPlain(text) ? text : quoted(text)
    }

    /// Deliberately strict: anything unusual is quoted.
    private static func isPlain(_ text: String) -> Bool {
        guard let first = text.utf8.first, isLetter(first), text.utf8.last != UInt8(ascii: " "), text.utf8.count <= 120,
              !reserved.contains(text.lowercased()) else { return false }
        return text.utf8.allSatisfy { isLetter($0) || (0x30...0x39).contains($0) || " _-./".utf8.contains($0) }
    }

    private static func isLetter(_ byte: UInt8) -> Bool { (0x41...0x5A).contains(byte) || (0x61...0x7A).contains(byte) }

    private static func quoted(_ text: String) -> String {
        var output = "\""
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\"": output += "\\\""
            case "\\": output += "\\\\"
            case "\n": output += "\\n"
            case "\r": output += "\\r"
            case "\t": output += "\\t"
            case _ where scalar.value < 0x20 || (0x7F...0xA0).contains(scalar.value)
                || [0x2028, 0x2029, 0xFEFF, 0xFFFE, 0xFFFF].contains(scalar.value):
                output += "\\u" + String(format: "%04x", scalar.value)
            default: output.unicodeScalars.append(scalar)
            }
        }
        return output + "\""
    }
}
```

`Sources/JSONBundle/JSONLanguage.swift`:

```swift
import Foundation
import PlainviewKit
import SwiftTreeSitter
import TreeSitterJSON

/// JSON support.
public struct JSONLanguage: LanguageBundle {
    public let info = BundleInfo(id: "json", name: "JSON", fileExtensions: ["json"])
    public let grammar: Grammar?
    public let formatter: (any TextFormatter)? = JSONFormatter()
    public let validator: (any TextValidator)? = JSONValidator()

    public init() {
        grammar = try? Grammar(
            language: Language(language: tree_sitter_json()),
            highlights: """
                (string) @string
                (pair key: (string) @key)
                (number) @number
                [(true) (false) (null)] @literal
                (comment) @comment
                (escape_sequence) @escape
                """,
            foldTypes: ["object", "array"])
    }

    public let commands = [
        BundleCommand(id: "json.minify", title: "Minify") { text, _ in
            try withLargeStack { .replace(JSONWriter.minified(try JSONReader.read(text).value)) }
        },
        BundleCommand(id: "json.sortKeys", title: "Sort Keys") { text, options in
            try withLargeStack {
                let sorted = JSONWriter.sorted(try JSONReader.read(text).value)
                return .replace(JSONWriter.pretty(sorted, indent: options.tabWidth) + finalNewline(of: text))
            }
        },
        BundleCommand(id: "json.toYAML", title: "Convert to YAML") { text, _ in
            try withLargeStack {
                .newDraft(text: try YAMLWriter.write(JSONReader.read(text).value), bundleID: "yaml", notice: nil)
            }
        },
    ]
}

struct JSONFormatter: TextFormatter {
    func format(_ text: String, options: FormatOptions) throws -> String {
        try withLargeStack {
            JSONWriter.pretty(try JSONReader.read(text).value, indent: options.tabWidth) + finalNewline(of: text)
        }
    }
}

struct JSONValidator: TextValidator {
    func validate(_ text: String) -> [Diagnostic] {
        // A new, empty document is not an error.
        if text.allSatisfy(\.isWhitespace) { return [] }
        do { return try withLargeStack { try JSONReader.read(text).warnings } } catch let problem as Diagnostic { return [problem] } catch { return [] }
    }
}

private func finalNewline(of text: String) -> String { text.last?.isNewline == true ? "\n" : "" }
```

- [ ] **Step 4: Run the tests and see them pass**

Run: `swift test`
Expected: all tests pass.

- [ ] **Commit**

```bash
git add -A Package.swift Package.resolved Sources Tests
git commit -m "feat: add JSON bundle"
```

### Task 3: Coloring and collapsing in the editor

Tree-sitter replaces the bracket scanner, and the folding prototype has done its job.

**Files (create, or replace with the content shown):**
- `Package.swift`
- `Tests/PlainviewEditorTests/FoldingControllerTests.swift`
- `Tests/PlainviewEditorTests/CollapsedEditingTests.swift`
- `Tests/PlainviewEditorTests/SyntaxTests.swift`
- `Sources/PlainviewEditor/TokenColors.swift`
- `Sources/PlainviewEditor/FoldingController.swift`
- `Sources/PlainviewEditor/EditorView.swift`
- `Sources/PlainviewEditor/GutterView.swift`

**Delete:**
- `Sources/FoldingPrototype`
- `Sources/PlainviewEditor/BracketScanner.swift`
- `Tests/PlainviewEditorTests/BracketScannerTests.swift`
- `Sources/PlainviewKit/TextEdit.swift`
- `Tests/PlainviewKitTests/TextEditTests.swift`

- [ ] **Remove what this task replaces**

```bash
git rm -r Sources/FoldingPrototype Sources/PlainviewEditor/BracketScanner.swift Tests/PlainviewEditorTests/BracketScannerTests.swift Sources/PlainviewKit/TextEdit.swift Tests/PlainviewKitTests/TextEditTests.swift
```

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
    ],
    targets: [
        .target(name: "PlainviewKit", dependencies: [.product(name: "SwiftTreeSitter", package: "SwiftTreeSitter")]),
        .target(name: "JSONBundle", dependencies: [
            "PlainviewKit",
            .product(name: "SwiftTreeSitter", package: "SwiftTreeSitter"),
            .product(name: "TreeSitterJSON", package: "tree-sitter-json"),
        ]),
        .target(name: "PlainviewEditor", dependencies: ["PlainviewKit"]),
        .target(name: "PlainviewApp", dependencies: ["PlainviewEditor", "PlainviewKit", "JSONBundle"]),
        .executableTarget(name: "Plainview", dependencies: ["PlainviewApp"]),
        .testTarget(name: "PlainviewKitTests", dependencies: ["PlainviewKit"]),
        .testTarget(name: "JSONBundleTests", dependencies: ["JSONBundle", "PlainviewKit"]),
        .testTarget(name: "PlainviewEditorTests", dependencies: ["PlainviewEditor", "PlainviewKit", "JSONBundle"]),
        .testTarget(name: "PlainviewAppTests", dependencies: ["PlainviewApp", "PlainviewEditor", "PlainviewKit"]),
    ]
)
```

`Tests/PlainviewEditorTests/FoldingControllerTests.swift`:

```swift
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
}
```

`Tests/PlainviewEditorTests/CollapsedEditingTests.swift`:

```swift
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

`Sources/PlainviewEditor/TokenColors.swift`:

```swift
import AppKit
import PlainviewKit

enum TokenColors {
    /// Created once: adaptive colors are only equal to themselves.
    private static let colors = Dictionary(uniqueKeysWithValues: TokenKind.allCases.map { ($0, makeColor(for: $0)) })

    static func color(for kind: TokenKind) -> NSColor { colors[kind] ?? .textColor }

    private static func makeColor(for kind: TokenKind) -> NSColor {
        switch kind {
        case .key: pair(0x7A3E9D, 0xD2A8FF)
        case .string: pair(0xA8321F, 0xFF9E8A)
        case .number: pair(0x1F56B5, 0x8AB8FF)
        case .literal: pair(0x0B6E6E, 0x6FD6D6)
        case .escape: pair(0x8A5A00, 0xE8C060)
        case .comment: pair(0x5F6B76, 0x98A4AF)
        case .anchor, .tag: pair(0x2E6B2E, 0x8FD48F)
        }
    }

    private static func pair(_ light: Int, _ dark: Int) -> NSColor {
        NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? rgb(dark) : rgb(light) }
    }

    private static func rgb(_ value: Int) -> NSColor {
        NSColor(srgbRed: CGFloat(value >> 16 & 255) / 255, green: CGFloat(value >> 8 & 255) / 255,
                blue: CGFloat(value & 255) / 255, alpha: 1)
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
        if state.isCollapsed(fold) { moveSelectionOut(of: fold) }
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

    private func moveSelectionOut(of fold: Fold) {
        let selection = textView.selectedRange()
        let hidden = fold.hiddenRange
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

`Sources/PlainviewEditor/EditorView.swift`:

```swift
import AppKit
import PlainviewKit

/// A scrolling text view with a gutter and collapsing.
@MainActor
public final class EditorView: TextSurface {
    public let scrollView: NSScrollView
    public let controller: FoldingController
    public let gutter: GutterView
    public var textView: NSTextView { controller.textView }

    public init(text: String, grammar: Grammar? = nil) {
        let (scrollView, textView) = makeScrollingTextView(text: text, textKit2: true)

        self.scrollView = scrollView
        controller = FoldingController(textView: textView, grammar: grammar)
        gutter = GutterView(scrollView: scrollView, controller: controller)
        scrollView.verticalRulerView = gutter
        scrollView.hasVerticalRuler = true
        scrollView.rulersVisible = true
    }
}
```

`Sources/PlainviewEditor/GutterView.swift`:

```swift
import AppKit
import PlainviewKit

/// Draws line numbers and the − and + collapse controls.
public final class GutterView: NSRulerView {
    private let controller: FoldingController
    private let font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)

    public init(scrollView: NSScrollView, controller: FoldingController) {
        self.controller = controller
        super.init(scrollView: scrollView, orientation: .verticalRuler)
        clientView = controller.textView
        ruleThickness = 56
        clipsToBounds = true
        controller.onChange = { [weak self] in self?.needsDisplay = true }
        scrollView.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(
            self, selector: #selector(scrolled),
            name: NSView.boundsDidChangeNotification, object: scrollView.contentView)
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError("not supported") }

    @objc private func scrolled() { needsDisplay = true }

    /// Visible lines with their vertical position and height in gutter coordinates.
    public func visibleLines() -> [(line: Int, y: CGFloat, height: CGFloat)] {
        let textView = controller.textView
        guard let layout = textView.textLayoutManager, let content = layout.textContentManager else { return [] }
        let visible = textView.visibleRect
        var result: [(line: Int, y: CGFloat, height: CGFloat)] = []
        let first = layout.textLayoutFragment(for: CGPoint(x: 0, y: max(0, visible.minY - textView.textContainerOrigin.y)))
        layout.enumerateTextLayoutFragments(
            from: first?.rangeInElement.location ?? layout.documentRange.location, options: [.ensuresLayout, .ensuresExtraLineFragment]
        ) { fragment in
            let frame = fragment.layoutFragmentFrame
            let top = frame.minY + textView.textContainerOrigin.y
            if top > visible.maxY { return false }
            let offset = content.offset(from: content.documentRange.location, to: fragment.rangeInElement.location)
            let height = fragment.textLineFragments.first?.typographicBounds.height ?? frame.height
            let y = self.convert(CGPoint(x: 0, y: top), from: textView).y
            result.append((self.controller.lines.line(at: offset), y, height))
            // The empty line after a final line break belongs to the last fragment.
            if let extra = fragment.textLineFragments.last, fragment.textLineFragments.count > 1,
               extra.characterRange.length == 0 {
                result.append((self.controller.lines.count - 1, y + extra.typographicBounds.minY,
                               extra.typographicBounds.height))
            }
            return true
        }
        if result.isEmpty, controller.lines.length == 0 {
            let y = convert(textView.textContainerOrigin, from: textView).y
            result.append((0, y, font.boundingRectForFont.height))
        }
        return result
    }

    public override func draw(_ dirtyRect: NSRect) {
        NSColor.textBackgroundColor.setFill()
        dirtyRect.fill()
        drawHashMarksAndLabels(in: dirtyRect)
    }

    public override func drawHashMarksAndLabels(in rect: NSRect) {
        var marks: [Int: Diagnostic.Severity] = [:]
        for problem in controller.diagnostics {
            let line = controller.lines.line(at: problem.range.location)
            if marks[line] != .error { marks[line] = problem.severity }
        }
        for (line, y, height) in visibleLines() {
            if let mark = marks[line] {
                (mark == .error ? NSColor.systemRed : NSColor.systemOrange).setFill()
                NSBezierPath(ovalIn: NSRect(x: 4, y: y + height / 2 - 3, width: 6, height: 6)).fill()
            }
            drawText("\(line + 1)", rightEdge: ruleThickness - 22, y: y, height: height, color: .tertiaryLabelColor)
            if let fold = controller.state.fold(atLine: line) {
                let sign = controller.state.isCollapsed(fold) ? "+" : "−"
                drawText(sign, rightEdge: ruleThickness - 8, y: y, height: height, color: .secondaryLabelColor)
            }
        }
    }

    private func drawText(_ text: String, rightEdge: CGFloat, y: CGFloat, height: CGFloat, color: NSColor) {
        let string = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: color])
        let size = string.size()
        string.draw(at: CGPoint(x: rightEdge - size.width, y: y + (height - size.height) / 2))
    }

    public override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard point.x >= ruleThickness - 22,
              let hit = visibleLines().first(where: { point.y >= $0.y && point.y < $0.y + $0.height }) else { return }
        controller.toggle(line: hit.line)
    }
}
```

- [ ] **Step 4: Run the tests and see them pass**

Run: `swift test`
Expected: all tests pass.

- [ ] **Commit**

```bash
git add -A Package.swift Package.resolved Sources Tests
git commit -m "feat: color and collapse with Tree-sitter"
```

### Task 4: Language features in the app

Adds the file type menu, validity, Format, commands, the command palette and bundle switches.

**Files (create, or replace with the content shown):**
- `Tests/PlainviewAppTests/LanguageTests.swift`
- `Sources/PlainviewApp/BuiltInBundles.swift`
- `Sources/PlainviewApp/AppSettings.swift`
- `Sources/PlainviewApp/SettingsView.swift`
- `Sources/PlainviewApp/DraftStore.swift`
- `Sources/PlainviewApp/Document.swift`
- `Sources/PlainviewApp/DocumentController.swift`
- `Sources/PlainviewApp/StatusViews.swift`
- `Sources/PlainviewApp/DocumentWindowController.swift`
- `Sources/PlainviewApp/CommandPalette.swift`
- `Sources/PlainviewApp/MainMenu.swift`
- `Sources/PlainviewApp/Snapshot.swift`

- [ ] **Step 1: Write the failing tests**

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
Expected: the build fails because the new code does not exist yet.

- [ ] **Step 3: Implement**

`Sources/PlainviewApp/BuiltInBundles.swift`:

```swift
import JSONBundle
import PlainviewKit

extension BundleRegistry {
    /// Every bundle compiled into the app.
    public static let builtIn = BundleRegistry([JSONLanguage()])
}
```

`Sources/PlainviewApp/AppSettings.swift`:

```swift
import AppKit
import Observation

/// Preferences, stored in user defaults.
@MainActor @Observable
public final class AppSettings {
    public enum Appearance: String, CaseIterable, Identifiable {
        case system, light, dark
        public var id: Self { self }
        var title: String { rawValue.capitalized }
        var nsAppearance: NSAppearance? {
            switch self {
            case .system: nil
            case .light: NSAppearance(named: .aqua)
            case .dark: NSAppearance(named: .darkAqua)
            }
        }
    }

    public static let shared = AppSettings(defaults: .standard)

    /// Family name, or empty for the system monospaced font.
    public var fontName: String { didSet { defaults.set(fontName, forKey: "fontName") } }
    public var fontSize: Double { didSet { defaults.set(fontSize, forKey: "fontSize") } }
    public var tabWidth: Int { didSet { defaults.set(tabWidth, forKey: "tabWidth") } }
    public var wrapsLines: Bool { didSet { defaults.set(wrapsLines, forKey: "wrapsLines") } }
    public var appearance: Appearance { didSet { defaults.set(appearance.rawValue, forKey: "appearance") } }

    /// Bundles the user turned off, by id.
    public var disabledBundles: Set<String> {
        didSet { defaults.set(disabledBundles.sorted(), forKey: "disabledBundles") }
    }

    @ObservationIgnored private let defaults: UserDefaults

    public init(defaults: UserDefaults) {
        self.defaults = defaults
        defaults.register(defaults: ["fontSize": 13.0, "tabWidth": 4, "wrapsLines": true])
        fontName = defaults.string(forKey: "fontName") ?? ""
        fontSize = defaults.double(forKey: "fontSize")
        tabWidth = defaults.integer(forKey: "tabWidth")
        wrapsLines = defaults.bool(forKey: "wrapsLines")
        disabledBundles = Set(defaults.stringArray(forKey: "disabledBundles") ?? [])
        appearance = defaults.string(forKey: "appearance").flatMap(Appearance.init) ?? .system
    }

    public var font: NSFont {
        let system = NSFont.monospacedSystemFont(ofSize: fontSize, weight: .regular)
        guard !fontName.isEmpty else { return system }
        return NSFontManager.shared.font(withFamily: fontName, traits: [], weight: 5, size: fontSize) ?? system
    }

    func apply(to textView: NSTextView, in scrollView: NSScrollView) {
        let style = NSMutableParagraphStyle()
        style.tabStops = []
        style.defaultTabInterval = CGFloat(tabWidth) * (" " as NSString).size(withAttributes: [.font: font]).width
        textView.font = font
        textView.defaultParagraphStyle = style
        textView.typingAttributes = [.font: font, .foregroundColor: NSColor.textColor, .paragraphStyle: style]
        if let storage = textView.textStorage, storage.length > 0 {
            storage.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: storage.length))
        }

        scrollView.hasHorizontalScroller = !wrapsLines
        textView.isHorizontallyResizable = !wrapsLines
        textView.textContainer?.widthTracksTextView = wrapsLines
        textView.textContainer?.size = NSSize(
            width: wrapsLines ? scrollView.contentSize.width : CGFloat.greatestFiniteMagnitude,
            height: CGFloat.greatestFiniteMagnitude)
        if wrapsLines { textView.setFrameSize(NSSize(width: scrollView.contentSize.width, height: textView.frame.height)) }
    }
}
```

`Sources/PlainviewApp/SettingsView.swift`:

```swift
import AppKit
import PlainviewKit
import SwiftUI

struct SettingsView: View {
    @Bindable var settings: AppSettings

    private static let families: [String] = {
        let names = NSFontManager.shared.availableFontNames(with: .fixedPitchFontMask) ?? []
        return Set(names.compactMap { NSFont(name: $0, size: 12)?.familyName })
            .filter { !$0.hasPrefix(".") }.sorted()
    }()

    var body: some View {
        Form {
            Picker("Font", selection: $settings.fontName) {
                Text("System Monospaced").tag("")
                ForEach(Self.families, id: \.self) { Text($0).tag($0) }
            }
            Stepper("Size: \(Int(settings.fontSize))", value: $settings.fontSize, in: 9...36)
            Stepper("Tab width: \(settings.tabWidth)", value: $settings.tabWidth, in: 1...8)
            Toggle("Wrap lines", isOn: $settings.wrapsLines)
            Picker("Appearance", selection: $settings.appearance) {
                ForEach(AppSettings.Appearance.allCases) { Text($0.title).tag($0) }
            }
            Section("Language Bundles") {
                ForEach(BundleRegistry.builtIn.bundles.map(\.info)) { info in
                    Toggle(info.name, isOn: Binding(
                        get: { !settings.disabledBundles.contains(info.id) },
                        set: { isOn in
                            if isOn { settings.disabledBundles.remove(info.id) } else { settings.disabledBundles.insert(info.id) }
                        }))
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 420)
        .fixedSize()
    }
}

@MainActor
final class SettingsWindowController: NSWindowController {
    convenience init(settings: AppSettings) {
        let window = NSWindow(contentViewController: NSHostingController(rootView: SettingsView(settings: settings)))
        window.title = "Settings"
        window.styleMask = [.titled, .closable]
        window.tabbingMode = .disallowed
        window.isRestorable = false
        window.center()
        self.init(window: window)
    }
}
```

`Sources/PlainviewApp/DraftStore.swift`:

```swift
import Foundation

/// Files for documents the user has not saved anywhere yet.
public struct DraftStore: Sendable {
    public let directory: URL

    public init(directory: URL) {
        self.directory = directory.resolvingSymlinksInPath()
    }

    public static let standard = DraftStore(directory: URL.applicationSupportDirectory
        .appending(path: "Plainview/Drafts", directoryHint: .isDirectory))

    /// Creates an empty draft file.
    public func create() throws -> URL {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appending(path: "\(UUID().uuidString).txt")
        try Data().write(to: url, options: .withoutOverwriting)
        return url
    }

    /// Every draft, oldest first.
    public func all() -> [URL] {
        let keys: Set<URLResourceKey> = [.creationDateKey]
        let urls = (try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: Array(keys), options: .skipsHiddenFiles)) ?? []
        func created(_ url: URL) -> Date { (try? url.resourceValues(forKeys: keys).creationDate) ?? .distantPast }
        return urls.filter { $0.pathExtension == "txt" }
            .sorted { (created($0), $0.lastPathComponent) < (created($1), $1.lastPathComponent) }
    }

    public func contains(_ url: URL?) -> Bool {
        url?.resolvingSymlinksInPath().deletingLastPathComponent().path == directory.path
    }

    /// The name shown for a draft: its first line with any text.
    public static func name(for text: some StringProtocol) -> String {
        let line = text.split(whereSeparator: \.isNewline).lazy
            .map { $0.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty }
        return line.map { String($0.prefix(40)) } ?? "Untitled"
    }

    /// Reads only the start of the file.
    public func name(of url: URL) -> String {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return "Untitled" }
        defer { try? handle.close() }
        let data = (try? handle.read(upToCount: 4096)) ?? Data()
        return Self.name(for: String(decoding: data, as: UTF8.self))
    }

    // MARK: File types chosen for drafts

    private var typesURL: URL { directory.appending(path: "Types.plist") }

    /// The bundle id chosen for a draft, if any.
    public func type(of url: URL) -> String? { types()[url.lastPathComponent] }

    public func setType(_ id: String?, of url: URL) throws {
        var types = types().filter { FileManager.default.fileExists(atPath: directory.appending(path: $0.key).path) }
        types[url.lastPathComponent] = id
        try PropertyListEncoder().encode(types).write(to: typesURL, options: .atomic)
    }

    private func types() -> [String: String] {
        guard let data = try? Data(contentsOf: typesURL) else { return [:] }
        return (try? PropertyListDecoder().decode([String: String].self, from: data)) ?? [:]
    }

    /// Moves a draft to the Trash and returns its new location.
    public func trash(_ url: URL) throws -> URL? {
        var result: NSURL?
        try FileManager.default.trashItem(at: url, resultingItemURL: &result)
        return result as URL?
    }

    public func restore(_ trashed: URL) throws -> URL {
        let url = directory.appending(path: "\(UUID().uuidString).txt")
        try FileManager.default.moveItem(at: trashed, to: url)
        return url
    }
}
```

`Sources/PlainviewApp/Document.swift`:

```swift
import AppKit
import PlainviewKit

/// One open file or draft. Saves itself about a second after typing stops.
public final class Document: NSDocument {
    public enum Problem: Equatable {
        case saveFailed(String)
        case changedOnDisk
        /// Something to tell the user once, such as comments lost in a conversion.
        case notice(String)
    }

    static let saveDelay: Duration = .seconds(1)

    /// Text read from disk, or the text view's text once a window exists.
    public var text: String {
        get { textSource?() ?? loadedText }
        set { loadedText = newValue }
    }
    private var loadedText = ""
    var textSource: (() -> String)?
    public private(set) var format = TextFormat.standard
    public private(set) var problem: Problem? { didSet { onStateChange?() } }
    var onReload: (() -> Void)?
    var onStateChange: (() -> Void)?

    private var drafts: DraftStore { (NSDocumentController.shared as? DocumentController)?.drafts ?? .standard }
    private var pendingSave: Task<Void, Never>?

    // AppKit notices edits through the undo manager, which is late (the end of the event) and can miss
    // edits after a reload. Counting edits here means no edit is ever mistaken for saved.
    private var editCount = 0
    private var writtenEditCount = 0
    private var savedEditCount = 0

    public override var hasUnautosavedChanges: Bool { editCount != savedEditCount }
    public override var isDocumentEdited: Bool { hasUnautosavedChanges }

    /// Counts the edit at once, so quitting right away still saves it. Telling AppKit redraws the title bar,
    /// which must wait: laying out a text view in the middle of an edit crashes.
    private func markEdited() {
        editCount += 1
        DispatchQueue.main.async { [weak self] in
            guard let self, self.hasUnautosavedChanges else { return }
            self.updateChangeCount(.changeDone)
        }
    }

    public override class var autosavesInPlace: Bool { true }
    public override class func canConcurrentlyReadDocuments(ofType typeName: String) -> Bool { false }

    public var isPlainviewDraft: Bool { drafts.contains(fileURL) }

    public override var displayName: String! {
        get { isPlainviewDraft ? DraftStore.name(for: text.prefix(4096)) : super.displayName }
        set { super.displayName = newValue }
    }

    /// The text as last read from disk.
    var reloadedText: String { loadedText }

    public override func makeWindowControllers() {
        addWindowController(DocumentWindowController(document: self))
    }

    // MARK: File type

    /// Stands for plain text where a bundle id is expected.
    static let plainTextID = "plain"

    /// The type chosen in the status bar. Nil follows the file extension.
    private var chosenType: String?
    var onTypeChange: (() -> Void)?

    /// The bundle for this document, or nil for plain text.
    public var bundle: (any LanguageBundle)? {
        let registry = BundleRegistry.builtIn
        let found = if let chosenType { registry.bundle(id: chosenType) } else {
            registry.bundle(forExtension: fileURL?.pathExtension ?? "")
        }
        return found.flatMap { AppSettings.shared.disabledBundles.contains($0.info.id) ? nil : $0 }
    }

    /// Chooses a bundle by id. Drafts remember the choice.
    public func chooseType(_ id: String) {
        chosenType = id
        if isPlainviewDraft, let fileURL { try? drafts.setType(id, of: fileURL) }
        onTypeChange?()
    }

    public override var fileURL: URL? {
        didSet {
            guard fileURL != oldValue else { return }
            if let fileURL, isPlainviewDraft { chosenType = drafts.type(of: fileURL) }
            onTypeChange?()
        }
    }

    func show(notice: String) { problem = .notice(notice) }
    func dismissNotice() { if case .notice = problem { problem = nil } }

    // MARK: Reading and writing

    public override nonisolated func read(from data: Data, ofType typeName: String) throws {
        let (text, format) = try TextFile.decode(data)
        MainActor.assumeIsolated {
            self.loadedText = text
            self.format = format
            self.savedEditCount = self.editCount
            self.onReload?()
        }
    }

    public override func data(ofType typeName: String) throws -> Data {
        writtenEditCount = editCount
        return try TextFile.encode(text, as: format)
    }

    /// Called by the window after every change to the text, including undo.
    func textDidChange() {
        markEdited()
        pendingSave?.cancel()
        pendingSave = Task { [weak self] in
            try? await Task.sleep(for: Self.saveDelay)
            guard !Task.isCancelled else { return }
            self?.saveNow()
        }
    }

    /// Saves pending edits without showing any alert. Failures appear in `problem`.
    public func saveNow(completion: (() -> Void)? = nil) {
        pendingSave?.cancel()
        guard hasUnautosavedChanges, fileURL != nil else { completion?(); return }
        if problem == .changedOnDisk || hasChangedOnDisk {
            problem = .changedOnDisk
            completion?()
            return
        }
        autosave(withImplicitCancellability: false) { _ in completion?() }
    }

    public override func save(
        to url: URL, ofType typeName: String, for operation: NSDocument.SaveOperationType,
        completionHandler: @escaping ((any Error)?) -> Void
    ) {
        let draft = isPlainviewDraft ? fileURL : nil
        super.save(to: url, ofType: typeName, for: operation) { error in
            if let error {
                self.problem = .saveFailed(error.localizedDescription)
            } else {
                // A notice stays until it is dismissed.
                if case .notice = self.problem {} else { self.problem = nil }
                self.savedEditCount = self.writtenEditCount
                // The text now lives where the user chose, so the draft is no longer needed.
                if operation == .saveAsOperation, let draft, draft != url { try? FileManager.default.removeItem(at: draft) }
            }
            completionHandler(error)
        }
    }

    func retrySave() {
        markEdited()
        saveNow()
    }

    public func convertToUTF8() {
        format.encoding = .utf8
        format.byteOrderMark = []
        markEdited()
        problem = nil
        saveNow()
    }

    // MARK: Changes made by other programs

    private var diskDate: Date? {
        guard var url = fileURL else { return nil }
        url.removeAllCachedResourceValues()
        return try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
    }

    private var hasChangedOnDisk: Bool {
        guard let diskDate, let known = fileModificationDate else { return false }
        return diskDate != known
    }

    public override nonisolated func presentedItemDidChange() {
        DispatchQueue.main.async { self.checkDisk() }
    }

    func checkDisk() {
        guard hasChangedOnDisk, let url = fileURL else { return }
        if hasUnautosavedChanges {
            problem = .changedOnDisk
        } else {
            do { try revert(toContentsOf: url, ofType: fileType ?? "public.data") }
            catch { problem = .changedOnDisk }
        }
    }

    public func keepMine() {
        fileModificationDate = diskDate
        problem = nil
        markEdited()
        saveNow()
    }

    public func useDiskVersion() {
        guard let url = fileURL else { return }
        do {
            try revert(toContentsOf: url, ofType: fileType ?? "public.data")
            problem = nil
        } catch { problem = .saveFailed(error.localizedDescription) }
    }

    // MARK: Closing and drafts

    public override func close() {
        pendingSave?.cancel()
        let emptyDraft = isPlainviewDraft && text.isEmpty ? fileURL : nil
        super.close()
        if let emptyDraft { try? FileManager.default.removeItem(at: emptyDraft) }
    }

    @IBAction public override func save(_ sender: Any?) {
        if isPlainviewDraft { saveAs(sender) } else { saveNow() }
    }

    public override func prepareSavePanel(_ savePanel: NSSavePanel) -> Bool {
        savePanel.allowedContentTypes = []
        savePanel.allowsOtherFileTypes = true
        savePanel.isExtensionHidden = false
        if isPlainviewDraft {
            let name = displayName.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
            savePanel.nameFieldStringValue = name + ".txt"
            savePanel.directoryURL = .documentsDirectory
        }
        return true
    }
}
```

`Sources/PlainviewApp/DocumentController.swift`:

```swift
import AppKit

/// Opens any file as a `Document` and manages drafts.
public final class DocumentController: NSDocumentController {
    public let drafts: DraftStore
    private var lastDeleted: URL?

    public init(drafts: DraftStore) {
        self.drafts = drafts
        super.init()
        // Upper limit while someone types without pausing; `Document` saves after each pause.
        autosavingDelay = 5
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not supported") }

    public override var defaultType: String? { "public.data" }
    public override var documentClassNames: [String] { [NSStringFromClass(Document.self)] }
    public override func documentClass(forType typeName: String) -> AnyClass? { Document.self }
    public override func typeForContents(of url: URL) throws -> String { "public.data" }

    public override func noteNewRecentDocumentURL(_ url: URL) {
        if !drafts.contains(url) { super.noteNewRecentDocumentURL(url) }
    }

    /// Opens new text in its own draft, such as the result of a conversion.
    @discardableResult
    func openDraft(text: String, type: String, display: Bool = true) throws -> Document {
        let url = try drafts.create()
        try Data(text.utf8).write(to: url)
        try drafts.setType(type, of: url)
        return try openDraft(url, display: display)
    }

    // MARK: Drafts

    @discardableResult
    public func openDraft(_ url: URL, display: Bool = true) throws -> Document {
        if let open = document(for: url) as? Document {
            if display { open.showWindows() }
            return open
        }
        let document = try Document(contentsOf: url, ofType: "public.data")
        addDocument(document)
        if display {
            document.makeWindowControllers()
            document.showWindows()
        }
        return document
    }

    public override func newDocument(_ sender: Any?) {
        do { try openDraft(drafts.create()) } catch { presentError(error) }
    }

    /// Opens every draft, or a new one if there are none.
    public func openDraftsAtLaunch(display: Bool = true) {
        for url in drafts.all() where document(for: url) == nil && isEmpty(url) {
            try? FileManager.default.removeItem(at: url)
        }
        for url in drafts.all() { _ = try? openDraft(url, display: display) }
        if documents.isEmpty, let url = try? drafts.create() { _ = try? openDraft(url, display: display) }
    }

    private func isEmpty(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) == 0
    }

    public func delete(_ document: Document, completion: (() -> Void)? = nil) {
        guard document.isPlainviewDraft, let url = document.fileURL else { return }
        // Save first, so the Trash holds the latest text.
        document.saveNow { [self] in
            document.close()
            if FileManager.default.fileExists(atPath: url.path) {
                do { lastDeleted = try drafts.trash(url) } catch { presentError(error) }
            }
            completion?()
        }
    }

    public var canRestoreDraft: Bool { lastDeleted.map { FileManager.default.fileExists(atPath: $0.path) } ?? false }

    @discardableResult
    public func restoreDeletedDraft(display: Bool = true) throws -> Document? {
        guard let trashed = lastDeleted else { return nil }
        let document = try openDraft(drafts.restore(trashed), display: display)
        lastDeleted = nil
        return document
    }
}
```

`Sources/PlainviewApp/StatusViews.swift`:

```swift
import PlainviewKit
import SwiftUI

@MainActor @Observable
final class WindowStatus {
    /// Nil for large files, where counting lines would be slow.
    var position: (line: Int, column: Int)?
    var isLarge = false
    var encoding = ""
    var lineEnding = ""
    var problem: Document.Problem?
    var canConvertToUTF8 = false
    var typeID = Document.plainTextID
    /// Nil when the type has no validator or the text has not been checked yet.
    var diagnostics: [Diagnostic]?

    var validity: String? {
        guard let diagnostics else { return nil }
        guard let first = diagnostics.first(where: { $0.severity == .error }) ?? diagnostics.first else { return "Valid" }
        return diagnostics.count == 1 ? first.message : "\(diagnostics.count) problems. \(first.message)"
    }
}

struct StatusBar: View {
    let status: WindowStatus
    let chooseType: (String) -> Void
    let showFirstProblem: () -> Void

    var body: some View {
        HStack(spacing: 14) {
            if let validity = status.validity {
                let isValid = status.diagnostics?.isEmpty == true
                let hasError = status.diagnostics?.contains { $0.severity == .error } == true
                Button(action: showFirstProblem) {
                    Label(validity, systemImage: isValid ? "checkmark.circle" : hasError ? "xmark.octagon.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(isValid ? AnyShapeStyle(.secondary) : hasError ? AnyShapeStyle(.red) : AnyShapeStyle(.orange))
                        .lineLimit(1)
                }
                .buttonStyle(.plain)
                .disabled(isValid)
                .help(isValid ? "No problems found" : "Go to the first problem")
            }
            if let position = status.position { Text("Line \(position.line), Column \(position.column)") }
            if status.isLarge {
                Text("Large file: simplified view")
                    .help("Files over 5 MB open without line numbers or language features, so typing stays fast.")
            }
            Spacer()
            if status.isLarge {
                Text("Plain Text")
            } else {
                Picker("File type", selection: Binding(get: { status.typeID }, set: chooseType)) {
                    Text("Plain Text").tag(Document.plainTextID)
                    ForEach(BundleRegistry.builtIn.bundles.map(\.info)) { Text($0.name).tag($0.id) }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .buttonStyle(.borderless)
                .controlSize(.small)
                .fixedSize()
            }
            Text(status.encoding)
            Text(status.lineEnding)
        }
        .font(.caption)
        .monospacedDigit()
        .foregroundStyle(.secondary)
        .padding(.horizontal, 10)
        .frame(maxWidth: .infinity, minHeight: 24, maxHeight: 24)
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
    }
}

/// Stays visible until the problem is solved.
struct ProblemBanner: View {
    let status: WindowStatus
    let document: Document

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.yellow)
            switch status.problem {
            case .saveFailed(let message):
                Text("Not saved. \(message)")
                Spacer()
                if status.canConvertToUTF8 { Button("Save as UTF-8") { document.convertToUTF8() } }
                Button("Try Again") { document.retrySave() }
            case .changedOnDisk:
                Text("Another program changed this file.")
                Spacer()
                Button("Use Their Version") { document.useDiskVersion() }
                Button("Keep Mine") { document.keepMine() }
            case .notice(let message):
                Text(message)
                Spacer()
                Button("OK") { document.dismissNotice() }
            case nil:
                EmptyView()
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity)
        .background(.yellow.opacity(0.15))
        .overlay(alignment: .bottom) { Divider() }
    }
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
        guard let editor = surface as? EditorView else { return }
        editor.controller.grammar = bundle?.grammar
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
```

`Sources/PlainviewApp/CommandPalette.swift`:

```swift
import AppKit
import SwiftUI

/// One entry in the command palette, taken from the menu bar.
struct PaletteEntry: Identifiable {
    let id: Int
    let title: String
    let shortcut: String
    let item: NSMenuItem?

    /// Every enabled command in the menus, such as "File: Open…".
    @MainActor
    static func all(in menu: NSMenu) -> [PaletteEntry] {
        var entries: [PaletteEntry] = []
        func visit(_ menu: NSMenu, _ path: [String]) {
            menu.delegate?.menuNeedsUpdate?(menu)
            menu.update()
            for item in menu.items where !item.isHidden && !item.isSeparatorItem {
                if let submenu = item.submenu {
                    visit(submenu, path + [submenu.title])
                } else if item.isEnabled, item.action != nil {
                    let title = (path + [item.title]).joined(separator: ": ")
                    entries.append(PaletteEntry(id: entries.count, title: title, shortcut: shortcut(of: item), item: item))
                }
            }
        }
        visit(menu, [])
        return entries
    }

    /// Entries containing every word of the query, in menu order.
    static func matching(_ query: String, in entries: [PaletteEntry]) -> [PaletteEntry] {
        let words = query.split(separator: " ")
        return entries.filter { entry in words.allSatisfy { entry.title.localizedCaseInsensitiveContains($0) } }
    }

    @MainActor
    private static func shortcut(of item: NSMenuItem) -> String {
        guard !item.keyEquivalent.isEmpty else { return "" }
        let mask = item.keyEquivalentModifierMask
        let shifted = mask.contains(.shift) || item.keyEquivalent != item.keyEquivalent.lowercased()
        let key = item.keyEquivalent == "\u{8}" ? "⌫" : item.keyEquivalent.uppercased()
        return (mask.contains(.control) ? "⌃" : "") + (mask.contains(.option) ? "⌥" : "")
            + (shifted ? "⇧" : "") + (mask.contains(.command) ? "⌘" : "") + key
    }
}

private struct PaletteView: View {
    let entries: [PaletteEntry]
    let choose: (PaletteEntry?) -> Void
    @State private var query = ""
    @State private var selected = 0
    @FocusState private var isFocused: Bool

    var body: some View {
        let matches = PaletteEntry.matching(query, in: entries)
        VStack(spacing: 0) {
            TextField("Search commands", text: $query)
                .textFieldStyle(.plain)
                .font(.title3)
                .padding(12)
                .focused($isFocused)
                .onSubmit { choose(matches.indices.contains(selected) ? matches[selected] : nil) }
                .onKeyPress(.downArrow) { selected = min(selected + 1, max(0, matches.count - 1)); return .handled }
                .onKeyPress(.upArrow) { selected = max(selected - 1, 0); return .handled }
                .onKeyPress(.escape) { choose(nil); return .handled }
                .onChange(of: query) { selected = 0 }
            Divider()
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(matches.enumerated()), id: \.element.id) { index, entry in
                            HStack {
                                Text(entry.title)
                                Spacer()
                                Text(entry.shortcut).foregroundStyle(.secondary)
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(index == selected ? Color.accentColor.opacity(0.25) : .clear)
                            .contentShape(Rectangle())
                            .onTapGesture { choose(entry) }
                            .id(index)
                        }
                    }
                }
                .onChange(of: selected) { proxy.scrollTo(selected) }
            }
            if matches.isEmpty { Text("No matching commands").foregroundStyle(.secondary).padding() }
        }
        .frame(width: 520, height: 340)
        .onAppear { isFocused = true }
    }
}

private final class PalettePanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

/// Shows the command palette over the current window.
@MainActor
final class CommandPalette: NSObject, NSWindowDelegate {
    private var panel: NSPanel?

    func show() {
        guard panel == nil, let menu = NSApp.mainMenu else { return }
        let view = PaletteView(entries: PaletteEntry.all(in: menu)) { [weak self] entry in
            self?.close()
            // After the document window is key again, so the command reaches it.
            DispatchQueue.main.async {
                if let item = entry?.item, let action = item.action { NSApp.sendAction(action, to: item.target, from: item) }
            }
        }
        let panel = PalettePanel(contentRect: NSRect(x: 0, y: 0, width: 520, height: 340),
                                 styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isReleasedWhenClosed = false
        panel.level = .floating
        panel.contentView = NSHostingView(rootView: view)
        panel.delegate = self
        if let frame = NSApp.mainWindow?.frame {
            panel.setFrameOrigin(NSPoint(x: frame.midX - 260, y: frame.maxY - 440))
        } else {
            panel.center()
        }
        self.panel = panel
        panel.makeKeyAndOrderFront(nil)
    }

    private func close() {
        let closing = panel
        panel = nil
        closing?.close()
    }

    func windowDidResignKey(_ notification: Notification) { close() }
}
```

`Sources/PlainviewApp/MainMenu.swift`:

```swift
import AppKit
import PlainviewKit

/// Builds the menu bar. The Drafts and Open Recent menus are filled when opened.
@MainActor
final class MainMenu: NSObject, NSMenuDelegate, NSMenuItemValidation {
    let menu = NSMenu()
    let windowMenu = NSMenu(title: "Window")
    let servicesMenu = NSMenu(title: "Services")
    let draftsMenu = NSMenu(title: "Drafts")
    let recentMenu = NSMenu(title: "Open Recent")
    /// Named after the current file type. Holds Format and the bundle's commands.
    let languageMenu = NSMenu(title: "Plain Text")
    private let languageItem = NSMenuItem()
    private let palette = CommandPalette()
    private let controller: DocumentController

    init(controller: DocumentController) {
        self.controller = controller
        super.init()
        draftsMenu.delegate = self
        recentMenu.delegate = self
        add(appMenu()); add(fileMenu()); add(editMenu()); add(viewMenu())
        languageItem.submenu = languageMenu
        menu.addItem(languageItem)
        add(windowMenu)
        languageMenu.delegate = self
        updateLanguageMenu()
        let center = NotificationCenter.default
        for name in [NSWindow.didBecomeMainNotification, NSWindow.willCloseNotification, DocumentWindowController.typeDidChange] {
            center.addObserver(self, selector: #selector(documentChanged), name: name, object: nil)
        }

        item(windowMenu, "Minimize", #selector(NSWindow.performMiniaturize(_:)), "m")
        item(windowMenu, "Zoom", #selector(NSWindow.performZoom(_:)))
        windowMenu.addItem(.separator())
        item(windowMenu, "Bring All to Front", #selector(NSApplication.arrangeInFront(_:)))
    }

    private func add(_ submenu: NSMenu) { self.submenu(menu, submenu) }

    private func submenu(_ parent: NSMenu, _ child: NSMenu) {
        let item = parent.addItem(withTitle: child.title, action: nil, keyEquivalent: "")
        item.submenu = child
    }

    @discardableResult
    private func item(_ menu: NSMenu, _ title: String, _ action: Selector, _ key: String = "",
                      _ modifiers: NSEvent.ModifierFlags = .command, target: AnyObject? = nil, tag: Int = 0) -> NSMenuItem {
        let item = menu.addItem(withTitle: title, action: action, keyEquivalent: key)
        item.keyEquivalentModifierMask = modifiers
        item.target = target
        item.tag = tag
        return item
    }

    private func appMenu() -> NSMenu {
        let menu = NSMenu(title: "Plainview")
        item(menu, "About Plainview", #selector(NSApplication.orderFrontStandardAboutPanel(_:)))
        menu.addItem(.separator())
        item(menu, "Settings…", #selector(AppDelegate.showSettings(_:)), ",")
        menu.addItem(.separator())
        submenu(menu, servicesMenu)
        menu.addItem(.separator())
        item(menu, "Hide Plainview", #selector(NSApplication.hide(_:)), "h")
        item(menu, "Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option])
        item(menu, "Show All", #selector(NSApplication.unhideAllApplications(_:)))
        menu.addItem(.separator())
        item(menu, "Quit Plainview", #selector(NSApplication.terminate(_:)), "q")
        return menu
    }

    private func fileMenu() -> NSMenu {
        let menu = NSMenu(title: "File")
        item(menu, "New", #selector(NSDocumentController.newDocument(_:)), "n")
        item(menu, "Open…", #selector(NSDocumentController.openDocument(_:)), "o")
        submenu(menu, recentMenu)
        submenu(menu, draftsMenu)
        menu.addItem(.separator())
        item(menu, "Close", #selector(NSWindow.performClose(_:)), "w")
        item(menu, "Save…", #selector(NSDocument.save(_:)), "s")
        item(menu, "Save As…", #selector(NSDocument.saveAs(_:)), "S")
        item(menu, "Rename…", #selector(NSDocument.rename(_:)))
        item(menu, "Move To…", #selector(NSDocument.move(_:)))
        let revert = NSMenu(title: "Revert To")
        item(revert, "Last Opened or Saved", #selector(NSDocument.revertToSaved(_:)))
        item(revert, "Browse All Versions…", #selector(NSDocument.browseVersions(_:)))
        submenu(menu, revert)
        menu.addItem(.separator())
        item(menu, "Delete Draft", #selector(deleteDraft(_:)), "\u{8}", [.command, .option], target: self)
        item(menu, "Restore Deleted Draft", #selector(restoreDraft(_:)), target: self)
        return menu
    }

    private func editMenu() -> NSMenu {
        let menu = NSMenu(title: "Edit")
        item(menu, "Undo", Selector(("undo:")), "z")
        item(menu, "Redo", Selector(("redo:")), "Z")
        menu.addItem(.separator())
        item(menu, "Cut", #selector(NSText.cut(_:)), "x")
        item(menu, "Copy", #selector(NSText.copy(_:)), "c")
        item(menu, "Paste", #selector(NSText.paste(_:)), "v")
        item(menu, "Select All", #selector(NSText.selectAll(_:)), "a")
        menu.addItem(.separator())
        let find = NSMenu(title: "Find")
        let action = #selector(NSTextView.performTextFinderAction(_:))
        item(find, "Find…", action, "f", tag: NSTextFinder.Action.showFindInterface.rawValue)
        item(find, "Find and Replace…", action, "f", [.command, .option], tag: NSTextFinder.Action.showReplaceInterface.rawValue)
        item(find, "Find Next", action, "g", tag: NSTextFinder.Action.nextMatch.rawValue)
        item(find, "Find Previous", action, "G", tag: NSTextFinder.Action.previousMatch.rawValue)
        item(find, "Use Selection for Find", action, "e", tag: NSTextFinder.Action.setSearchString.rawValue)
        submenu(menu, find)
        return menu
    }

    private func viewMenu() -> NSMenu {
        let menu = NSMenu(title: "View")
        item(menu, "Command Palette…", #selector(showPalette(_:)), "P", target: self)
        return menu
    }

    // MARK: Language menu

    private var currentWindow: DocumentWindowController? {
        (NSApp.mainWindow ?? NSApp.keyWindow)?.windowController as? DocumentWindowController
    }

    @objc private func documentChanged() {
        // After a closing window has gone.
        DispatchQueue.main.async { [weak self] in self?.updateLanguageMenu() }
    }

    func updateLanguageMenu(for window: DocumentWindowController? = nil) {
        let bundle = (window ?? currentWindow)?.bundle
        languageMenu.title = bundle?.info.name ?? "Plain Text"
        languageItem.title = languageMenu.title
        languageMenu.removeAllItems()
        item(languageMenu, "Format", #selector(format(_:)), "F", target: self)
        guard let commands = bundle?.commands, !commands.isEmpty else { return }
        languageMenu.addItem(.separator())
        for command in commands {
            item(languageMenu, command.title, #selector(runCommand(_:)), target: self).representedObject = command.id
        }
    }

    @objc private func format(_ sender: Any?) {
        guard let window = currentWindow else { return }
        Task { await window.format() }
    }

    @objc private func runCommand(_ item: NSMenuItem) {
        guard let window = currentWindow, let id = item.representedObject as? String,
              let command = window.bundle?.commands.first(where: { $0.id == id }) else { return }
        Task { await window.run(command) }
    }

    @objc private func showPalette(_ sender: Any?) { palette.show() }

    // MARK: Menus filled on demand

    func menuNeedsUpdate(_ menu: NSMenu) {
        if menu === languageMenu {
            updateLanguageMenu()
            return
        }
        menu.removeAllItems()
        let urls = menu === draftsMenu ? controller.drafts.all() : controller.recentDocumentURLs
        for url in urls {
            let open = controller.document(for: url) as? Document
            let title = menu === draftsMenu ? open?.displayName ?? controller.drafts.name(of: url) : url.lastPathComponent
            let item = item(menu, title, menu === draftsMenu ? #selector(openDraft(_:)) : #selector(openRecent(_:)), target: self)
            item.representedObject = url
            if menu === draftsMenu { item.state = open == nil ? .off : .on } else { item.toolTip = url.path }
        }
        if urls.isEmpty {
            menu.addItem(withTitle: menu === draftsMenu ? "No Drafts" : "No Recent Files", action: nil, keyEquivalent: "")
        } else if menu === recentMenu {
            menu.addItem(.separator())
            item(menu, "Clear Menu", #selector(NSDocumentController.clearRecentDocuments(_:)))
        }
    }

    private var currentDraft: Document? {
        guard let document = controller.currentDocument as? Document, document.isPlainviewDraft else { return nil }
        return document
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(deleteDraft(_:)): currentDraft != nil
        case #selector(format(_:)): currentWindow?.bundle?.formatter != nil
        case #selector(restoreDraft(_:)): controller.canRestoreDraft
        default: true
        }
    }

    @objc private func openDraft(_ item: NSMenuItem) {
        guard let url = item.representedObject as? URL else { return }
        do { try controller.openDraft(url) } catch { controller.presentError(error) }
    }

    @objc private func openRecent(_ item: NSMenuItem) {
        guard let url = item.representedObject as? URL else { return }
        controller.openDocument(withContentsOf: url, display: true) { [controller] _, _, error in
            if let error { controller.presentError(error) }
        }
    }

    @objc private func deleteDraft(_ sender: Any?) {
        if let draft = currentDraft { controller.delete(draft) }
    }

    @objc private func restoreDraft(_ sender: Any?) {
        do { try controller.restoreDeletedDraft() } catch { controller.presentError(error) }
    }
}
```

`Sources/PlainviewApp/Snapshot.swift`:

```swift
import AppKit

/// Writes a picture of a window that is never shown. Used to check the interface from the command line.
@MainActor
public func writeSnapshot(of file: URL, to output: URL, dark: Bool) throws {
    _ = DocumentController(drafts: DraftStore(directory: .temporaryDirectory.appending(path: "plainview-snapshot")))
    let document = try Document(contentsOf: file, ofType: "public.data")
    document.makeWindowControllers()
    guard let controller = document.windowControllers.first as? DocumentWindowController,
          let window = controller.window, let view = window.contentView else { return }
    // Let validation finish, for at most five seconds.
    let deadline = Date(timeIntervalSinceNow: 5)
    while controller.bundle?.validator != nil, controller.status.diagnostics == nil, Date() < deadline {
        RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.01))
    }
    RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.01))
    window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
    window.layoutIfNeeded()
    guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
    view.cacheDisplay(in: view.bounds, to: bitmap)
    try bitmap.representation(using: .png, properties: [:])?.write(to: output)
}
```

- [ ] **Step 4: Run the tests and see them pass**

Run: `swift test`
Expected: all tests pass.

- [ ] **Commit**

```bash
git add -A Package.swift Package.resolved Sources Tests
git commit -m "feat: add language features to the app"
```

### Task 5: Check the app

**Files:**
- Create: `docs/superpowers/results/json-bundle.md`

- [ ] **Step 1: Build and take pictures**

```bash
scripts/build-app.sh
printf '{\n  "a": [1, true],\n  "a": "x\\n"\n}\n' > build/sample.json
build/Plainview.app/Contents/MacOS/Plainview --snapshot build/sample.json build/json-light.png
build/Plainview.app/Contents/MacOS/Plainview --snapshot build/sample.json build/json-dark.png --dark
```

Expected: colored tokens, and an orange dot and underline on the second `"a"`.

- [ ] **Step 2: Repeat the data safety checks**

Type and quit at once, undo and quit at once, force quit after autosave, close a tab at once, and change an open file from outside. Nothing may be lost or overwritten. Earlier versions failed these while every unit test passed.

- [ ] **Step 3: Try it by hand**

Run: `build/Plainview.app/Contents/MacOS/Plainview -DraftsFolder "$PWD/build/drafts" `

1. Open a JSON file. Colors appear, and − and + collapse sections.
2. Shift-Cmd-F formats, and one Undo restores the text.
3. Delete a comma. The error appears in the status bar, and clicking it goes there.
4. Minify, Sort Keys and Convert to YAML work from the JSON menu.
5. Shift-Cmd-P opens the palette. Type, use the arrow keys, and press Return to run a command. Escape closes it.
6. Choose JSON for a draft in the status bar. It is still JSON at the next launch.
7. Turn JSON off in Settings. Open JSON files become plain text.
8. Find expands a collapsed match.

- [ ] **Step 4: Record the results and show the user**

```bash
git add docs
git commit -m "docs: record JSON bundle results"
```

Get the user's decision before merging into `main` locally. Do not push; the project is local only.
