# Plain Text Editor Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A usable Plainview app for plain text, with tabs, automatic saving, drafts, settings and safe handling of any text file.

**Architecture:** `PlainviewKit` converts between bytes and text. `PlainviewEditor` supplies two editing areas: TextKit 2, and TextKit 1 for files over 5 MB. `PlainviewApp` builds on `NSDocument`, so macOS provides file coordination, versions, tabs and termination. The `Plainview` executable only starts the app.

**Tech Stack:** Swift 6.4, Swift Package Manager, AppKit, SwiftUI for the status bar, banner and settings, Swift Testing, macOS 26 or later. No third-party packages.

**Spec:** `docs/superpowers/specs/2026-12-19-plainview-design.md`

---

## Background

- This is plan 2 of 5. The command palette, file type choice, validity status, highlighting and formatting belong to plan 3, because they need bundles.
- A draft is an ordinary document whose file is in `~/Library/Application Support/Plainview/Drafts/`. Because it always has a file, macOS never asks to save it.
- `Document` saves one second after the last edit. `autosavingDelay` is an upper limit of about five seconds for someone who types without pausing.
- AppKit marks a document as changed when the current event ends, not inside `insertText`. Tests wait for that mark.
- `NSDocument` already has an `isDraft` property with another meaning. Ours is `isPlainviewDraft`.
- Never read `textView.layoutManager` on a TextKit 2 view. It silently switches the view to TextKit 1.
- Tests use temporary folders. To run the app by hand without touching real drafts, pass `-DraftsFolder <path>`.

Create a branch before Task 1:

```bash
cd /Users/srife/Projects/Plainview
git switch -c plain-text-editor
```

---

### Task 1: Read and write text files exactly

A file is refused unless encoding its decoded text gives back the same bytes. That check is what makes constant saving safe.

**Files (create, or replace with the content shown):**
- `Tests/PlainviewKitTests/TextFileTests.swift`
- `Sources/PlainviewKit/TextFile.swift`

- [ ] **Step 1: Write the failing tests**

`Tests/PlainviewKitTests/TextFileTests.swift`:

```swift
import Foundation
import Testing
import PlainviewKit

private let utf16LE = Data([0xFF, 0xFE]) + "a\r\né".data(using: .utf16LittleEndian)!

@Test(arguments: [
    Data(), Data("a\nb".utf8), Data("a\r\nb\r\n".utf8), Data("a\rb".utf8), Data("a\r\nb\nc\r".utf8),
    Data([0xEF, 0xBB, 0xBF]) + Data("é😀".utf8), utf16LE, Data([0x63, 0x61, 0x66, 0xE9]),
    Data("e\u{301} \u{FEFF} \u{2028}".utf8),
])
func everyFormatRoundTripsExactly(data: Data) throws {
    let (text, format) = try TextFile.decode(data)
    #expect(try TextFile.encode(text, as: format) == data)
}

@Test func detectsFormat() throws {
    #expect(try TextFile.decode(Data("a\r\nb".utf8)).text == "a\nb")
    #expect(try TextFile.decode(Data("a\r\nb".utf8)).format.lineEnding == .crlf)
    #expect(try TextFile.decode(Data("a\r\nb\n".utf8)).format.lineEnding == .mixed)
    #expect(try TextFile.decode(utf16LE).format.encodingName == "UTF-16 LE")
    #expect(try TextFile.decode(Data([0x63, 0xE9])).text == "cé")
}

@Test(arguments: [Data([0x00, 0x01, 0x02]), Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]), Data([0x81, 0xFF])])
func refusesBinary(data: Data) {
    #expect(throws: TextFile.Failure.notText) { try TextFile.decode(data) }
}

@Test func refusesCharactersTheEncodingCannotStore() throws {
    let format = try TextFile.decode(Data([0x63, 0xE9])).format
    #expect(throws: TextFile.Failure.cannotEncode("Windows Latin 1")) { try TextFile.encode("😀", as: format) }
}
```

- [ ] **Step 2: Run the tests and see them fail**

Run: `swift test`
Expected: the build fails because the new code does not exist yet.

- [ ] **Step 3: Implement**

`Sources/PlainviewKit/TextFile.swift`:

```swift
import Foundation

/// How a text file is stored on disk, so it can be written back the same way.
public struct TextFormat: Sendable, Equatable {
    public enum LineEnding: String, Sendable { case lf = "LF", crlf = "CRLF", cr = "CR", mixed = "Mixed" }

    public var encoding: String.Encoding
    public var byteOrderMark: [UInt8]
    public var lineEnding: LineEnding

    public static let standard = TextFormat(encoding: .utf8, byteOrderMark: [], lineEnding: .lf)

    public var encodingName: String {
        switch encoding {
        case .utf8: byteOrderMark.isEmpty ? "UTF-8" : "UTF-8 with BOM"
        case .utf16LittleEndian: "UTF-16 LE"
        case .utf16BigEndian: "UTF-16 BE"
        default: "Windows Latin 1"
        }
    }
}

/// Converts between file bytes and editor text.
public enum TextFile {
    public enum Failure: LocalizedError, Equatable {
        case notText
        case cannotEncode(String)

        public var errorDescription: String? {
            switch self {
            case .notText: "This file isn't readable text."
            case .cannotEncode(let name): "The text contains characters that \(name) can't store."
            }
        }
    }

    /// Text with one consistent line ending comes back with `\n`. Mixed endings are left alone.
    /// Refuses any file that could not be written back byte for byte.
    public static func decode(_ data: Data) throws -> (text: String, format: TextFormat) {
        var format = TextFormat.standard
        let marks: [([UInt8], String.Encoding)] = [
            ([0xEF, 0xBB, 0xBF], .utf8), ([0xFF, 0xFE], .utf16LittleEndian), ([0xFE, 0xFF], .utf16BigEndian),
        ]
        if let (mark, encoding) = marks.first(where: { data.starts(with: $0.0) }) {
            format.byteOrderMark = mark
            format.encoding = encoding
        }
        let body = data.dropFirst(format.byteOrderMark.count)

        var raw = String(data: body, encoding: format.encoding)
        if raw == nil, format.byteOrderMark.isEmpty {
            format.encoding = .windowsCP1252
            raw = String(data: body, encoding: .windowsCP1252)
        }
        guard let raw, !raw.unicodeScalars.contains(where: isBinary) else { throw Failure.notText }

        format.lineEnding = lineEnding(of: raw)
        let text = switch format.lineEnding {
        case .crlf: raw.replacingOccurrences(of: "\r\n", with: "\n", options: .literal)
        case .cr: raw.replacingOccurrences(of: "\r", with: "\n", options: .literal)
        case .lf, .mixed: raw
        }
        guard try encode(text, as: format) == data else { throw Failure.notText }
        return (text, format)
    }

    public static func encode(_ text: String, as format: TextFormat) throws -> Data {
        let stored = switch format.lineEnding {
        case .crlf: text.replacingOccurrences(of: "\n", with: "\r\n", options: .literal)
        case .cr: text.replacingOccurrences(of: "\n", with: "\r", options: .literal)
        case .lf, .mixed: text
        }
        guard let body = stored.data(using: format.encoding, allowLossyConversion: false) else {
            throw Failure.cannotEncode(format.encodingName)
        }
        return Data(format.byteOrderMark) + body
    }

    /// Control characters that do not appear in text files. Tab, line breaks, form feed and escape are allowed.
    private static func isBinary(_ scalar: Unicode.Scalar) -> Bool {
        scalar.value < 0x20 && ![0x09, 0x0A, 0x0B, 0x0C, 0x0D, 0x1B].contains(scalar.value)
    }

    private static func lineEnding(of text: String) -> TextFormat.LineEnding {
        var lf = 0, crlf = 0, cr = 0
        var previousWasCR = false
        for unit in text.utf16 {
            if unit == 0x0A {
                if previousWasCR { crlf += 1; cr -= 1 } else { lf += 1 }
            } else if unit == 0x0D { cr += 1 }
            previousWasCR = unit == 0x0D
        }
        switch (lf > 0, crlf > 0, cr > 0) {
        case (_, false, false): return .lf
        case (false, true, false): return .crlf
        case (false, false, true): return .cr
        default: return .mixed
        }
    }
}
```

