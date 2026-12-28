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
        writingToolsOffForTesting = true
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

    func type(_ string: String, at offset: Int) {
        textView.insertText(string, replacementRange: NSRange(location: offset, length: 0))
    }

    func delete(_ range: NSRange) {
        textView.insertText("", replacementRange: range)
    }

    var lineCount: Int { editor.controller.lines.count }
    var marks: [RecordMark?] { (0..<lineCount).map { records.mark(onLine: $0) } }
    var labels: [Int?] { (0..<lineCount).map { records.label(ofLine: $0) } }
    var recordEnd: Int { NSMaxRange(records.records.records[0].range) }

    /// Colors rows as the window does: with the tokenizer, and expanded rows from the records.
    func colorsRows() {
        editor.controller.expandedRanges = { [weak records] in records?.records.records.map(\.range) ?? [] }
        editor.controller.tokenizer = CSVLanguage.csv.tokenizer
    }

    /// The color shown for the first occurrence of `string`.
    func color(of string: String) -> NSColor? {
        let text = textView.string as NSString
        let target = text.range(of: string)
        guard target.location != NSNotFound, let storage = textView.textContentStorage else { return nil }
        let paragraph = text.paragraphRange(for: target)
        let display = editor.controller.textContentStorage(storage, textParagraphWith: paragraph)
        return display?.attributedString.attribute(.foregroundColor, at: target.location - paragraph.location,
                                                   effectiveRange: nil) as? NSColor
    }
}

/// CSV's tokenizer, counting how many times it colors the text.
private final class CountingTokenizer: Tokenizer, @unchecked Sendable {
    let base = CSVLanguage.csv.tokenizer!
    var count = 0

    func tokens(in text: String, expanded: [NSRange]) -> [Token] {
        count += 1
        return base.tokens(in: text, expanded: expanded)
    }
}

/// CSV's expander, noting every text it is asked to collapse.
private final class CollapseSpy: RecordExpander, @unchecked Sendable {
    let base = CSVLanguage.csv.recordExpander!
    var collapsed: [String] = []

