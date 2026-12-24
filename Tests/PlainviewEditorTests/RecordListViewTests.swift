import AppKit
import Testing
import JSONBundle
import PlainviewKit
@testable import PlainviewEditor

@MainActor @Suite(.serialized) struct RecordListViewTests {
    let sample = "{\"a\":1}\n[2, \"x\"]\n\n{bad}\n"

    func makeList(_ text: String? = nil) throws -> RecordListView {
        let text = text ?? sample
        return RecordListView(file: try LineFile(data: Data(text.utf8)), text: text,
                              grammar: JSONLLanguage().grammar, font: .monospacedSystemFont(ofSize: 13, weight: .regular))
    }

    func scanned(_ list: RecordListView) async -> Bool {
        for _ in 0..<400 {
            if list.lines.isComplete { return true }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return false
    }

    func row(_ list: RecordListView, _ index: Int) throws -> RecordRow {
        try #require(list.tableView(list.tableView, viewFor: list.tableView.tableColumns.first, row: index) as? RecordRow)
    }

    /// Puts the list in a window and lays it out, so the table makes its row views.
    func inWindow(_ list: RecordListView) -> NSWindow {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 600),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = list.scrollView
        layOut(window, list)
        return window
    }

    func layOut(_ window: NSWindow, _ list: RecordListView) {
        window.contentView?.layoutSubtreeIfNeeded()
        list.tableView.layoutSubtreeIfNeeded()
    }

    /// The row view the table has already made, without making one.
    func shown(_ list: RecordListView, _ index: Int) throws -> RecordRow {
        try #require(list.tableView.view(atColumn: 0, row: index, makeIfNecessary: false) as? RecordRow)
    }

    @Test func rowsAreTheLinesOfTheFile() async throws {
        let list = try makeList()
        #expect(await scanned(list))
        #expect(list.numberOfRows(in: list.tableView) == 4)
        #expect(try row(list, 1).content.stringValue == "[2, \"x\"]")
        #expect(try row(list, 1).number.stringValue == "2")
    }

    @Test func rowsAreColoredAsJSON() async throws {
        let list = try makeList()
        #expect(await scanned(list))
        let text = try row(list, 0).content.attributedStringValue
        let key = text.attribute(.foregroundColor, at: 1, effectiveRange: nil) as? NSColor
        let brace = text.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor
        #expect(key != nil && key != brace)
    }

    @Test func longRowsAreCut() async throws {
        let long = "[\"" + String(repeating: "x", count: 5000) + "\"]\n"
        let list = try makeList(long)
        #expect(await scanned(list))
        let shown = try row(list, 0).content.stringValue
        #expect(shown.count == RowText.maxLength + 1)
        #expect(shown.hasSuffix("…"))
    }

    @Test func problemsShowADotAndAreRead() async throws {
        let list = try makeList()
        #expect(await scanned(list))
        list.problems = [3: Diagnostic(range: NSRange(location: 1, length: 1), message: "Line 4: Expected a key.")]
        let bad = try row(list, 3)
        #expect(!bad.dot.isHidden)
        #expect(bad.accessibilityLabel() == "Line 4: {bad}. Line 4: Expected a key.")
        #expect(try row(list, 0).dot.isHidden)
    }

    @Test func selectingALineReportsIt() async throws {
        let list = try makeList()
        #expect(await scanned(list))
        var selected: [Int?] = []
        list.onSelectLine = { selected.append($0) }
        list.select(line: 2)
        #expect(list.tableView.selectedRow == 2)
        #expect(list.selectedLine == 2)
        #expect(selected == [2])
        list.select(line: 99)   // past the end: the last row
        #expect(list.selectedLine == 3)
    }

    @Test func copyCopiesWholeLines() async throws {
        let list = try makeList()
        #expect(await scanned(list))
        list.tableView.selectRowIndexes(IndexSet([0, 1]), byExtendingSelection: false)
        #expect(list.copiedText() == "{\"a\":1}\n[2, \"x\"]")
    }

    @Test func theTextIsKeptForSavingAndTheListTakesFocus() throws {
        let list = try makeList()
        #expect(list.textView.string == sample)
        #expect(list.focusView === list.tableView)
    }

    @Test func scanningReportsTheFinishedList() async throws {
        let list = try makeList()
        var reported: LineList?
        list.onScanned = { reported = $0 }
        #expect(await scanned(list))
        try? await Task.sleep(for: .milliseconds(20))
        #expect(reported?.count == 4)
    }

    // MARK: In a window

    @Test func theColumnFillsTheWidth() async throws {
        let list = try makeList()
        #expect(await scanned(list))
        let window = inWindow(list)
        #expect(abs(list.tableView.tableColumns[0].width - list.scrollView.contentSize.width) < 1)
        #expect(list.scrollView.contentSize.width > 800)
        window.setContentSize(NSSize(width: 1200, height: 600))
        layOut(window, list)
        #expect(abs(list.tableView.tableColumns[0].width - list.scrollView.contentSize.width) < 1)
        #expect(list.scrollView.contentSize.width > 1100)
    }

    @Test func largeLineNumbersFit() async throws {
        let list = try makeList()
        #expect(await scanned(list))
        let window = inWindow(list)
        let small = list.gutter
        list.updateGutter(rowCount: 1_000_000)
        #expect(list.gutter > small)
        let cell = try shown(list, 0)   // made before the gutter grew
        cell.number.stringValue = "1000000"
        layOut(window, list)
        cell.layoutSubtreeIfNeeded()
        #expect(cell.number.frame.width >= cell.number.fittingSize.width)
        #expect(cell.content.frame.minX > cell.number.frame.maxX)
        #expect(abs(cell.number.alignmentRect(forFrame: cell.number.frame).maxX - list.gutter) < 1)
    }

    @Test func typingDoesNotSelectByText() throws {
        // Type-select would read every row of a huge file.
        #expect(!(try makeList()).tableView.allowsTypeSelect)
    }

    @Test func rowsAlreadyMadeShowNewProblemsAndHighlights() async throws {
        // 200 rows: more than fit, so some rows are made ahead of scrolling, outside the visible rect.
        let list = try makeList(String(repeating: "{\"a\":1}\n", count: 200))
        #expect(await scanned(list))
        let window = inWindow(list)
        let table = list.tableView
        let below = NSMaxRange(table.rows(in: table.visibleRect)) + 2
        _ = table.view(atColumn: 0, row: below, makeIfNecessary: true)
        layOut(window, list)
        let ahead = try shown(list, below)
        let first = try shown(list, 0)
        #expect(ahead.dot.isHidden)
        list.problems = [below: Diagnostic(range: NSRange(location: 1, length: 1), message: "Expected a key.")]
        layOut(window, list)
        #expect(!ahead.dot.isHidden)
        list.highlight = LineMatch(line: below, range: NSRange(location: 1, length: 3))
        layOut(window, list)
        #expect(ahead.content.attributedStringValue.attribute(.backgroundColor, at: 1, effectiveRange: nil) != nil)
        list.highlight = LineMatch(line: 0, range: NSRange(location: 1, length: 3))
        #expect(ahead.content.attributedStringValue.attribute(.backgroundColor, at: 1, effectiveRange: nil) == nil)
        #expect(first.content.attributedStringValue.attribute(.backgroundColor, at: 1, effectiveRange: nil) != nil)
    }
}