- [ ] **Step 4: Run the tests and see them pass**

Run: `swift test`
Expected: all tests pass.

- [ ] **Commit**

```bash
git add -A Package.swift Sources Tests scripts .gitignore
git commit -m "feat: read and write text files exactly"
```

### Task 2: Update line numbers incrementally

Rescanning the whole text on every keystroke is too slow for large files. The random test compares each update with a fresh scan.

**Files (create, or replace with the content shown):**
- `Tests/PlainviewKitTests/LineIndexTests.swift`
- `Sources/PlainviewKit/LineIndex.swift`

- [ ] **Step 1: Write the failing tests**

`Tests/PlainviewKitTests/LineIndexTests.swift`:

```swift
import Foundation
import Testing
import PlainviewKit

@Test func lineIndexHandlesEveryLineEnding() {
    #expect(LineIndex("").starts == [0])
    #expect(LineIndex("a\nb").starts == [0, 2])
    #expect(LineIndex("a\r\nb").starts == [0, 3])
    #expect(LineIndex("a\rb\n").starts == [0, 2, 4])
}

@Test func lineIndexFindsLinesAndRanges() {
    let index = LineIndex("ab\ncd\n")
    #expect(index.line(at: 0) == 0)
    #expect(index.line(at: 2) == 0)
    #expect(index.line(at: 3) == 1)
    #expect(index.line(at: 6) == 2)
    #expect(index.range(ofLine: 1) == NSRange(location: 3, length: 3))
    #expect(index.range(ofLine: 2) == NSRange(location: 6, length: 0))
}

@Test func lineIndexCountsUTF16() {
    #expect(LineIndex("😀\nx").starts == [0, 3])
}

@Test func incrementalUpdatesMatchAFreshIndex() {
    var random = SystemRandomNumberGenerator()
    let pieces = ["a", "\n", "\r", "\r\n", "\u{2028}", "xyz", ""]
    func sample(_ count: Int) -> String { (0..<count).map { _ in pieces.randomElement(using: &random)! }.joined() }
    for _ in 0..<3000 {
        let text = NSMutableString(string: sample(8))
        var index = LineIndex(text as String)
        for _ in 0..<4 {
            let start = Int.random(in: 0...text.length, using: &random)
            let removed = Int.random(in: 0...(text.length - start), using: &random)
            let inserted = sample(Int.random(in: 0...3, using: &random))
            text.replaceCharacters(in: NSRange(location: start, length: removed), with: inserted)
            let count = (inserted as NSString).length
            index.update(text: text, editedRange: NSRange(location: start, length: count), delta: count - removed)
            #expect(index == LineIndex(text as String))
        }
    }
}
```

- [ ] **Step 2: Run the tests and see them fail**

Run: `swift test`
Expected: the build fails because the new code does not exist yet.

- [ ] **Step 3: Implement**

`Sources/PlainviewKit/LineIndex.swift`:

```swift
import Foundation

/// Maps UTF-16 offsets to zero-based line numbers. Line ranges include the line ending.
public struct LineIndex: Sendable, Equatable {
    public private(set) var starts: [Int]
    public private(set) var length: Int

    public init(_ text: String) {
        var starts = [0]
        var offset = 0
        var previousWasCR = false
        for unit in text.utf16 {
            offset += 1
            if unit == 0x0A {
                if previousWasCR { starts[starts.count - 1] = offset } else { starts.append(offset) }
            } else if unit == 0x0D || unit == 0x2028 || unit == 0x2029 || unit == 0x85 {
                starts.append(offset)
            }
            previousWasCR = unit == 0x0D
        }
        self.starts = starts
        self.length = offset
    }

    /// Updates the index after an edit, looking only at the edited characters.
    /// `editedRange` is in `text`, the new text; `delta` is the change in length.
    public mutating func update(text: NSString, editedRange: NSRange, delta: Int) {
        let start = editedRange.location
        let end = NSMaxRange(editedRange)
        let oldEnd = end - delta
        // A line start depends on the characters on both sides of it, so both edges are checked again.
        let firstStale = max(1, firstIndex(atOrAfter: max(1, start)))
        let firstKept = max(firstStale, firstIndex(atOrAfter: oldEnd + 1))
        var fresh: [Int] = []
        if end >= max(1, start) {
            for offset in max(1, start)...end where offset <= text.length {
                switch text.character(at: offset - 1) {
                case 0x0A, 0x2028, 0x2029, 0x85: fresh.append(offset)
                case 0x0D where offset == text.length || text.character(at: offset) != 0x0A: fresh.append(offset)
                default: break
                }
            }
        }
        if delta != 0 {
            for index in firstKept..<starts.count { starts[index] += delta }
        }
        starts.replaceSubrange(firstStale..<firstKept, with: fresh)
        length = text.length
    }

    private func firstIndex(atOrAfter offset: Int) -> Int {
        var low = 0
        var high = starts.count
        while low < high {
            let middle = (low + high) / 2
            if starts[middle] < offset { low = middle + 1 } else { high = middle }
        }
        return low
    }

    public var count: Int { starts.count }

    public func line(at offset: Int) -> Int {
        var low = 0
        var high = starts.count
        while high - low > 1 {
            let middle = (low + high) / 2
            if starts[middle] <= offset { low = middle } else { high = middle }
        }
        return low
    }

    public func range(ofLine line: Int) -> NSRange {
        let end = line + 1 < starts.count ? starts[line + 1] : length
        return NSRange(location: starts[line], length: end - starts[line])
    }
}
```

- [ ] **Step 4: Run the tests and see them pass**

Run: `swift test`
Expected: all tests pass.

- [ ] **Commit**

```bash
git add -A Package.swift Sources Tests scripts .gitignore
git commit -m "feat: update the line index incrementally"
```