    func expand(_ line: String, options: FormatOptions) throws -> String { try base.expand(line, options: options) }
    func collapse(_ text: String) throws -> String {
        collapsed.append(text)
        return try base.collapse(text)
    }
    func validate(_ text: String) -> [Diagnostic] { base.validate(text) }
    var blankLineWarning: String? { base.blankLineWarning }
    func context(forHeader header: String) -> RecordContext { base.context(forHeader: header) }
    func expand(_ record: String, context: RecordContext, options: FormatOptions) throws -> String {
        try base.expand(record, context: context, options: options)
    }
    func collapse(_ text: String, context: RecordContext) throws -> String {
        collapsed.append(text)
        return try base.collapse(text, context: context)
    }
    func validate(_ text: String, context: RecordContext) -> [Diagnostic] {
        collapsed.append(text)
        return base.validate(text, context: context)
    }
    var editsAtEdgesJoin: Bool { base.editsAtEdgesJoin }
    func continuationIndent(context: RecordContext, record: String) -> Int? {
        base.continuationIndent(context: context, record: record)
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

    // MARK: Edits at a row's edges

    @Test func typingAtTheEndOfTheLastValueChangesIt() {
        let fixture = CSVFixture("id,name\n1,\"a\"\n2,c\n")
        fixture.records.toggle(line: 1)
        fixture.type("b", at: fixture.recordEnd)
        #expect(fixture.records.savedText == "id,name\n1,ab\n2,c\n")
        #expect(fixture.labels == [1, 2, nil, 3, 4])
    }

    @Test func typingBeforeTheFirstLabelJoinsTheRowAndShowsTheLabelProblem() {
        let fixture = CSVFixture("id,name\n1,2\n")
        fixture.records.toggle(line: 1)
        fixture.type("x", at: 8)
        #expect(fixture.textView.string == "id,name\nxid:   1\nname: 2\n")
        #expect(fixture.records.records.records.map(\.range) == [NSRange(location: 8, length: 16)])
        #expect(fixture.marks == [.collapsed, .expanded, nil, nil])
        #expect(!fixture.records.savedText.contains("x1,2"))
        #expect(fixture.records.firstProblem?.message == "Line 2: This line should start with \"id:\".")
        fixture.records.toggle(line: 1)
        #expect(fixture.records.records.records.count == 1)
    }

    @Test func backspaceAtTheStartOfAnExpandedRowJoinsThePreviousRowToIt() {
        let fixture = CSVFixture("id,name\n1,2\n3,4\n")
        fixture.records.toggle(line: 2)
        let start = fixture.records.records.records[0].range.location
        fixture.delete(NSRange(location: start - 1, length: 1))
        #expect(fixture.textView.string == "id,name\n1,2id:   3\nname: 4\n")
        #expect(fixture.records.records.records.map(\.range.location) == [8])
        #expect(fixture.marks == [.collapsed, .expanded, nil, nil])
        fixture.records.toggle(line: 1)
        #expect(fixture.problems.last?.message == "Line 2: This line should start with \"id:\".")
        #expect(fixture.records.records.records.count == 1)
        #expect(fixture.records.savedText == "id,name\n1,2id:   3 name: 4\n")
    }

    @Test func deletingTheLineBreakAfterARowJoinsTheNextRowToItsLastValue() {
        let fixture = CSVFixture("id,name\n1,\"a\nb\"\n2,c\n3,d\n")
        fixture.records.toggle(line: 1)
        fixture.delete(NSRange(location: fixture.recordEnd, length: 1))
        #expect(fixture.records.savedText == "id,name\n1,\"a\nb2,c\"\n3,d\n")
        #expect(fixture.marks == [.collapsed, .expanded, nil, nil, .collapsed, nil])
        #expect(fixture.labels == [1, 2, nil, nil, 4, 5])
    }

    // MARK: Continuation lines

    @Test func aContinuationLineTypedAfterTheLastValueJoinsTheRow() {
        let fixture = CSVFixture()
        fixture.records.toggle(line: 1)
        fixture.type("\n      c", at: fixture.recordEnd)
        #expect(fixture.records.savedText == "id,name\n1,\"a\nb\nc\"\n2,c\n")
        #expect(fixture.labels == [1, 2, nil, nil, nil, 5, 6])
        #expect(fixture.records.collapseAll())
        #expect(fixture.textView.string == "id,name\n1,\"a\nb\nc\"\n2,c\n")
    }

    @Test func aContinuationLineTypedOneKeyAtATimeJoinsTheRowOnceIndented() {
        let fixture = CSVFixture("id,name\n1,2\n")
        fixture.records.toggle(line: 1)
        fixture.type("\n", at: fixture.recordEnd)
        #expect(fixture.records.savedText == "id,name\n1,2\n\n")
        for count in 1...6 {
            fixture.type(" ", at: (fixture.textView.string as NSString).length - 1)
            #expect(fixture.records.records.records[0].range.length == (count < 6 ? 15 : 22), "\(count)")
        }
        fixture.type("3", at: (fixture.textView.string as NSString).length - 1)
        #expect(fixture.textView.string == "id,name\nid:   1\nname: 2\n      3\n")
        #expect(fixture.records.savedText == "id,name\n1,\"2\n3\"\n")
    }

    @Test func anEmptyLineAfterARowJoinsOnlyOnceIndented() {
        let fixture = CSVFixture("id,name\n1,2\n")
        fixture.records.toggle(line: 1)
        fixture.type("\n\n      c", at: fixture.recordEnd)
        #expect(fixture.records.savedText == "id,name\n1,2\n\n      c\n")
        fixture.type("      ", at: fixture.recordEnd + 1)
        // The indented line joins; the line after it was already there, so it stays its own row.
        #expect(fixture.records.savedText == "id,name\n1,\"2\n\"\n      c\n")
    }

    @Test func anIndentedRowAfterAnExpandedRowJoinsOnlyWhenEdited() {
        let text = "id,name\n1,2\n        3,4\n"
        let fixture = CSVFixture(text)
        fixture.records.toggle(line: 1)
        fixture.replace("name: 2", with: "name: 5")
        #expect(fixture.records.savedText == "id,name\n1,5\n        3,4\n")
        #expect(fixture.marks == [.collapsed, .expanded, nil, .collapsed, nil])
    }

    @Test func aContinuationLineStopsAtTheNextExpandedRow() {
        let fixture = CSVFixture("id,name\n1,2\n3,4\n")
        fixture.records.toggle(line: 2)
        fixture.records.toggle(line: 1)
        #expect(fixture.textView.string == "id,name\nid:   1\nname: 2\nid:   3\nname: 4\n")
        fixture.type("\n      x", at: fixture.recordEnd)
        #expect(fixture.records.records.records.count == 2)
        #expect(fixture.records.savedText == "id,name\n1,\"2\nx\"\n3,4\n")
    }

    @Test func theEditorNeverCollapsesARowEndingInALineBreak() {
        let fixture = CSVFixture()
        let spy = CollapseSpy()
        fixture.records.expander = spy
        fixture.records.toggle(line: 1)
        fixture.type("z", at: fixture.recordEnd)
        _ = fixture.records.savedText
        fixture.type("\n", at: fixture.recordEnd)
        _ = fixture.records.savedText
        fixture.type("      y", at: fixture.recordEnd + 1)
        _ = fixture.records.savedText
        _ = fixture.labels
        fixture.type("\r", at: fixture.recordEnd)
        _ = fixture.records.savedText
        fixture.delete(NSRange(location: fixture.recordEnd, length: 1))
        _ = fixture.records.savedText
        fixture.delete(NSRange(location: fixture.recordEnd, length: 1))
        _ = fixture.records.savedText
        _ = fixture.records.firstProblem
        _ = fixture.labels
        #expect(fixture.records.collapseAll())
        #expect(!spy.collapsed.isEmpty)
        for text in spy.collapsed {
            #expect(!(text.hasSuffix("\n") || text.hasSuffix("\r")), "\(text.debugDescription)")
        }
    }

    // MARK: Line numbers and the header

    @Test func linesAfterARowWithALoneCarriageReturnOrALineSeparatorCountItsLines() {
        for text in ["id,name\n1,\"a\rb\"\n2,c\n", "id,name\n1,a\u{2028}b\n2,c\n", "id,name\n1,\"a\u{85}b\"\n2,c\n"] {
            let fixture = CSVFixture(text)
            fixture.records.toggle(line: 1)
            #expect(fixture.records.savedText == text)
            #expect(fixture.labels == [1, 2, nil, nil, 4, 5], "\(text.debugDescription)")
            // Changed, it saves a line break where the lone "\r" was, and still counts two lines.
            fixture.replace("id:   1", with: "id:   9")
            #expect(fixture.labels == [1, 2, nil, nil, 4, 5], "\(text.debugDescription)")
        }
    }

    @Test func linesAfterAnInvalidRowCountItAsOneLine() {
        let fixture = CSVFixture()
        fixture.records.toggle(line: 1)
        fixture.replace("name:", with: "nome:")
        #expect(fixture.labels == [1, 2, nil, nil, 3, 4])
    }

    @Test func rowsExpandWithTheLabelsOfAnExpandedHeader() {
        let changed = CSVFixture("id,name\n1,2\n")
        changed.records.toggle(line: 0)
        changed.replace("2: name", with: "2: label")
        changed.records.toggle(line: 2)
        #expect(changed.textView.string == "1: id\n2: label\nid:    1\nlabel: 2\n")
        // An invalid header gives the labels it had.
        let invalid = CSVFixture("id,name\n1,2\n")
        invalid.records.toggle(line: 0)
        invalid.replace("2: name", with: "2 name")
        invalid.records.toggle(line: 2)
        #expect(invalid.textView.string == "1: id\n2 name\nid:   1\nname: 2\n")
    }

    @Test func theHeaderIsReadBeforeTheFirstExpandedRow() {
        let fixture = CSVFixture("id,name\n1,2\n3,4\n")
        fixture.records.toggle(line: 1)
        fixture.records.toggle(line: 3)
        #expect(fixture.textView.string == "id,name\nid:   1\nname: 2\nid:   3\nname: 4\n")
    }

    // MARK: Row starts kept up to date

    /// Edits, expands, collapses and undoes at random, checking after each step that the row starts kept up to date
    /// are the ones a full scan finds.
    private func checkRowStartsAfterRandomEdits(pieces: [String], seed: UInt64, rounds: Int, steps: Int,
                                                undoes: Bool) -> (fullScans: Int, steps: Int) {
        var seed = seed
        func next(_ bound: Int) -> Int {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Int((seed >> 33) % UInt64(max(1, bound)))
        }
        var fullScans = 0
        for round in 0..<rounds {
            let text = (0..<(5 + next(30))).map { _ in pieces[next(pieces.count)] }.joined()
            let fixture = CSVFixture(text)
            fixture.records.rescanLimit = 2
            _ = fixture.records.recordStarts()
            for step in 0..<steps {
                let length = (fixture.textView.string as NSString).length
                switch next(10) {
                case 0, 1:
                    fixture.records.toggle(line: next(fixture.lineCount))
                case 2 where undoes:
                    fixture.textView.undoManager?.undo()
                default:
                    let location = next(length + 1)
                    let range = NSRange(location: location, length: min(next(6), length - location))
                    let replacement = (0..<next(3)).map { _ in pieces[next(pieces.count)] }.joined()
                    fixture.textView.insertText(replacement, replacementRange: range)
                }
                RunLoop.current.run(until: Date())
                let kept = fixture.records.recordStarts()
                let scanned = fixture.records.recordStartsFromScratch()
                #expect(kept == scanned, "round \(round) step \(step): \(fixture.textView.string.debugDescription)")
                if kept != scanned { return (fullScans, 0) }
            }
            fullScans += fixture.records.fullScans
        }
        return (fullScans, rounds * steps)
    }

    @Test func rowStartsKeptUpToDateMatchAFullScan() {
        let pieces = ["a", "b,c", ",", "\n", "\r", "\r\n", " ", "      ", "\"\"", "\"x\ny\"", "\"", "1,2\n", "\u{2028}"]
        _ = checkRowStartsAfterRandomEdits(pieces: pieces, seed: 11, rounds: 30, steps: 40, undoes: true)
    }

    @Test func rowStartsAreFoundAgainFromBeforeTheEdit() {
        // "\n" typed after a lone "\r" makes one line break of the two: the row start that was after the "\r" goes.
        let fixture = CSVFixture("a\rb\nc\n")
        #expect(fixture.records.recordStarts() == [0, 2, 4])
        fixture.type("\n", at: 2)
        #expect(fixture.records.recordStarts() == [0, 3, 5])
        // Backspace at the start of an expanded row takes the row before into it.
        let rows = CSVFixture("id,name\n1,2\n3,4\n5,6\n")
        rows.records.toggle(line: 2)
        #expect(rows.records.recordStarts() == [0, 8, 12, 28])
        rows.delete(NSRange(location: 11, length: 1))
        #expect(rows.records.recordStarts() == [0, 8, 27])
        #expect(rows.records.recordStarts() == rows.records.recordStartsFromScratch())
        #expect(rows.records.fullScans == 1)
    }

    @Test func rowStartsAreFoundAgainOnlyAroundEachEdit() {
        // Without undo, which restores records, only the first scan of each round and edits made while a quote is never
        // closed (collapsed rows write quotes, which later edits can cut) find every start again.
        let pieces = ["a", "b,c", ",", "\n", "\r\n", " ", "      ", "1,2\n"]
        let result = checkRowStartsAfterRandomEdits(pieces: pieces, seed: 5, rounds: 10, steps: 40, undoes: false)
        #expect(result.steps == 400)
        #expect(result.fullScans < 20, "\(result.fullScans) full scans")
    }

    // MARK: Colors

    @Test func expandingARowColorsItsLabels() {
        let fixture = CSVFixture("id,city\n42,x\n")
        fixture.colorsRows()
        fixture.records.toggle(line: 1)
        #expect(fixture.textView.string.contains("city:"))
        #expect(fixture.color(of: "city:") == TokenColors.color(for: .key))
        #expect(fixture.color(of: "42") == TokenColors.color(for: .number))
    }

    @Test func collapsingARowColorsItAsARow() {
        let fixture = CSVFixture("id,city\n42,x\n")
        fixture.colorsRows()
        fixture.records.toggle(line: 1)
        fixture.records.toggle(line: 1)
        #expect(fixture.textView.string == "id,city\n42,x\n")
        #expect(fixture.color(of: "42") == TokenColors.color(for: .number))
    }

    @Test func undoingAndRedoingAnExpansionRecolors() {
        let fixture = CSVFixture("id,city\n42,x\n")
        fixture.colorsRows()
        fixture.records.toggle(line: 1)
        fixture.textView.undoManager?.undo()
        #expect(fixture.textView.string == "id,city\n42,x\n")
        #expect(fixture.color(of: "42") == TokenColors.color(for: .number))
        fixture.textView.undoManager?.redo()
        #expect(fixture.textView.string.contains("city:"))
        #expect(fixture.color(of: "city:") == TokenColors.color(for: .key))
    }

    @Test func undoingACollapseColorsTheLabels() {
        let fixture = CSVFixture("id,city\n42,x\n")
        fixture.colorsRows()
        fixture.records.toggle(line: 1)
        // Each in its own event, so undo takes back only the collapse.
        RunLoop.current.run(until: Date())
        fixture.records.collapse(fixture.records.records.records[0])
        RunLoop.current.run(until: Date())
        fixture.textView.undoManager?.undo()
        #expect(fixture.textView.string.contains("city:"))
        #expect(fixture.color(of: "city:") == TokenColors.color(for: .key))
    }

    @Test func collapsingAllRowsColorsTheTextOnceAfterTheEdits() {
        let fixture = CSVFixture("id,city\n1,a\n2,b\n3,c\n")
        fixture.colorsRows()
        let tokenizer = CountingTokenizer()
        fixture.editor.controller.tokenizer = tokenizer
        for line in [3, 2, 1] { fixture.records.toggle(line: line) }
        RunLoop.current.run(until: Date())
        tokenizer.count = 0
        #expect(fixture.records.collapseAll())
        // Each edit colors the text as it happens, then once more with the rows collapsed.
        #expect(tokenizer.count == 4)
        #expect(fixture.textView.string == "id,city\n1,a\n2,b\n3,c\n")
        #expect(fixture.color(of: "3") == TokenColors.color(for: .number))
    }

    @Test func undoAndRedoColorAgainOnlyWhenTheRowsChange() {
        let fixture = CSVFixture("id,city\n42,x\n")
        fixture.colorsRows()
        let tokenizer = CountingTokenizer()
        fixture.editor.controller.tokenizer = tokenizer
        fixture.records.toggle(line: 1)
        RunLoop.current.run(until: Date())
        tokenizer.count = 0
        // Undoing the edit takes the row out with it, so the rows put back are already the ones there.
        fixture.textView.undoManager?.undo()
        #expect(tokenizer.count == 1)
        #expect(fixture.color(of: "42") == TokenColors.color(for: .number))
        tokenizer.count = 0
        // Redoing the edit leaves the line it replaced a plain row, which the rows put back then expand.
        fixture.textView.undoManager?.redo()
        #expect(tokenizer.count == 2)
        #expect(fixture.color(of: "city:") == TokenColors.color(for: .key))
    }

    @Test func forgettingNoRowsDoesNotColorAgain() {
        let fixture = CSVFixture("id,city\n42,x\n")
        fixture.colorsRows()
        let tokenizer = CountingTokenizer()
        fixture.editor.controller.tokenizer = tokenizer
        tokenizer.count = 0
        fixture.records.reset()
        #expect(tokenizer.count == 0)
        fixture.records.toggle(line: 1)
        tokenizer.count = 0
        fixture.records.reset()
        #expect(tokenizer.count == 1)
    }

    // MARK: Undo at a row's edges

    /// Ends the current event, so the next change is its own undo step.
    private func endEvent() { RunLoop.current.run(until: Date()) }

    @Test func backspaceAtTheStartOfAnExpandedRowThenUndoRestoresTheRow() {
        let fixture = CSVFixture("id,name\n1,2\n3,4\n")
        fixture.records.toggle(line: 2)
        endEvent()
        let expanded = fixture.textView.string
        let before = fixture.records.records.records.map(\.range)
        fixture.delete(NSRange(location: before[0].location - 1, length: 1))
        endEvent()
        fixture.textView.undoManager?.undo()
        #expect(fixture.textView.string == expanded)
        #expect(fixture.records.records.records.map(\.range) == before)
        #expect(fixture.records.savedText == "id,name\n1,2\n3,4\n")
    }

    @Test func deleteAtTheEndOfAnExpandedRowThenUndoRestoresTheRow() {
        let fixture = CSVFixture("id,name\n1,2\n3,4\n")
        fixture.records.toggle(line: 1)
        endEvent()
        let before = fixture.records.records.records.map(\.range)
        fixture.delete(NSRange(location: NSMaxRange(before[0]), length: 1))
        endEvent()
        fixture.textView.undoManager?.undo()
        #expect(fixture.records.records.records.map(\.range) == before)
        #expect(fixture.records.savedText == "id,name\n1,2\n3,4\n")
    }

    @Test func undoAndRedoOfEditsAtARowsEdgesRestoreTheRows() {
        let text = "id,name\n1,2\n3,4\n"
        let edits: [(name: String, line: Int, edit: (CSVFixture) -> Void)] = [
            ("continuation", 1, { $0.type("\n      c", at: $0.recordEnd) }),
            ("type at end", 1, { $0.type("b", at: $0.recordEnd) }),
            ("type before label", 1, { $0.type("x", at: $0.records.records.records[0].range.location) }),
            ("backspace at start", 2, { $0.delete(NSRange(location: $0.records.records.records[0].range.location - 1, length: 1)) }),
            ("delete at end", 1, { $0.delete(NSRange(location: $0.recordEnd, length: 1)) }),
            ("return at end", 1, { $0.type("\n", at: $0.recordEnd) }),
            ("select across end and delete", 1, { $0.delete(NSRange(location: $0.recordEnd - 1, length: 3)) }),
            ("paste over start", 2, {
                $0.textView.insertText("Q\nR", replacementRange: NSRange(location: $0.records.records.records[0].range.location - 2,
                                                                           length: 3))
            }),
            // From inside a row to its edge, over a line break: undo puts the line break back at the edge.
            ("delete from inside to the end", 1, { $0.delete(($0.textView.string as NSString).range(of: "1\nname: 2")) }),
            ("type over inside to the end", 1, { $0.replace("1\nname: 2", with: "Z") }),
            ("delete from the start to inside", 1, { $0.delete(NSRange(location: $0.records.records.records[0].range.location, length: 9)) }),
            ("type over the start to inside", 1, {
                $0.textView.insertText("Z", replacementRange: NSRange(location: $0.records.records.records[0].range.location, length: 9))
            }),
        ]
        for (name, line, edit) in edits {
            let fixture = CSVFixture(text)
            fixture.records.toggle(line: line)
            endEvent()
            let before = (fixture.textView.string, fixture.records.records.records.map(\.range), fixture.records.savedText)
            edit(fixture)
            endEvent()
            let after = (fixture.textView.string, fixture.records.records.records.map(\.range), fixture.records.savedText)
            fixture.textView.undoManager?.undo()
            endEvent()
            let undone = (fixture.textView.string, fixture.records.records.records.map(\.range), fixture.records.savedText)
            #expect(undone == before, "undo \(name)")
            fixture.textView.undoManager?.redo()
            endEvent()
            let redone = (fixture.textView.string, fixture.records.records.records.map(\.range), fixture.records.savedText)
            #expect(redone == after, "redo \(name)")
        }
    }

    /// Types `string` at the selection, as a key press does.
    private func key(_ string: String, _ fixture: CSVFixture) {
        fixture.textView.insertText(string, replacementRange: fixture.textView.selectedRange())
        endEvent()
    }

    /// The text, the records and the saved text.
    private func state(_ fixture: CSVFixture) -> String {
        "\(fixture.textView.string.debugDescription) \(fixture.records.records.records.map(\.range)) \(fixture.records.savedText.debugDescription)"
    }

    /// How many undo steps there are, undoing them all.
    private func undoSteps(_ fixture: CSVFixture) -> Int {
        var steps = 0
        while fixture.textView.undoManager?.canUndo == true, steps < 20 {
            fixture.textView.undoManager?.undo()
            endEvent()
            steps += 1
        }
        return steps
    }

    @Test func typingAtARowsStartThenReturnRedoesToTheSameRow() {
        let fixture = CSVFixture("id,name\n1,2\n3,4\n")
        fixture.records.toggle(line: 1)
        endEvent()
        fixture.textView.undoManager?.removeAllActions()
        let before = state(fixture)
        fixture.textView.setSelectedRange(NSRange(location: fixture.records.records.records[0].range.location, length: 0))
        key("a", fixture)
        let typed = state(fixture)
        key("\n", fixture)
        let after = state(fixture)
        fixture.textView.undoManager?.undo()
        endEvent()
        fixture.textView.undoManager?.redo()
        endEvent()
        #expect(state(fixture) == after)
        fixture.textView.undoManager?.undo()
        endEvent()
        #expect(state(fixture) == typed)
        fixture.textView.undoManager?.undo()
        endEvent()
        #expect(state(fixture) == before)
    }

    @Test func keysInsideARowAndAtItsEndAreOneUndoStep() {
        let text = "id,name\n1,2\n3,4\n"
        let edits: [(name: String, edit: (CSVFixture) -> Void)] = [
            ("typing inside", { fixture in
                fixture.textView.setSelectedRange(NSRange(location: fixture.recordEnd - 1, length: 0))
                for character in ["a", "b", "c"] { self.key(character, fixture) }
            }),
            ("typing at the end", { fixture in
                fixture.textView.setSelectedRange(NSRange(location: fixture.recordEnd, length: 0))
                for character in ["a", "b", "c"] { self.key(character, fixture) }
            }),
            ("backspace at the end", { fixture in
                fixture.textView.setSelectedRange(NSRange(location: fixture.recordEnd, length: 0))
                for _ in 0..<2 {
                    fixture.textView.deleteBackward(nil)
                    self.endEvent()
                }
            }),
        ]
        for (name, edit) in edits {
            let fixture = CSVFixture(text)
            fixture.records.toggle(line: 1)
            endEvent()
            fixture.textView.undoManager?.removeAllActions()
            let before = state(fixture)
            edit(fixture)
            #expect(undoSteps(fixture) == 1, "\(name)")
            #expect(state(fixture) == before, "\(name)")
        }
    }

    /// Random key presses and selections at expanded rows' edges, with a fixed seed: undoing them all brings back the
    /// text and rows from before, and redoing them all those from after.
    @Test func undoingAndRedoingKeysAtRowsEdgesRestoresTheRows() {
        var seed: UInt64 = 7
        func next(_ bound: Int) -> Int {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Int((seed >> 33) % UInt64(max(1, bound)))
        }
        func caret(_ fixture: CSVFixture, _ offset: Int) {
            fixture.textView.setSelectedRange(NSRange(location: offset, length: 0))
        }
        var failures: [String] = []
        for round in 0..<150 {
            let fixture = CSVFixture("id,name\n1,2\n3,\"a\nb\"\n5,6\n7,8\n")
            fixture.records.toggle(line: 1 + next(3))
            endEvent()
            if next(2) == 0 {
                fixture.records.toggle(line: fixture.lineCount - 2)
                endEvent()
            }
            let before = state(fixture)
            fixture.textView.undoManager?.removeAllActions()
            var log: [String] = []
            for _ in 0..<8 {
                let ranges = fixture.records.records.records.map(\.range)
                guard !ranges.isEmpty else { break }
                let row = ranges[next(ranges.count)]
                let length = (fixture.textView.string as NSString).length
                switch next(7) {
                case 0:
                    guard row.location > 0 else { break }
                    log.append("backspace at \(row.location)")
                    caret(fixture, row.location)
                    fixture.textView.deleteBackward(nil)
                case 1:
                    log.append("backspace")
                    fixture.textView.deleteBackward(nil)
                case 2:
                    guard NSMaxRange(row) < length else { break }
                    log.append("delete at \(NSMaxRange(row))")
                    caret(fixture, NSMaxRange(row))
                    fixture.textView.deleteForward(nil)
                case 3:
                    log.append("delete")
                    if fixture.textView.selectedRange().location < length { fixture.textView.deleteForward(nil) }
                case 4:
                    let character = ["x", " ", "\n", ","][next(4)]
                    log.append("key \(character.debugDescription)")
                    fixture.textView.insertText(character, replacementRange: fixture.textView.selectedRange())
                case 5:
                    let edge = next(2) == 0 ? row.location : NSMaxRange(row)
                    let from = max(0, edge - next(3)), to = min(length, edge + next(3))
                    log.append("select \(from)..<\(to)")
                    fixture.textView.setSelectedRange(NSRange(location: from, length: to - from))
                default:
                    log.append("caret at the end")
                    caret(fixture, NSMaxRange(row))
                }
                endEvent()
            }
            let after = state(fixture)
            _ = undoSteps(fixture)
            guard state(fixture) == before else {
                failures.append("round \(round) undo: \(state(fixture))\n want \(before)\n \(log)")
                continue
            }
            while fixture.textView.undoManager?.canRedo == true {
                fixture.textView.undoManager?.redo()
                endEvent()
            }
            if state(fixture) != after { failures.append("round \(round) redo: \(state(fixture))\n want \(after)\n \(log)") }
        }
        #expect(failures.isEmpty, "\(failures.prefix(3).joined(separator: "\n"))")
    }

    // MARK: Rows that start with spaces

    @Test func editingAPaddedRowAfterAnExpandedRowKeepsItARow() {
        let fixture = CSVFixture("id,name\n       1,  a\n       2,  b\n       3,  c\n")
        fixture.records.toggle(line: 1)
        fixture.type("b", at: fixture.offset(of: "  b") + 3)
        #expect(fixture.records.savedText == "id,name\n       1,  a\n       2,  bb\n       3,  c\n")
    }

    @Test func aContinuationLineStopsAtAnIndentedRowAfterIt() {
        let fixture = CSVFixture("id,name\n1,2\n        3,4\n")
        fixture.records.toggle(line: 1)
        fixture.type("\n      c", at: fixture.recordEnd)
        #expect(fixture.records.savedText == "id,name\n1,\"2\nc\"\n        3,4\n")
    }

    @Test func deletingTheRowBeforeAPaddedRowKeepsItARow() {
        let fixture = CSVFixture("id,name\n1,2\nx,y\n        3,4\n")
        fixture.records.toggle(line: 1)
        fixture.replace("x,y\n", with: "")
        #expect(fixture.records.savedText == "id,name\n1,2\n        3,4\n")
    }
}