### Task 3: Plain and large-file editing areas

Parsing becomes optional, `LargeTextView` is added, and the gutter numbers the empty last line. The prototype gains a plain typing measurement.

**Files (create, or replace with the content shown):**
- `Tests/PlainviewEditorTests/CollapsedEditingTests.swift`
- `Sources/PlainviewEditor/TextSurface.swift`
- `Sources/PlainviewEditor/EditorView.swift`
- `Sources/PlainviewEditor/FoldingController.swift`
- `Sources/PlainviewEditor/GutterView.swift`
- `Sources/FoldingPrototype/main.swift`

- [ ] **Step 1: Write the failing tests**

`Tests/PlainviewEditorTests/CollapsedEditingTests.swift`:

```swift
import AppKit
import Testing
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
    let editor = EditorView(text: sample, parse: BracketScanner.ranges)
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

- [ ] **Step 2: Run the tests and see them fail**

Run: `swift test`
Expected: the build fails because the new code does not exist yet.

- [ ] **Step 3: Implement**

`Sources/PlainviewEditor/TextSurface.swift`:

```swift
import AppKit

/// What a document window needs from an editing area.
@MainActor
public protocol TextSurface: AnyObject {
    var scrollView: NSScrollView { get }
    var textView: NSTextView { get }
}

/// A plain editing area on TextKit 1, which stays fast with very large files.
/// It has no line numbers and no collapsing.
@MainActor
public final class LargeTextView: TextSurface {
    public let scrollView: NSScrollView
    public let textView: NSTextView

    public init(text: String) {
        (scrollView, textView) = makeScrollingTextView(text: text, textKit2: false)
    }
}

/// The text view settings shared by both editing areas.
@MainActor
func makeScrollingTextView(text: String, textKit2: Bool) -> (NSScrollView, NSTextView) {
    let textView = NSTextView(usingTextLayoutManager: textKit2)
    if !textKit2 { textView.layoutManager?.allowsNonContiguousLayout = true }
    textView.isRichText = false
    textView.allowsUndo = true
    textView.usesFindBar = true
    textView.isIncrementalSearchingEnabled = true
    textView.isAutomaticQuoteSubstitutionEnabled = false
    textView.isAutomaticDashSubstitutionEnabled = false
    textView.isAutomaticTextReplacementEnabled = false
    textView.isAutomaticSpellingCorrectionEnabled = false
    textView.font = .monospacedSystemFont(ofSize: 13, weight: .regular)
    textView.textColor = .textColor
    textView.isVerticallyResizable = true
    textView.autoresizingMask = [.width]
    textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
    textView.string = text

    let scrollView = NSScrollView(frame: NSRect(x: 0, y: 0, width: 700, height: 500))
    scrollView.hasVerticalScroller = true
    scrollView.documentView = textView
    textView.frame = NSRect(origin: .zero, size: scrollView.contentSize)
    return (scrollView, textView)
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

    public init(text: String, parse: ((String) -> [FoldRange])? = nil) {
        let (scrollView, textView) = makeScrollingTextView(text: text, textKit2: true)

        self.scrollView = scrollView
        controller = FoldingController(textView: textView, parse: parse)
        gutter = GutterView(scrollView: scrollView, controller: controller)
        scrollView.verticalRulerView = gutter
        scrollView.hasVerticalRuler = true
        scrollView.rulersVisible = true
    }
}
```

`Sources/PlainviewEditor/FoldingController.swift`:

```swift
import AppKit
import PlainviewKit

/// Connects a TextKit 2 text view to a `FoldState`.
@MainActor
public final class FoldingController: NSObject {
    public let textView: NSTextView
    public private(set) var state = FoldState()
    public private(set) var lines = LineIndex("")
    public var onChange: (() -> Void)?

    /// The text as of the last parse.
    private var parsedText = ""
    private let parse: ((String) -> [FoldRange])?
    private let layoutManager: NSTextLayoutManager
    private let contentStorage: NSTextContentStorage

    public init(textView: NSTextView, parse: ((String) -> [FoldRange])? = nil) {
        guard let layoutManager = textView.textLayoutManager,
              let contentStorage = textView.textContentStorage else {
            preconditionFailure("FoldingController needs a TextKit 2 text view")
        }
        self.textView = textView
        self.parse = parse
        self.layoutManager = layoutManager
        self.contentStorage = contentStorage
        super.init()
        contentStorage.delegate = self
        layoutManager.delegate = self
        textView.delegate = self
        textView.textStorage?.delegate = self
        lines = LineIndex(textView.string)
        reparse()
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

    private func reparse() {
        guard let parse else { return }
        let text = textView.string
        parsedText = text
        state.setFolds(Fold.resolve(parse(text), in: text, lines: lines))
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
    public func textStorage(
        _ textStorage: NSTextStorage,
        didProcessEditing editedMask: NSTextStorageEditActions,
        range editedRange: NSRange,
        changeInLength delta: Int
    ) {
        guard editedMask.contains(.editedCharacters) else { return }
        lines.update(text: textStorage.string as NSString, editedRange: editedRange, delta: delta)
        guard parse != nil else {
            onChange?()
            return
        }
        let hadHidden = !state.hiddenRanges.isEmpty
        let exact = TextEdit.exactRange(
            old: parsedText as NSString, new: textStorage.string as NSString, editedRange: editedRange, delta: delta)
        state.applyEdit(editedRange: exact, delta: delta)
        reparse()
        if hadHidden {
            // Editing can expand or move folds; refresh once this edit has finished.
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.relayout(from: 0, to: self.textView.textStorage?.length ?? 0)
                self.onChange?()
            }
        }
        onChange?()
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
        for (line, y, height) in visibleLines() {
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

`Sources/FoldingPrototype/main.swift`:

```swift
import AppKit
import PlainviewEditor

let sample = """
{
  "name": "plainview",
  "window": {
    "width": 900,
    "height": 600,
    "tabs": [
      "config.json",
      "deploy.yaml"
    ]
  },
  "tabSize": 2
}
"""

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

func makeMenu() -> NSMenu {
    let main = NSMenu()
    func submenu(_ title: String) -> NSMenu {
        let item = main.addItem(withTitle: title, action: nil, keyEquivalent: "")
        let menu = NSMenu(title: title)
        item.submenu = menu
        return menu
    }
    submenu("App").addItem(withTitle: "Quit", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
    let edit = submenu("Edit")
    edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
    edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
    edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
    edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
    edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
    edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
    let find = edit.addItem(withTitle: "Find", action: #selector(NSTextView.performTextFinderAction(_:)), keyEquivalent: "f")
    find.tag = NSTextFinder.Action.showFindInterface.rawValue
    let next = edit.addItem(withTitle: "Find Next", action: #selector(NSTextView.performTextFinderAction(_:)), keyEquivalent: "g")
    next.tag = NSTextFinder.Action.nextMatch.rawValue
    return main
}

/// Builds a JSON array of small objects of roughly the given size.
func largeSample(megabytes: Int) -> String {
    var text = "[\n"
    var index = 0
    while text.utf8.count < megabytes * 1_000_000 {
        text += "  {\n    \"id\": \(index),\n    \"name\": \"item \(index)\",\n    \"enabled\": true\n  },\n"
        index += 1
    }
    return text + "  {}\n]\n"
}

@MainActor func makeWindow(_ editor: EditorView) -> NSWindow {
    let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 700, height: 500),
        styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
    window.title = "Folding Prototype"
    window.contentView = editor.scrollView
    window.center()
    return window
}

/// Prints how long common actions take, including layout of the visible area.
@MainActor func measure(megabytes: Int) {
    let text = largeSample(megabytes: megabytes)
    let clock = ContinuousClock()
    print("\(megabytes) MB")
    print("  parse brackets:    \(clock.measure { _ = BracketScanner.ranges(in: text) })")
    var editor: EditorView!
    var window: NSWindow!
    func show() {
        window.layoutIfNeeded()
        editor.textView.textLayoutManager?.textViewportLayoutController.layoutViewport()
        _ = editor.gutter.visibleLines()
    }
    print("  open:              \(clock.measure { editor = EditorView(text: text, parse: BracketScanner.ranges); window = makeWindow(editor); show() })")
    let plain = EditorView(text: text)
    let plainWindow = makeWindow(plain)
    plainWindow.layoutIfNeeded()
    for attempt in 1...3 {
        let time = clock.measure {
            plain.textView.insertText(" ", replacementRange: NSRange(location: attempt, length: 0))
            plain.textView.textLayoutManager?.textViewportLayoutController.layoutViewport()
        }
        print("  type, plain #\(attempt):    \(time)")
    }
    print("  collapse one item: \(clock.measure { editor.controller.toggle(line: 1); show() })")
    print("  expand one item:   \(clock.measure { editor.controller.toggle(line: 1); show() })")
    print("  type one letter:   \(clock.measure { editor.textView.insertText(" ", replacementRange: NSRange(location: 1, length: 0)); show() })")
    print("  collapse all:      \(clock.measure { editor.controller.toggle(line: 0); show() })")
    print("  expand all:        \(clock.measure { editor.controller.toggle(line: 0); show() })")
}

/// Writes a picture of the sample with "window" collapsed.
@MainActor func snapshot(to path: String, dark: Bool) throws {
    let editor = EditorView(text: sample, parse: BracketScanner.ranges)
    let window = makeWindow(editor)
    window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
    editor.controller.toggle(line: 2)
    window.layoutIfNeeded()
    let view = editor.scrollView
    guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
    view.cacheDisplay(in: view.bounds, to: bitmap)
    try bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
}

let arguments = CommandLine.arguments
if arguments.count == 3, arguments[1] == "--measure", let megabytes = Int(arguments[2]) {
    measure(megabytes: megabytes)
    exit(0)
}
if arguments.count >= 3, arguments[1] == "--snapshot" {
    try snapshot(to: arguments[2], dark: arguments.last == "--dark")
    exit(0)
}

// An optional argument names a file to load. The prototype never writes it back.
let text = arguments.count > 1 ? try String(contentsOfFile: arguments[1], encoding: .utf8) : sample

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.mainMenu = makeMenu()

let editor = EditorView(text: text, parse: BracketScanner.ranges)
let window = makeWindow(editor)
window.makeKeyAndOrderFront(nil)
window.makeFirstResponder(editor.textView)
app.activate()
app.run()
```

- [ ] **Step 4: Run the tests and see them pass**

Run: `swift test`
Expected: all tests pass.

- [ ] **Commit**

```bash
git add -A Package.swift Sources Tests scripts .gitignore
git commit -m "feat: add plain and large-file editing areas"
```

### Task 4: Draft storage



**Files (create, or replace with the content shown):**
- `Tests/PlainviewAppTests/DraftStoreTests.swift`
- `Sources/PlainviewApp/DraftStore.swift`

- [ ] **Step 1: Write the failing tests**

`Package.swift`:

```swift
// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Plainview",
    platforms: [.macOS(.v26)],
    targets: [
        .target(name: "PlainviewKit"),
        .target(name: "PlainviewEditor", dependencies: ["PlainviewKit"]),
        .target(name: "PlainviewApp", dependencies: ["PlainviewEditor", "PlainviewKit"]),
        .executableTarget(name: "FoldingPrototype", dependencies: ["PlainviewEditor"]),
        .testTarget(name: "PlainviewKitTests", dependencies: ["PlainviewKit"]),
        .testTarget(name: "PlainviewEditorTests", dependencies: ["PlainviewEditor", "PlainviewKit"]),
        .testTarget(name: "PlainviewAppTests", dependencies: ["PlainviewApp", "PlainviewEditor", "PlainviewKit"]),
    ]
)
```

`Tests/PlainviewAppTests/DraftStoreTests.swift`:

```swift
import Foundation
import Testing
import PlainviewApp

@Test func draftNamesComeFromTheFirstLineWithText() {
    #expect(DraftStore.name(for: "\n  Title \nbody") == "Title")
    #expect(DraftStore.name(for: " \n\t\n") == "Untitled")
    #expect(DraftStore.name(for: String(repeating: "a", count: 90)).count == 40)
}

@Test func draftFilesAreCreatedListedAndRecognized() throws {
    let folder = URL.temporaryDirectory.appending(path: "plainview-store-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: folder) }
    let store = DraftStore(directory: folder)
    #expect(store.all().isEmpty)
    let url = try store.create()
    #expect(store.all().map(\.lastPathComponent) == [url.lastPathComponent])
    #expect(store.contains(url))
    #expect(!store.contains(URL(filePath: "/tmp/other.txt")))
    #expect(!store.contains(nil))
}
```

- [ ] **Step 2: Run the tests and see them fail**

Run: `swift test`
Expected: the build fails because the new code does not exist yet.

- [ ] **Step 3: Implement**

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

- [ ] **Step 4: Run the tests and see them pass**

Run: `swift test`
Expected: all tests pass.

- [ ] **Commit**

```bash
git add -A Package.swift Sources Tests scripts .gitignore
git commit -m "feat: store drafts"
```

### Task 5: Settings



**Files (create, or replace with the content shown):**
- `Tests/PlainviewAppTests/SettingsTests.swift`
- `Sources/PlainviewApp/AppSettings.swift`
- `Sources/PlainviewApp/SettingsView.swift`

- [ ] **Step 1: Write the failing tests**

`Tests/PlainviewAppTests/SettingsTests.swift`:

```swift
import AppKit
import Testing
import PlainviewEditor
@testable import PlainviewApp

@MainActor @Test func settingsApplyAndPersist() throws {
    let name = "plainview-tests-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: name))
    defer { defaults.removePersistentDomain(forName: name) }
    let settings = AppSettings(defaults: defaults)
    settings.fontSize = 20
    settings.wrapsLines = false
    settings.appearance = .dark
    let editor = EditorView(text: "a\tb")
    settings.apply(to: editor.textView, in: editor.scrollView)
    #expect(editor.textView.font?.pointSize == 20)
    #expect(editor.textView.textContainer?.widthTracksTextView == false)
    #expect(editor.textView.textLayoutManager != nil)
    let again = AppSettings(defaults: defaults)
    #expect(again.fontSize == 20 && !again.wrapsLines && again.appearance == .dark && again.tabWidth == 4)
}
```

- [ ] **Step 2: Run the tests and see them fail**

Run: `swift test`
Expected: the build fails because the new code does not exist yet.

- [ ] **Step 3: Implement**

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

    @ObservationIgnored private let defaults: UserDefaults

    public init(defaults: UserDefaults) {
        self.defaults = defaults
        defaults.register(defaults: ["fontSize": 13.0, "tabWidth": 4, "wrapsLines": true])
        fontName = defaults.string(forKey: "fontName") ?? ""
        fontSize = defaults.double(forKey: "fontSize")
        tabWidth = defaults.integer(forKey: "tabWidth")
        wrapsLines = defaults.bool(forKey: "wrapsLines")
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

- [ ] **Step 4: Run the tests and see them pass**

Run: `swift test`
Expected: all tests pass.

- [ ] **Commit**

```bash
git add -A Package.swift Sources Tests scripts .gitignore
git commit -m "feat: add settings"
```

### Task 6: Documents and windows

These files depend on each other, so they arrive together. The tests cover saving, outside changes, failed saves, drafts, reloading and large files.

**Files (create, or replace with the content shown):**
- `Tests/PlainviewAppTests/AppTests.swift`
- `Tests/PlainviewAppTests/DocumentTests.swift`
- `Tests/PlainviewAppTests/WindowTests.swift`
- `Sources/PlainviewApp/Document.swift`
- `Sources/PlainviewApp/DocumentController.swift`
- `Sources/PlainviewApp/StatusViews.swift`
- `Sources/PlainviewApp/DocumentWindowController.swift`

- [ ] **Step 1: Write the failing tests**

`Tests/PlainviewAppTests/AppTests.swift`:

```swift
import AppKit
import Testing
@testable import PlainviewApp

/// Parent of every app suite. They share one document controller, so they run one at a time.
@Suite(.serialized) enum AppTests {}

/// The first document controller created becomes `NSDocumentController.shared`.
@MainActor let testController = DocumentController(drafts: DraftStore(
    directory: FileManager.default.temporaryDirectory.appending(path: "plainview-tests-\(UUID().uuidString)")))
```

`Tests/PlainviewAppTests/DocumentTests.swift`:

```swift
import AppKit
import Testing
import PlainviewKit
@testable import PlainviewApp

extension AppTests {
    @MainActor @Suite(.serialized) final class DocumentTests {
        let folder = FileManager.default.temporaryDirectory
            .appending(path: "plainview-files-\(UUID().uuidString)").resolvingSymlinksInPath()

        init() throws {
            _ = testController
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            for document in testController.documents { document.close() }
            for url in testController.drafts.all() { try FileManager.default.removeItem(at: url) }
        }

        func open(_ contents: String, name: String = "a.txt") throws -> (Document, URL) {
            let url = folder.appending(path: name)
            try Data(contents.utf8).write(to: url)
            let document = try Document(contentsOf: url, ofType: "public.data")
            testController.addDocument(document)
            return (document, url)
        }

        func edit(_ document: Document, _ text: String) {
            document.text = text
            document.updateChangeCount(.changeDone)
            document.textDidChange()
        }

        func contents(_ url: URL) -> String? { (try? Data(contentsOf: url)).map { String(decoding: $0, as: UTF8.self) } }

        func eventually(_ condition: () -> Bool) async -> Bool {
            for _ in 0..<100 {
                if condition() { return true }
                try? await Task.sleep(for: .milliseconds(50))
            }
            return false
        }

        @Test func sharedControllerIsOurs() { #expect(NSDocumentController.shared === testController) }

        @Test func savesByItselfAfterAPauseKeepingLineEndings() async throws {
            let (document, url) = try open("a\r\nb")
            edit(document, "a\nbc")
            #expect(contents(url) == "a\r\nb")
            #expect(await eventually { self.contents(url) == "a\r\nbc" })
            #expect(await eventually { !document.hasUnautosavedChanges })
            #expect(document.problem == nil)
        }

        @Test func openingAndClosingNeverWrites() async throws {
            let (document, url) = try open("a")
            let before = try FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date
            document.saveNow()
            document.close()
            try await Task.sleep(for: .milliseconds(300))
            #expect(try FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date == before)
        }

        @Test func reloadsWhenAnotherProgramChangesTheFile() async throws {
            let (document, url) = try open("a")
            try await Task.sleep(for: .milliseconds(50))
            try Data("outside".utf8).write(to: url)
            document.checkDisk()
            #expect(document.text == "outside")
            #expect(document.problem == nil)
        }

        @Test func asksWhenBothSidesChangedAndKeepsMine() async throws {
            let (document, url) = try open("a")
            edit(document, "mine")
            try await Task.sleep(for: .milliseconds(50))
            try Data("outside".utf8).write(to: url)
            await withCheckedContinuation { done in document.saveNow { done.resume() } }
            #expect(document.problem == .changedOnDisk)
            #expect(contents(url) == "outside")
            #expect(document.text == "mine")
            document.keepMine()
            #expect(await eventually { self.contents(url) == "mine" })
            #expect(await eventually { document.problem == nil })
        }

        @Test func usesTheDiskVersionWhenAsked() async throws {
            let (document, url) = try open("a")
            edit(document, "mine")
            try await Task.sleep(for: .milliseconds(50))
            try Data("outside".utf8).write(to: url)
            document.checkDisk()
            #expect(document.problem == .changedOnDisk)
            document.useDiskVersion()
            #expect(document.text == "outside")
            #expect(document.problem == nil)
            #expect(contents(url) == "outside")
        }

        @Test func failedSaveKeepsTheTextAndRecovers() async throws {
            let (document, url) = try open("a")
            edit(document, "b")
            let manager = FileManager.default
            try manager.setAttributes([.posixPermissions: 0o444], ofItemAtPath: url.path)
            try manager.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path)
            await withCheckedContinuation { done in document.saveNow { done.resume() } }
            let failed = if case .saveFailed = document.problem { true } else { false }
            #expect(failed)
            #expect(document.text == "b")
            try manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)
            try manager.setAttributes([.posixPermissions: 0o644], ofItemAtPath: url.path)
            await withCheckedContinuation { done in document.saveNow { done.resume() } }
            #expect(contents(url) == "b")
            #expect(document.problem == nil)
        }

        @Test func draftsSaveReopenAndTakeTheirNameFromTheText() async throws {
            let url = try testController.drafts.create()
            let draft = try testController.openDraft(url, display: false)
            #expect(draft.isPlainviewDraft)
            #expect(draft.displayName == "Untitled")
            edit(draft, "\n  Shopping list\nmilk")
            #expect(draft.displayName == "Shopping list")
            await withCheckedContinuation { done in draft.saveNow { done.resume() } }
            draft.close()
            #expect(testController.drafts.name(of: url) == "Shopping list")
            testController.openDraftsAtLaunch(display: false)
            #expect((testController.documents.first as? Document)?.text == "\n  Shopping list\nmilk")
        }

        @Test func emptyDraftsDisappearOnClose() throws {
            let draft = try testController.openDraft(testController.drafts.create(), display: false)
            draft.close()
            #expect(testController.drafts.all().isEmpty)
        }

        @Test func emptyDraftsLeftByQuittingAreCleanedUpAtLaunch() throws {
            let left = try testController.drafts.create()
            let kept = try testController.drafts.create()
            try Data("text".utf8).write(to: kept)
            testController.openDraftsAtLaunch(display: false)
            #expect(!FileManager.default.fileExists(atPath: left.path))
            #expect(testController.documents.count == 1)
        }

        @Test func launchWithoutDraftsOpensOneEmptyDraft() {
            testController.openDraftsAtLaunch(display: false)
            #expect(testController.documents.count == 1)
        }

        @Test func savingADraftElsewhereRemovesItFromDrafts() async throws {
            let draft = try testController.openDraft(testController.drafts.create(), display: false)
            edit(draft, "hello")
            let target = folder.appending(path: "hello.md")
            let error: (any Error)? = await withCheckedContinuation { done in
                draft.save(to: target, ofType: "public.data", for: .saveAsOperation) { done.resume(returning: $0) }
            }
            #expect(error == nil)
            #expect(contents(target) == "hello")
            #expect(draft.fileURL?.lastPathComponent == "hello.md")
            #expect(!draft.isPlainviewDraft)
            #expect(testController.drafts.all().isEmpty)
            edit(draft, "hello again")
            #expect(await eventually { self.contents(target) == "hello again" })
            #expect(testController.drafts.all().isEmpty)
        }

        @Test func deletedDraftsCanBeRestored() async throws {
            let draft = try testController.openDraft(testController.drafts.create(), display: false)
            edit(draft, "keep me")
            await withCheckedContinuation { done in testController.delete(draft) { done.resume() } }
            #expect(testController.drafts.all().isEmpty)
            #expect(testController.canRestoreDraft)
            let restored = try #require(try testController.restoreDeletedDraft(display: false))
            #expect(restored.text == "keep me")
            #expect(!testController.canRestoreDraft)
        }
    }
}
```

`Tests/PlainviewAppTests/WindowTests.swift`:

```swift
import AppKit
import Testing
import PlainviewEditor
import PlainviewKit
@testable import PlainviewApp

extension AppTests {
    @MainActor @Suite(.serialized) final class WindowTests {
        let folder = FileManager.default.temporaryDirectory
            .appending(path: "plainview-windows-\(UUID().uuidString)").resolvingSymlinksInPath()

        init() throws {
            _ = testController
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }

        /// Opens a document with a window that is never shown.
        func open(_ contents: String) throws -> (Document, DocumentWindowController, URL) {
            let url = folder.appending(path: "a.txt")
            try Data(contents.utf8).write(to: url)
            let document = try Document(contentsOf: url, ofType: "public.data")
            testController.addDocument(document)
            document.makeWindowControllers()
            let window = try #require(document.windowControllers.first as? DocumentWindowController)
            return (document, window, url)
        }

        func save(_ document: Document) async {
            await withCheckedContinuation { done in document.saveNow { done.resume() } }
        }

        /// AppKit marks the document when the current event ends, so this waits for the mark.
        func isMarkedChanged(_ document: Document) async -> Bool {
            for _ in 0..<200 {
                if document.hasUnautosavedChanges { return true }
                try? await Task.sleep(for: .milliseconds(5))
            }
            return false
        }

        @Test func typingMarksTheDocumentAndSaves() async throws {
            let (document, window, url) = try open("hello")
            #expect(!document.hasUnautosavedChanges)
            window.surface.textView.insertText("!", replacementRange: NSRange(location: 5, length: 0))
            #expect(window.surface.textView.undoManager === document.undoManager)
            #expect(await isMarkedChanged(document))
            await save(document)
            #expect(try Data(contentsOf: url) == Data("hello!".utf8))
            document.undoManager?.undo()
            #expect(window.surface.textView.string == "hello")
            #expect(await isMarkedChanged(document))
            await save(document)
            #expect(try Data(contentsOf: url) == Data("hello".utf8))
        }

        @Test func statusShowsPositionAndFormat() throws {
            let (_, window, _) = try open("ab\r\n😀d")
            window.surface.textView.setSelectedRange(NSRange(location: 5, length: 0))
            let position = try #require(window.status.position)
            #expect(position == (2, 2))
            #expect(window.status.encoding == "UTF-8")
            #expect(window.status.lineEnding == "CRLF")
        }

        @Test func reloadUpdatesTheTextView() async throws {
            let (document, window, url) = try open("a")
            try await Task.sleep(for: .milliseconds(50))
            try Data("outside".utf8).write(to: url)
            document.checkDisk()
            #expect(window.surface.textView.string == "outside")
            #expect(!document.hasUnautosavedChanges)
        }

        @Test func conflictShowsTheBannerUntilResolved() async throws {
            let (document, window, url) = try open("a")
            window.surface.textView.insertText("b", replacementRange: NSRange(location: 1, length: 0))
            #expect(await isMarkedChanged(document))
            try await Task.sleep(for: .milliseconds(50))
            try Data("outside".utf8).write(to: url)
            document.checkDisk()
            #expect(window.status.problem == .changedOnDisk)
            document.useDiskVersion()
            #expect(window.status.problem == nil)
            #expect(window.surface.textView.string == "outside")
        }

        @Test func largeFilesUseTextKit1AndStillSave() async throws {
            let line = String(repeating: "x", count: 99) + "\n"
            let contents = String(repeating: line, count: DocumentWindowController.largeFileLimit / 100 + 1)
            let (document, window, url) = try open(contents)
            #expect(window.surface is LargeTextView)
            #expect(window.surface.textView.textLayoutManager == nil)
            #expect(window.status.position == nil)
            window.surface.textView.insertText("y", replacementRange: NSRange(location: 0, length: 0))
            #expect(await isMarkedChanged(document))
            await save(document)
            #expect(try Data(contentsOf: url) == Data(("y" + contents).utf8))
        }

        @Test func statusBarFillsTheWindowAndTheCaretStartsAtTheTop() throws {
            let (_, controller, _) = try open("a\nb")
            let window = try #require(controller.window)
            window.layoutIfNeeded()
            #expect(controller.statusBar.frame.width == window.contentView?.frame.width)
            #expect(controller.surface.scrollView.frame.width == window.contentView?.frame.width)
            #expect(controller.surface.textView.selectedRange().location == 0)
        }

        @Test func ordinaryFilesStayOnTextKit2() throws {
            let (_, window, _) = try open("a")
            #expect(window.surface.textView.textLayoutManager != nil)
        }
    }
}
```

- [ ] **Step 2: Run the tests and see them fail**

Run: `swift test`
Expected: the build fails because the new code does not exist yet.

- [ ] **Step 3: Implement**

`Sources/PlainviewApp/Document.swift`:

```swift
import AppKit
import PlainviewKit

/// One open file or draft. Saves itself about a second after typing stops.
public final class Document: NSDocument {
    public enum Problem: Equatable {
        case saveFailed(String)
        case changedOnDisk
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

    // MARK: Reading and writing

    public override nonisolated func read(from data: Data, ofType typeName: String) throws {
        let (text, format) = try TextFile.decode(data)
        MainActor.assumeIsolated {
            self.loadedText = text
            self.format = format
            self.onReload?()
        }
    }

    public override func data(ofType typeName: String) throws -> Data {
        try TextFile.encode(text, as: format)
    }

    /// Called by the window after every edit.
    func textDidChange() {
        pendingSave?.cancel()
        pendingSave = Task { [weak self] in
            try? await Task.sleep(for: Self.saveDelay)
            guard !Task.isCancelled else { return }
            self?.saveNow()
        }
        onStateChange?()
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
                self.problem = nil
                // The text now lives where the user chose, so the draft is no longer needed.
                if operation == .saveAsOperation, let draft, draft != url { try? FileManager.default.removeItem(at: draft) }
            }
            completionHandler(error)
        }
    }

    func retrySave() {
        updateChangeCount(.changeDone)
        saveNow()
    }

    public func convertToUTF8() {
        format.encoding = .utf8
        format.byteOrderMark = []
        updateChangeCount(.changeDone)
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
        updateChangeCount(.changeDone)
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
}

struct StatusBar: View {
    let status: WindowStatus

    var body: some View {
        HStack(spacing: 14) {
            if let position = status.position { Text("Line \(position.line), Column \(position.column)") }
            if status.isLarge {
                Text("Large file: simplified view")
                    .help("Files over 5 MB open without line numbers or language features, so typing stays fast.")
            }
            Spacer()
            Text("Plain Text")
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

/// Shows one document: problem banner, editing area and status bar.
public final class DocumentWindowController: NSWindowController {
    /// Larger files use `LargeTextView`. TextKit 2 becomes very slow somewhere above 6 MB.
    static let largeFileLimit = 5_000_000

    public private(set) var surface: any TextSurface
    let status = WindowStatus()
    private let source: Document
    private let settings: AppSettings
    private let stack = NSStackView()
    private let banner: NSView
    let statusBar: NSView

    init(document: Document, settings: AppSettings = .shared) {
        source = document
        self.settings = settings
        surface = Self.makeSurface(text: document.text)
        banner = NSHostingView(rootView: ProblemBanner(status: status, document: document))
        statusBar = NSHostingView(rootView: StatusBar(status: status))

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

        document.onStateChange = { [weak self] in self?.refreshStatus() }
        document.onReload = { [weak self] in self?.reload() }
        connectSurface()
        observeSettings()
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
        center.addObserver(self, selector: #selector(textChanged), name: NSText.didChangeNotification, object: textView)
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
        let text = source.reloadedText
        let caret = min(surface.textView.selectedRange().location, text.utf16.count)
        if (surface is LargeTextView) == (text.utf16.count > Self.largeFileLimit) {
            surface.textView.string = text
        } else {
            NotificationCenter.default.removeObserver(self, name: nil, object: surface.textView)
            let index = stack.arrangedSubviews.firstIndex(of: surface.scrollView) ?? 1
            surface.scrollView.removeFromSuperview()
            surface = Self.makeSurface(text: text)
            stack.insertArrangedSubview(surface.scrollView, at: index)
            connectSurface()
        }
        surface.textView.setSelectedRange(NSRange(location: caret, length: 0))
        settings.apply(to: surface.textView, in: surface.scrollView)
        source.undoManager?.removeAllActions()
        refreshStatus()
    }

    @objc private func textChanged() {
        source.textDidChange()
        if source.isPlainviewDraft { synchronizeWindowTitleWithDocumentName() }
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
            _ = (settings.fontName, settings.fontSize, settings.tabWidth, settings.wrapsLines)
        } onChange: { [weak self] in
            DispatchQueue.main.async {
                guard let self else { return }
                self.settings.apply(to: self.surface.textView, in: self.surface.scrollView)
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

- [ ] **Step 4: Run the tests and see them pass**

Run: `swift test`
Expected: all tests pass.

- [ ] **Commit**

```bash
git add -A Package.swift Sources Tests scripts .gitignore
git commit -m "feat: add self-saving documents and windows"
```

### Task 7: Menus, app and bundle



**Files (create, or replace with the content shown):**
- `Tests/PlainviewAppTests/MenuTests.swift`
- `Sources/PlainviewApp/MainMenu.swift`
- `Sources/PlainviewApp/AppDelegate.swift`
- `Sources/PlainviewApp/Snapshot.swift`
- `Sources/Plainview/main.swift`
- `scripts/Info.plist`
- `scripts/build-app.sh`

- [ ] **Step 1: Write the failing tests**

`Package.swift`:

```swift
// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Plainview",
    platforms: [.macOS(.v26)],
    targets: [
        .target(name: "PlainviewKit"),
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

`Tests/PlainviewAppTests/MenuTests.swift`:

```swift
import AppKit
import Testing
@testable import PlainviewApp

extension AppTests {
    @MainActor @Suite(.serialized) struct MenuTests {
        @Test func draftsMenuListsDrafts() throws {
            let url = try testController.drafts.create()
            try Data("Groceries\n".utf8).write(to: url)
            defer { try? FileManager.default.removeItem(at: url) }
            let menu = MainMenu(controller: testController)
            menu.menuNeedsUpdate(menu.draftsMenu)
            #expect(menu.draftsMenu.items.map(\.title).contains("Groceries"))
        }
    }
}
```

- [ ] **Step 2: Run the tests and see them fail**

Run: `swift test`
Expected: the build fails because the new code does not exist yet.

- [ ] **Step 3: Implement**

`Sources/PlainviewApp/MainMenu.swift`:

```swift
import AppKit

/// Builds the menu bar. The Drafts and Open Recent menus are filled when opened.
@MainActor
final class MainMenu: NSObject, NSMenuDelegate, NSMenuItemValidation {
    let menu = NSMenu()
    let windowMenu = NSMenu(title: "Window")
    let servicesMenu = NSMenu(title: "Services")
    let draftsMenu = NSMenu(title: "Drafts")
    let recentMenu = NSMenu(title: "Open Recent")
    private let controller: DocumentController

    init(controller: DocumentController) {
        self.controller = controller
        super.init()
        draftsMenu.delegate = self
        recentMenu.delegate = self
        add(appMenu()); add(fileMenu()); add(editMenu()); add(windowMenu)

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

    // MARK: Menus filled on demand

    func menuNeedsUpdate(_ menu: NSMenu) {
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

`Sources/PlainviewApp/AppDelegate.swift`:

```swift
import AppKit
import Observation

@MainActor
public final class AppDelegate: NSObject, NSApplicationDelegate {
    private var controller: DocumentController!
    private var menu: MainMenu!
    private var settingsWindow: SettingsWindowController?

    public func applicationWillFinishLaunching(_ notification: Notification) {
        // `-DraftsFolder <path>` on the command line keeps test runs away from real drafts.
        let folder = UserDefaults.standard.string(forKey: "DraftsFolder")
        controller = DocumentController(drafts: folder.map { DraftStore(directory: URL(filePath: $0)) } ?? .standard)
        menu = MainMenu(controller: controller)
        NSApp.mainMenu = menu.menu
        NSApp.windowsMenu = menu.windowMenu
        NSApp.servicesMenu = menu.servicesMenu
        applyAppearance()
    }

    public func applicationDidFinishLaunching(_ notification: Notification) {
        let opened = controller.documents.last
        controller.openDraftsAtLaunch()
        opened?.showWindows()
        NSApp.activate()
    }

    public func applicationShouldOpenUntitledFile(_ sender: NSApplication) -> Bool { false }

    public func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if !hasVisibleWindows { controller.openDraftsAtLaunch() }
        return true
    }

    public func applicationDidResignActive(_ notification: Notification) {
        for case let document as Document in controller.documents { document.saveNow() }
    }

    public func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }

    @objc func showSettings(_ sender: Any?) {
        let window = settingsWindow ?? SettingsWindowController(settings: .shared)
        settingsWindow = window
        window.showWindow(sender)
    }

    private func applyAppearance() {
        withObservationTracking {
            NSApp.appearance = AppSettings.shared.appearance.nsAppearance
        } onChange: { [weak self] in
            DispatchQueue.main.async { self?.applyAppearance() }
        }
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
    guard let window = document.windowControllers.first?.window, let view = window.contentView else { return }
    window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
    window.layoutIfNeeded()
    guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
    view.cacheDisplay(in: view.bounds, to: bitmap)
    try bitmap.representation(using: .png, properties: [:])?.write(to: output)
}
```

`Sources/Plainview/main.swift`:

```swift
import AppKit
import PlainviewApp

let app = NSApplication.shared
let arguments = CommandLine.arguments
if arguments.count >= 4, arguments[1] == "--snapshot" {
    try writeSnapshot(of: URL(filePath: arguments[2]), to: URL(filePath: arguments[3]), dark: arguments.last == "--dark")
    exit(0)
}

let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
```

`scripts/Info.plist`:

```xml
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleIdentifier</key><string>app.plainview.Plainview</string>
    <key>CFBundleName</key><string>Plainview</string>
    <key>CFBundleExecutable</key><string>Plainview</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>0.1.0</string>
    <key>CFBundleVersion</key><string>1</string>
    <key>LSMinimumSystemVersion</key><string>26.0</string>
    <key>LSApplicationCategoryType</key><string>public.app-category.productivity</string>
    <key>NSPrincipalClass</key><string>NSApplication</string>
    <key>NSHighResolutionCapable</key><true/>
    <key>CFBundleDocumentTypes</key>
    <array>
        <dict>
            <key>CFBundleTypeName</key><string>File</string>
            <key>CFBundleTypeRole</key><string>Editor</string>
            <key>LSHandlerRank</key><string>Alternate</string>
            <key>LSItemContentTypes</key>
            <array><string>public.data</string></array>
        </dict>
    </array>
</dict>
</plist>
```

`scripts/build-app.sh`:

```bash
#!/bin/bash
# Builds build/Plainview.app, signed ad hoc for use on this Mac.
set -euo pipefail
cd "$(dirname "$0")/.."

swift build -c release --product Plainview "$@"
binary="$(swift build -c release --show-bin-path "$@")/Plainview"
app="build/Plainview.app"

rm -rf "$app"
mkdir -p "$app/Contents/MacOS"
cp "$binary" "$app/Contents/MacOS/Plainview"
cp scripts/Info.plist "$app/Contents/Info.plist"
codesign --force --sign - "$app"
codesign --verify --strict "$app"
echo "Built $app"
```

- [ ] **Step 4: Run the tests and see them pass**

Run: `swift test`
Expected: all tests pass.

- [ ] **Step 5: Build the app and take pictures**

```bash
chmod +x scripts/build-app.sh
grep -qx 'build/' .gitignore || echo 'build/' >> .gitignore
scripts/build-app.sh
printf 'Shopping list\n\n- milk\n' > build/sample.txt
build/Plainview.app/Contents/MacOS/Plainview --snapshot build/sample.txt build/light.png
build/Plainview.app/Contents/MacOS/Plainview --snapshot build/sample.txt build/dark.png --dark
```

Open both pictures. Expected: lines 1 to 4 are numbered, and the status bar spans the window and reads "Line 1, Column 1", "Plain Text", "UTF-8" and "LF".

- [ ] **Commit**

```bash
git add -A Package.swift Sources Tests scripts .gitignore
git commit -m "feat: add the Plainview app"
```

### Task 8: Hands-on check

**Files:**
- Create: `docs/superpowers/results/plain-text-editor.md`

- [ ] **Step 1: Try the app with a separate drafts folder**

Run: `build/Plainview.app/Contents/MacOS/Plainview -DraftsFolder "$PWD/build/drafts"`

1. New tabs open with Cmd-N and the + button, and each tab takes its name from its first line.
2. Type in a draft, then quit within a second. Reopen: the text is there, and nothing asked to save.
3. Type, wait two seconds, then force quit. Reopen: the text is there.
4. Close a draft's tab. It appears in File > Drafts, and opens again at the next launch.
5. Delete Draft removes it. Restore Deleted Draft brings it back.
6. Cmd-S on a draft moves it to the chosen place, and later edits save there.
7. Open a file, type, and close the tab straight away. The file has the edit.
8. Change an open file in another program. Plainview shows the new text. With unsaved typing, it shows the banner instead.
9. Revert To > Browse All Versions opens and can restore a version.
10. Settings take effect at once in every tab, including line wrapping, and collapse nothing.
11. Open a file over 5 MB. Typing and scrolling stay fast.
12. Open an image. Plainview refuses it with a clear message.
13. Open a file from Finder with "Open With". Its tab is selected and drafts are open too.

- [ ] **Step 2: Fix failures test-first**

Use superpowers:systematic-debugging. Add a failing test where the behavior can be tested, fix it, and commit.

- [ ] **Step 3: Record the results and show the user**

```bash
git add docs
git commit -m "docs: record plain text editor results"
```

Get the user's decision before merging into `main` locally. Do not push; the project is local only.

## Not covered by automated tests

Real termination, force quit, the save panel, Versions, Finder and tab behavior need the running app. Task 8 covers them.
