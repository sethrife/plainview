import AppKit
import Testing
import JSONBundle
import PlainviewKit
import Synchronization
@testable import PlainviewEditor

@MainActor @Suite(.serialized) final class RecordListViewTests {
    let sample = "{\"a\":1}\n[2, \"x\"]\n\n{bad}\n"
    /// Every list and window a test made, closed when it ends so no scan, search or window outlives it.
    private var lists: [RecordListView] = []
    private var windows: [NSWindow] = []

    isolated deinit {
        for list in lists { list.close() }
        for window in windows { window.close() }
    }

    func makeList(_ text: String? = nil) throws -> RecordListView {
        let text = text ?? sample
        let list = RecordListView(lines: LineList(file: try LineFile(data: Data(text.utf8))),
                                  grammar: JSONLLanguage().grammar, font: .monospacedSystemFont(ofSize: 13, weight: .regular))
        lists.append(list)
        return list
    }

    func scanned(_ list: RecordListView, tries: Int = 400) async -> Bool {
        for _ in 0..<tries {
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
        writingToolsOffForTesting = true
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 600),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = list.scrollView
        windows.append(window)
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

    @Test func selectingALineNotScannedYetWaitsForIt() async throws {
        let list = try makeList()
        #expect(!list.lines.isComplete)
        list.select(line: 2)
        #expect(list.selectedLine == nil)
        #expect(await scanned(list))
        #expect(list.selectedLine == 2)

        let past = try makeList()
        past.select(line: 99)   // past the end once scanned: the last row
        #expect(await scanned(past))
        #expect(past.selectedLine == 3)
    }

    @Test func choosingARowDropsTheLineWaitingForTheScan() async throws {
        let list = try makeList()
        list.select(line: 2)
        // As when the user clicks a row found so far. Before the scan there are no rows to click.
        list.tableViewSelectionDidChange(Notification(name: NSTableView.selectionDidChangeNotification, object: list.tableView))
        #expect(await scanned(list))
        #expect(list.selectedLine == nil)
    }

    @Test func copyCopiesWholeLines() async throws {
        let list = try makeList()
        #expect(await scanned(list))
        list.tableView.selectRowIndexes(IndexSet([0, 1]), byExtendingSelection: false)
        #expect(list.copiedText() == "{\"a\":1}\n[2, \"x\"]")
    }

    @Test func theListHoldsNoTextAndTakesFocus() throws {
        let list = try makeList()
        #expect(list.textView.string.isEmpty)
        #expect(list.focusView === list.tableView)
    }

    /// The hidden text view is only there because every surface has one: empty, light, and never edited.
    @Test func theHiddenTextViewUsesTextKit1AndCannotBeEdited() throws {
        let list = try makeList()
        #expect(list.textView.textLayoutManager == nil)
        #expect(list.textView.layoutManager != nil)
        #expect(!list.textView.isEditable)
    }

    @Test func scanningGoesOnFromLinesAlreadyScanned() async throws {
        // 9.9 MB: the first scan is done before the list is made, the rest by the list.
        let count = 1_100_000
        let text = String(repeating: "{\"n\":12}\n", count: count - 1) + "[\"end\"]\n"
        var lines = LineList(file: try LineFile(data: Data(text.utf8)))
        lines.scan(next: LineFile.chunkSize)
        let found = lines.count
        let list = RecordListView(lines: lines, grammar: nil, font: .monospacedSystemFont(ofSize: 13, weight: .regular))
        self.lists.append(list)
        #expect(list.numberOfRows(in: list.tableView) == found)
        var reported: LineList?
        list.onScanned = { reported = $0 }
        #expect(await scanned(list, tries: 2000))
        #expect(list.lines.count == count)
        #expect(reported?.count == count)
        #expect(try row(list, count - 1).content.stringValue == "[\"end\"]")
    }

    @Test func aListOfScannedLinesStillReportsThem() async throws {
        var lines = LineList(file: try LineFile(data: Data(sample.utf8)))
        lines.scanAll()
        let list = RecordListView(lines: lines, grammar: nil, font: .monospacedSystemFont(ofSize: 13, weight: .regular))
        self.lists.append(list)
        var reported: LineList?
        list.onScanned = { reported = $0 }
        #expect(await eventually { reported != nil })
        #expect(reported?.count == 4)
    }

    // MARK: Changed lines

    @Test func rowsShowChangedLines() async throws {
        let list = try makeList()
        #expect(await scanned(list))
        var edits = LineEdits()
        edits.replace(line: 1, with: "[3]", original: "[2, \"x\"]")
        list.edits = edits
        #expect(try row(list, 1).content.stringValue == "[3]")
        list.tableView.selectRowIndexes(IndexSet([0, 1, 2]), byExtendingSelection: false)
        #expect(list.copiedText() == "{\"a\":1}\n[3]\n")
    }

    @Test func rowsAlreadyMadeShowChangedLines() async throws {
        let list = try makeList()
        #expect(await scanned(list))
        let window = inWindow(list)
        let made = try shown(list, 1)
        #expect(made.content.stringValue == "[2, \"x\"]")
        var edits = LineEdits()
        edits.replace(line: 1, with: "[3]", original: "[2, \"x\"]")
        list.edits = edits
        layOut(window, list)
        #expect(made.content.stringValue == "[3]")
        list.edits = LineEdits()   // changed back: the file's text again, not the cached change
        layOut(window, list)
        #expect(made.content.stringValue == "[2, \"x\"]")
    }

    @Test func copyJoinsChangedRowsWithTheFilesLineEnds() async throws {
        let list = try makeList("a\r\nb\r\nc\r\nd\r\n")
        #expect(await scanned(list))
        var edits = LineEdits()
        edits.replace(line: 1, with: "B", original: "b")
        list.edits = edits
        // Runs apart are joined with a line feed.
        list.tableView.selectRowIndexes(IndexSet([0, 1, 3]), byExtendingSelection: false)
        #expect(list.copiedText() == "a\r\nB\nd")
        #expect(list.copiedText(limit: 6) == "a\r\nB\nd")
        #expect(list.copiedText(limit: 5) == nil)
        list.tableView.selectRowIndexes(IndexSet(0..<4), byExtendingSelection: false)
        #expect(list.copiedText() == "a\r\nB\r\nc\r\nd")
        list.tableView.selectRowIndexes(IndexSet([2, 3]), byExtendingSelection: false)   // unchanged: as in the file
        #expect(list.copiedText() == "c\r\nd")
    }

    @Test func findReadsChangedLines() async throws {
        let list = try makeList()
        #expect(await scanned(list))
        var edits = LineEdits()
        edits.replace(line: 0, with: "{\"zebra\":1}", original: "{\"a\":1}")
        list.edits = edits
        list.showFind()
        await list.find("zebra")
        #expect(list.findBar.count.stringValue == "1 line")
        #expect(list.selectedLine == 0)
    }

    @Test func newLinesKeepTheSelectionAndScroll() async throws {
        let list = try makeList()
        #expect(await scanned(list))
        list.select(line: 2)
        var lines = LineList(file: try LineFile(data: Data(sample.utf8)))
        lines.scanAll()
        list.replaceLines(lines, edits: LineEdits())
        #expect(list.selectedLine == 2)
        #expect(list.lines.isComplete)
    }

    @Test func newLinesKeepTheScrollPositionAndHighlight() async throws {
        let text = (0..<300).map { "{\"n\":\($0)}" }.joined(separator: "\n") + "\n"
        let list = try makeList(text)
        #expect(await scanned(list))
        let window = inWindow(list)
        list.select(line: 200)
        list.highlight = LineMatch(line: 200, range: NSRange(location: 1, length: 3))
        layOut(window, list)
        let scrolled = list.scrollView.contentView.bounds.origin
        #expect(scrolled.y > 0)
        var edits = LineEdits()
        edits.replace(line: 201, with: "[1]", original: "{\"n\":201}")
        list.edits = edits
        // As after a save: the new file holds line 200's change, and line 201's is still to save.
        let saved = text.replacingOccurrences(of: "{\"n\":200}", with: "[0]")
        var lines = LineList(file: try LineFile(data: Data(saved.utf8)))
        lines.scanAll()
        list.replaceLines(lines, edits: edits)
        layOut(window, list)
        #expect(list.scrollView.contentView.bounds.origin == scrolled)
        #expect(list.selectedLine == 200)
        #expect(list.highlight?.line == 200)
        #expect(try shown(list, 200).content.stringValue == "[0]")
        #expect(try shown(list, 201).content.stringValue == "[1]")
    }

    @Test func newLinesMayBeOneFewer() async throws {
        let list = try makeList("[1]\n[2]\n[3]")
        #expect(await scanned(list))
        list.select(line: 2)
        list.problems = [2: Diagnostic(range: NSRange(location: 0, length: 1), message: "Odd.")]
        var lines = LineList(file: try LineFile(data: Data("[1]\n[2]\n".utf8)))
        lines.scanAll()
        list.replaceLines(lines, edits: LineEdits())
        #expect(list.numberOfRows(in: list.tableView) == 2)
        #expect(list.tableView.numberOfRows == 2)
        #expect(list.problems.isEmpty)
        #expect(list.selectedLine == nil || list.selectedLine! < 2)
    }

    @Test func newLinesAfterClosingChangeNothing() async throws {
        let list = try makeList()
        #expect(await scanned(list))
        let file = list.lines.file.id
        list.close()
        var lines = LineList(file: try LineFile(data: Data("[1]\n".utf8)))
        lines.scanAll()
        var reported = false
        list.onScanned = { _ in reported = true }
        list.replaceLines(lines, edits: LineEdits())
        try await Task.sleep(for: .milliseconds(50))
        #expect(list.lines.file.id == file)
        #expect(list.numberOfRows(in: list.tableView) == 4)
        #expect(!reported)
    }

    @Test func aSearchDropsMatchesOnLinesThatAreGone() async throws {
        let list = try makeList("[1]\n[2]\n[\"bad\"]")
        #expect(await scanned(list))
        let gate = SearchGate()
        list.searcher = gate.searcher
        list.showFind()
        let search = Task { await list.find("bad") }
        #expect(await eventually { gate.hasStarted })
        // As after a save of a file another program made a line shorter, while the search was running.
        var lines = LineList(file: try LineFile(data: Data("[1]\n[2]\n".utf8)))
        lines.scanAll()
        list.replaceLines(lines, edits: LineEdits())
        gate.open()
        await search.value
        #expect(list.findBar.count.stringValue == "Not found")
        #expect(list.highlight == nil)
        #expect(list.selectedLine == nil)
    }

    @Test func newLinesDuringTheScanEndIt() async throws {
        // Too large to scan at once: the save's complete list arrives first.
        let count = 1_100_000
        let text = String(repeating: "{\"n\":12}\n", count: count)
        let list = try makeList(text)
        var reported: [Int] = []
        list.onScanned = { reported.append($0.count) }
        var lines = LineList(file: try LineFile(data: Data(text.utf8)))
        lines.scanAll()
        list.replaceLines(lines, edits: LineEdits())
        #expect(list.lines.isComplete)
        #expect(list.tableView.numberOfRows == count)
        try await Task.sleep(for: .milliseconds(300))
        #expect(reported == [count])   // once, for the new list; the old scan no longer adds to it
        #expect(list.lines.count == count)
    }

    @Test func scanningReportsTheFinishedList() async throws {
        let list = try makeList()
        var reported: LineList?
        list.onScanned = { reported = $0 }
        #expect(await scanned(list))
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
        #expect(cell.content.convert(cell.content.bounds, to: cell).minX > cell.number.frame.maxX)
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

    // MARK: Large lines and copying

    @Test func hugeLinesAreCutWithoutDecodingThemWhole() async throws {
        let long = "[\"" + String(repeating: "x", count: 1_000_000) + "\"]\n"
        let list = try makeList(long)
        #expect(await scanned(list))
        #expect(try row(list, 0).content.stringValue == "[\"" + String(repeating: "x", count: RowText.maxLength - 2) + "…")
        #expect(RecordListView.shownBytes(of: 0..<1_000_004) == 0..<RowText.maxLength * 4)
        #expect(RecordListView.shownBytes(of: 10..<20) == 10..<20)
    }

    @Test func aLineCutBeforeColoringEndsInAnEllipsis() {
        let font = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
        #expect(RowText.attributed("[1, 2", isCut: true, grammar: JSONLLanguage().grammar, font: font).string == "[1, 2…")
        #expect(RowText.attributed("[1, 2]", grammar: JSONLLanguage().grammar, font: font).string == "[1, 2]")
    }

    @Test func theHighlightIsNotPutOnTheEllipsis() async throws {
        let list = try makeList("[\"" + String(repeating: "x", count: 5000) + "\"]\n")
        #expect(await scanned(list))
        list.highlight = LineMatch(line: 0, range: NSRange(location: RowText.maxLength, length: 1))
        let past = try row(list, 0).content.attributedStringValue
        #expect(past.attribute(.backgroundColor, at: RowText.maxLength, effectiveRange: nil) == nil)
        list.highlight = LineMatch(line: 0, range: NSRange(location: RowText.maxLength - 1, length: 1))
        let last = try row(list, 0).content.attributedStringValue
        #expect(last.attribute(.backgroundColor, at: RowText.maxLength - 1, effectiveRange: nil) != nil)
    }

    @Test func copyKeepsTheFilesLineEndsInARunOfRows() async throws {
        let list = try makeList("a\r\nb\r\nc\r\n")
        #expect(await scanned(list))
        list.tableView.selectRowIndexes(IndexSet([0, 1]), byExtendingSelection: false)
        #expect(list.copiedText() == "a\r\nb")
        list.tableView.selectRowIndexes(IndexSet([1, 2]), byExtendingSelection: false)
        #expect(list.copiedText() == "b\r\nc")
        list.tableView.selectRowIndexes(IndexSet([0, 2]), byExtendingSelection: false)
        #expect(list.copiedText() == "a\nc")
    }

    @Test func copyKeepsTheLineEndsInsideEachRunOfRowsApart() async throws {
        let list = try makeList("a\r\nb\r\nc\r\nd\r\n")
        #expect(await scanned(list))
        list.tableView.selectRowIndexes(IndexSet([0, 1, 3]), byExtendingSelection: false)
        #expect(list.copiedText() == "a\r\nb\nd")
        #expect(list.copiedText(limit: 6) == "a\r\nb\nd")   // "a\r\nb" + "\n" + "d"
        #expect(list.copiedText(limit: 5) == nil)
    }

    @Test func copyRefusesTooMuchText() async throws {
        let list = try makeList()
        #expect(await scanned(list))
        list.tableView.selectRowIndexes(IndexSet([0, 1]), byExtendingSelection: false)   // 16 bytes
        #expect(list.copiedText(limit: 16) != nil)
        #expect(list.copiedText(limit: 15) == nil)
        list.tableView.selectRowIndexes(IndexSet([0, 3]), byExtendingSelection: false)   // 7 + "\n" + 5
        #expect(list.copiedText(limit: 13) == "{\"a\":1}\n{bad}")
        #expect(list.copiedText(limit: 12) == nil)
        #expect(RecordListView.copyLimit == 64 << 20)
    }

    @Test func copyRefusesTooMuchTextWithAChangedRowAtOnce() async throws {
        // Select All in a large file with one changed row: refused as soon as the limit is passed,
        // not after measuring every row.
        let count = 3_000_000
        let list = try makeList(String(repeating: "[1]\n", count: count))
        var lines = LineList(file: list.lines.file)
        lines.scanAll()
        list.replaceLines(lines, edits: LineEdits())
        var edits = LineEdits()
        edits.replace(line: 0, with: "[0]", original: "[1]")
        list.edits = edits
        list.tableView.selectAll(nil)
        #expect(list.tableView.selectedRowIndexes.count == count)
        let clock = ContinuousClock()
        let start = clock.now
        #expect(list.copiedText(limit: 100) == nil)
        #expect(clock.now - start < .milliseconds(200))
    }

    @Test func copyIsOffWithNothingSelected() async throws {
        let list = try makeList()
        #expect(await scanned(list))
        let copy = NSMenuItem(title: "Copy", action: #selector(RecordTable.copy(_:)), keyEquivalent: "")
        #expect(!list.tableView.validateMenuItem(copy))
        list.select(line: 0)
        #expect(list.tableView.validateMenuItem(copy))
        // Other items are the table's to check: Select All is on with rows, and off in an empty list.
        let selectAll = NSMenuItem(title: "Select All", action: #selector(NSResponder.selectAll(_:)), keyEquivalent: "")
        #expect(list.tableView.validateMenuItem(selectAll))
        let empty = try makeList("")
        #expect(await scanned(empty))
        #expect(!empty.tableView.validateMenuItem(selectAll))
    }

    @Test func longLinesOfWideCharactersShowTheirStart() async throws {
        // 3 bytes and 1 UTF-16 unit each: more bytes than a row decodes.
        let line = "[\"" + String(repeating: "あ", count: 3000) + "\"]"
        #expect(line.utf8.count > RowText.maxLength * 4)
        let list = try makeList(line + "\n")
        #expect(await scanned(list))
        let shown = try row(list, 0).content.stringValue
        #expect(shown == String(decoding: Array(line.utf16.prefix(RowText.maxLength)), as: UTF16.self) + "…")
    }

    @Test func aHighlightAcrossTheCutMarksTheShownPart() async throws {
        let list = try makeList("[\"" + String(repeating: "x", count: 5000) + "\"]\n")
        #expect(await scanned(list))
        list.highlight = LineMatch(line: 0, range: NSRange(location: RowText.maxLength - 2, length: 5))
        let text = try row(list, 0).content.attributedStringValue
        #expect(text.attribute(.backgroundColor, at: RowText.maxLength - 2, effectiveRange: nil) != nil)
        #expect(text.attribute(.backgroundColor, at: RowText.maxLength - 1, effectiveRange: nil) != nil)
        #expect(text.attribute(.backgroundColor, at: RowText.maxLength, effectiveRange: nil) == nil)   // the "…"
        #expect(text.attribute(.backgroundColor, at: RowText.maxLength - 3, effectiveRange: nil) == nil)
    }

    // MARK: Find

    @Test func findCountsLinesAndJumpsBetweenThem() async throws {
        let list = try makeList("{\"n\":\"Ada\"}\n{\"n\":\"Bo\"}\n[\"ada\"]\n")
        #expect(await scanned(list))
        list.showFind()
        #expect(list.scrollView.isFindBarVisible)
        await list.find("ADA")
        #expect(list.findBar.count.stringValue == "2 lines")
        #expect(list.selectedLine == 0)
        #expect(list.highlight == LineMatch(line: 0, range: NSRange(location: 6, length: 3)))
        list.findNext()
        #expect(list.selectedLine == 2)
        list.findNext()
        #expect(list.selectedLine == 0)   // wraps
        list.findPrevious()
        #expect(list.selectedLine == 2)
    }

    @Test func typingMoreKeepsTheMatchedLine() async throws {
        let list = try makeList("x\nbad\nad\nada\n")
        #expect(await scanned(list))
        list.showFind()
        await list.find("a")
        #expect(list.selectedLine == 1)
        await list.find("ad")   // line 1 still matches
        #expect(list.selectedLine == 1)
        #expect(list.highlight == LineMatch(line: 1, range: NSRange(location: 1, length: 2)))
        await list.find("ada")   // it no longer does: the next line that does
        #expect(list.selectedLine == 3)
    }

    @Test func aChangedLineMovesOrDropsItsHighlight() async throws {
        let list = try makeList("x\nbad\nad\n")
        #expect(await scanned(list))
        list.showFind()
        list.findBar.field.stringValue = "a"
        await list.find("a")
        #expect(list.highlight == LineMatch(line: 1, range: NSRange(location: 1, length: 1)))
        var edits = LineEdits()
        edits.replace(line: 1, with: "zzza", original: "bad")
        list.edits = edits
        // Found again on the same line: the highlight follows the match, and the selection stays.
        #expect(await eventually { list.highlight == LineMatch(line: 1, range: NSRange(location: 3, length: 1)) })
        #expect(list.selectedLine == 1)
        edits.replace(line: 1, with: "zzz", original: "bad")
        list.edits = edits
        // The line no longer matches: no highlight.
        #expect(await eventually { list.highlight == nil })
        #expect(list.selectedLine == 1)
    }

    @Test func searchingAgainDoesNotMoveTheSelection() async throws {
        let list = try makeList("x\nbad\nad\n")
        #expect(await scanned(list))
        list.showFind()
        await list.find("a")
        #expect(list.selectedLine == 1)
        await list.find("a")
        #expect(list.selectedLine == 1)
    }

    @Test func aSearchStartsAtTheSelectedLine() async throws {
        let list = try makeList("ada\nx\nzz\nada\nada\n")
        #expect(await scanned(list))
        list.showFind()
        list.select(line: 1)   // not a match: the first match after it
        await list.find("ada")
        #expect(list.selectedLine == 3)
        list.hideFind()
        list.showFind()
        list.select(line: 4)   // a match, without a highlight: that line
        await list.find("ada")
        #expect(list.selectedLine == 4)
        list.hideFind()
        list.showFind()
        list.select(line: 2)
        await list.find("bad")   // no match after it, none at all: nothing moves
        #expect(list.selectedLine == 2)
    }

    @Test func aSearchWrapsToTheFirstMatch() async throws {
        let list = try makeList("ada\nx\nzz\n")
        #expect(await scanned(list))
        list.showFind()
        list.select(line: 2)
        await list.find("ada")
        #expect(list.selectedLine == 0)
    }

    @Test func findReportsNothingFound() async throws {
        let list = try makeList()
        #expect(await scanned(list))
        list.showFind()
        await list.find("zzz")
        #expect(list.findBar.count.stringValue == "Not found")
        #expect(list.highlight == nil)
    }

    @Test func findSaysWhenItStoppedAtTheLimit() async throws {
        let list = try makeList(String(repeating: "{\"a\":1}\n", count: 5))
        #expect(await scanned(list))
        let limit = RecordListView.searchLimit
        defer { RecordListView.searchLimit = limit }
        RecordListView.searchLimit = 3
        list.showFind()
        await list.find("a")
        #expect(list.findBar.count.stringValue == "3+ lines")
        RecordListView.searchLimit = 6
        await list.find("a")
        #expect(list.findBar.count.stringValue == "5 lines")
        #expect(limit == 100_000)
    }

    @Test func closingFindRemovesTheHighlight() async throws {
        let list = try makeList()
        #expect(await scanned(list))
        list.showFind()
        await list.find("bad")
        #expect(list.highlight != nil)
        list.hideFind()
        #expect(!list.scrollView.isFindBarVisible)
        #expect(list.highlight == nil)
    }

    /// Clicking a button of the find bar searches again, and the highlights and expanded records follow.
    @Test func matchCaseAndWholeWordSearchAgain() async throws {
        let list = try makeList("{\"a\":\"Ada\"}\n{\"a\":\"ada\"}\n{\"a\":\"adapt ada\"}\n{\"a\":\"Adapt\"}\n")
        #expect(await scanned(list))
        list.expander = JSONLLanguage().recordExpander
        list.showFind()
        let bar = list.findBar
        bar.field.stringValue = "ada"
        await list.find("ada")
        #expect(bar.count.stringValue == "4 lines")
        func click(_ segment: Int) {
            bar.options.setSelected(!bar.options.isSelected(forSegment: segment), forSegment: segment)
            bar.options.sendAction(bar.options.action, to: bar.options.target)
        }
        click(0)
        #expect(await eventually { bar.count.stringValue == "2 lines" })
        #expect(list.matches.map(\.line) == [1, 2])
        click(1)
        #expect(await eventually { list.shownQuery == FindQuery("ada", matchesCase: true, wholeWords: true) })
        #expect(list.matches == [LineMatch(line: 1, range: NSRange(location: 6, length: 3)),
                                 LineMatch(line: 2, range: NSRange(location: 12, length: 3))])
        // Expanded, the record's own text is searched the same way.
        list.expand(line: 2)
        let record = try #require(list.expandedRecord(ofLine: 2))
        #expect(record.editor.controller.findQuery == list.shownQuery)
        record.text = "{\n  \"a\": \"adapt\"\n}"
        #expect(bar.count.stringValue == "1 line")
        click(0)
        #expect(await eventually { list.matches.map(\.line) == [0, 1] })
        // Kept when the bar is closed and opened again.
        list.hideFind()
        list.showFind()
        #expect(await eventually { list.matches.map(\.line) == [0, 1] })
        #expect(!bar.matchesCase && bar.wholeWords)
        // Short names where the full ones don't fit.
        #expect(bar.options.label(forSegment: 1) == "Whole Word")
        bar.setFrameSize(NSSize(width: 480, height: 32))
        #expect(bar.options.label(forSegment: 1) == "Word")
        #expect(!bar.matchesCase && bar.wholeWords)
    }

    /// A search that takes 300 ms, to close the bar or type while it runs.
    static let slowSearch: RecordListView.Searcher = { query, lines, edits, limit, isCancelled in
        Thread.sleep(forTimeInterval: 0.3)
        return LineSearch.lines(containing: query, in: lines, edits: edits, limit: limit, isCancelled: isCancelled)
    }

    /// A search that waits, once started, until the test opens the gate.
    final class SearchGate: Sendable {
        private let started = Mutex(false)
        private let gate = DispatchSemaphore(value: 0)

        var hasStarted: Bool { started.withLock { $0 } }

        func open() { gate.signal() }

        var searcher: RecordListView.Searcher {
            { [self] query, lines, edits, limit, isCancelled in
                started.withLock { $0 = true }
                gate.wait()
                return LineSearch.lines(containing: query, in: lines, edits: edits, limit: limit, isCancelled: isCancelled)
            }
        }
    }

    /// Waits up to a second for `condition`.
    func eventually(_ condition: () -> Bool) async -> Bool {
        for _ in 0..<200 {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return condition()
    }

    @Test func closingFindDropsTheSearchStillRunning() async throws {
        let list = try makeList()
        #expect(await scanned(list))
        list.searcher = Self.slowSearch
        list.showFind()
        let search = Task { await list.find("bad") }
        try await Task.sleep(for: .milliseconds(50))
        list.hideFind()
        await search.value
        try await Task.sleep(for: .milliseconds(50))
        #expect(list.selectedLine == nil)
        #expect(list.highlight == nil)
    }

    @Test func closingTheListDropsTheSearchStillRunning() async throws {
        let list = try makeList()
        #expect(await scanned(list))
        list.searcher = Self.slowSearch
        list.showFind()
        let search = Task { await list.find("bad") }
        try await Task.sleep(for: .milliseconds(50))
        list.close()
        await search.value
        try await Task.sleep(for: .milliseconds(50))
        #expect(list.selectedLine == nil)
        #expect(list.highlight == nil)
    }

    @Test func findNextAfterClosingFindDoesNothing() async throws {
        let list = try makeList("x\nbad\nad\n")
        #expect(await scanned(list))
        list.showFind()
        await list.find("a")
        list.hideFind()
        list.select(line: 0)
        list.findNext()
        list.findPrevious()
        #expect(list.selectedLine == 0)
        #expect(list.highlight == nil)
    }

    @Test func typingDropsTheSearchStillRunningAtOnce() async throws {
        let list = try makeList()
        #expect(await scanned(list))
        list.searcher = Self.slowSearch
        list.showFind()
        let search = Task { await list.find("bad") }
        try await Task.sleep(for: .milliseconds(150))   // it ends before the new search starts, 200 ms on
        list.findBar.field.stringValue = "zzz"
        list.findBar.onChange?("zzz")
        await search.value
        #expect(list.selectedLine == nil)
        #expect(list.highlight == nil)
        #expect(list.findBar.count.stringValue == "Searching…")
        #expect(await eventually { list.findBar.count.stringValue == "Not found" })
    }

    @Test func reopeningFindSearchesAgain() async throws {
        let list = try makeList()
        #expect(await scanned(list))
        list.showFind()
        list.findBar.field.stringValue = "bad"
        await list.find("bad")
        list.hideFind()
        list.select(line: 0)
        list.showFind()
        #expect(await eventually { list.highlight?.line == 3 })
        #expect(list.findBar.count.stringValue == "1 line")
        #expect(list.selectedLine == 3)
    }

    @Test func copiesOfTheFindFieldsCellShareItsEditorSafely() {
        let field = FindField()
        let editor = field.cell?.fieldEditor(for: field)
        #expect(editor === field.editor)
        for _ in 0..<1000 { _ = field.cell?.copy() }
        #expect(field.cell?.fieldEditor(for: field) === field.editor)
        #expect(field.editor.isFieldEditor)
    }

    @Test func theCountWhileScanningSaysMoreMayCome() async throws {
        // 40 MB: ten scans. The first and last lines match.
        let count = 4_000_000
        let text = "[\"end\"]\n" + String(repeating: "{\"n\":12}\n", count: count - 2) + "[\"end\"]\n"
        let list = try makeList(text)
        list.showFind()
        list.findBar.field.stringValue = "end"
        // Wait for the first scan, but stop if scanning ends first, so the require below fails rather than hangs.
        for _ in 0..<100_000 where list.lines.count == 0 && !list.lines.isComplete { await Task.yield() }
        try #require(!list.lines.isComplete, "scanned too fast to search before the end")
        await list.find("end")
        #expect(list.findBar.count.stringValue == "1+ lines…")
        #expect(list.selectedLine == 0)
        // The search after scanning has every line.
        #expect(await scanned(list, tries: 4000))
        #expect(await eventually { list.findBar.count.stringValue == "2 lines" })
        #expect(list.selectedLine == 0)
    }

    @Test func theSearchAfterScanningKeepsALineThatWaitedForTheScan() async throws {
        let list = try makeList()
        list.showFind()
        list.findBar.field.stringValue = "a"   // lines 1 and 4
        #expect(!list.lines.isComplete)
        list.select(line: 1)   // as from Go to Line, before the scan
        #expect(await scanned(list))
        #expect(await eventually { list.findBar.count.stringValue == "2 lines" })
        #expect(list.selectedLine == 1)
    }

    @Test func searchingIsShownOnlyWhenTheSearchTakesAWhile() async throws {
        let list = try makeList()
        #expect(await scanned(list))
        list.showFind()
        await list.find("bad")   // quick: the count, never "Searching…" first
        #expect(list.findBar.count.stringValue == "1 line")
        list.searcher = Self.slowSearch
        let search = Task { await list.find("ba") }
        try await Task.sleep(for: .milliseconds(30))
        #expect(list.findBar.count.stringValue == "1 line")   // the last count, for now
        #expect(await eventually { list.findBar.count.stringValue == "Searching…" })
        await search.value
        #expect(list.findBar.count.stringValue == "1 line")
        // Typing keeps the last count for a moment too.
        list.findBar.field.stringValue = "zzz"
        list.findBar.onChange?("zzz")
        #expect(list.findBar.count.stringValue == "1 line")
        #expect(await eventually { list.findBar.count.stringValue == "Searching…" })
        #expect(await eventually { list.findBar.count.stringValue == "Not found" })
    }

    @Test func shiftReturnInTheFieldFindsThePreviousMatch() async throws {
        let list = try makeList("ada\nx\nada\nada\n")
        #expect(await scanned(list))
        let window = inWindow(list)
        list.showFind()
        await list.find("ada")
        let editor = try #require(window.firstResponder as? NSTextView)
        let bar = list.findBar
        let newline = #selector(NSResponder.insertNewline(_:))
        bar.shiftIsDown = { false }
        #expect(bar.control(bar.field, textView: editor, doCommandBy: newline))
        #expect(list.selectedLine == 2)
        bar.shiftIsDown = { true }
        #expect(bar.control(bar.field, textView: editor, doCommandBy: newline))
        #expect(list.selectedLine == 0)
        #expect(bar.control(bar.field, textView: editor, doCommandBy: newline))
        #expect(list.selectedLine == 3)   // wraps
    }

    @Test func voiceOverHearsTheFindBar() async throws {
        let list = try makeList("ada\nx\nada\n")
        #expect(await scanned(list))
        let bar = list.findBar
        #expect(bar.field.accessibilityLabel() == "Find in list")
        #expect(bar.steps.toolTip(forSegment: 0) == "Previous match")
        #expect(bar.steps.toolTip(forSegment: 1) == "Next match")
        var heard: [String] = []
        bar.announce = { heard.append($0) }
        list.showFind()
        await list.find("ada")
        await list.find("ada")   // the same count: not again
        await list.find("x")
        await list.find("zzz")
        #expect(heard == ["2 lines", "1 line", "Not found"])
    }

    @Test func onlyTheFindMatchStaysBlackInASelectedRow() async throws {
        let list = try makeList()
        #expect(await scanned(list))
        list.highlight = LineMatch(line: 3, range: NSRange(location: 1, length: 3))
        let cell = try row(list, 3)
        #expect(cell.content.attributedStringValue.attribute(.plainviewFindMatch, at: 1, effectiveRange: nil) != nil)
        #expect(cell.content.attributedStringValue.attribute(.plainviewFindMatch, at: 0, effectiveRange: nil) == nil)
        // Another background, such as one a grammar might give, takes the selected text color.
        let other = NSMutableAttributedString(string: "{bad}", attributes: [.foregroundColor: NSColor.labelColor])
        other.addAttribute(.backgroundColor, value: NSColor.systemGray, range: NSRange(location: 0, length: 1))
        cell.show(line: 3, text: other, problem: nil, gutter: list.gutter)
        cell.backgroundStyle = .emphasized
        let selected = cell.content.attributedStringValue
        #expect(selected.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor == .alternateSelectedControlTextColor)
    }

    /// A Find menu item, as the app's menu has.
    func item(_ action: NSTextFinder.Action) -> NSMenuItem {
        let item = NSMenuItem(title: "", action: #selector(NSResponder.performTextFinderAction(_:)), keyEquivalent: "")
        item.tag = action.rawValue
        return item
    }

    /// The object the menu sends `item`'s action to: `NSApp.target(forAction:to:from:)`, which looks in the key window.
    /// A test's window can't become key, so then the first responder in `window`'s chain that takes the action, as AppKit finds it.
    func target(of item: NSMenuItem, in window: NSWindow) throws -> AnyObject? {
        let action = try #require(item.action)
        if NSApp.keyWindow === window { return NSApp.target(forAction: action, to: nil, from: item) as AnyObject? }
        var responder = window.firstResponder
        while let next = responder, !next.responds(to: action) { responder = next.nextResponder }
        return responder
    }

    @Test func theFindMenuWorksInTheFindField() async throws {
        let list = try makeList("ada\nx\nada\n")
        #expect(await scanned(list))
        let window = inWindow(list)
        list.showFind()
        let editor = try #require(window.firstResponder as? NSTextView)
        #expect(editor.delegate === list.findBar.field)   // the field's editor
        list.findBar.field.stringValue = "ada"
        await list.find("ada")
        #expect(list.selectedLine == 0)
        let next = item(.nextMatch)
        let target = try #require(try self.target(of: next, in: window))
        #expect(target === list.findBar)
        #expect(list.findBar.validateMenuItem(next))
        #expect(NSApp.sendAction(#selector(NSResponder.performTextFinderAction(_:)), to: target, from: next))
        #expect(list.selectedLine == 2)
        let previous = item(.previousMatch)
        #expect(try self.target(of: previous, in: window) === list.findBar)
        #expect(list.findBar.validateMenuItem(previous))
        list.findBar.performTextFinderAction(previous)
        #expect(list.selectedLine == 0)
        // Find selects the query, to type over it.
        let find = item(.showFindInterface)
        #expect(list.findBar.validateMenuItem(find))
        editor.setSelectedRange(NSRange(location: 3, length: 0))
        list.findBar.performTextFinderAction(find)
        let focused = try #require(window.firstResponder as? NSTextView)
        #expect(focused.selectedRange() == NSRange(location: 0, length: 3))
        #expect(!list.findBar.validateMenuItem(item(.showReplaceInterface)))
        #expect(!list.findBar.validateMenuItem(item(.setSearchString)))
    }

    @Test func theFindMenuWorksInTheTable() async throws {
        let list = try makeList()
        #expect(await scanned(list))
        #expect(list.tableView.validateMenuItem(item(.showFindInterface)))
        #expect(list.tableView.validateMenuItem(item(.nextMatch)))
        #expect(!list.tableView.validateMenuItem(item(.showReplaceInterface)))
        list.tableView.performTextFinderAction(item(.showFindInterface))
        #expect(list.scrollView.isFindBarVisible)
    }

    @Test func theFindBarDoesNotCoverTheFirstRows() async throws {
        let list = try makeList(String(repeating: "{\"a\":1}\n", count: 200))
        #expect(await scanned(list))
        let window = inWindow(list)
        list.showFind()
        layOut(window, list)
        let clip = list.scrollView.contentView
        #expect(clip.contentInsets.top > 0)   // the bar is over the content
        #expect(clip.bounds.minY + clip.contentInsets.top <= list.tableView.rect(ofRow: 0).minY)
        list.hideFind()
        layOut(window, list)
        #expect(clip.bounds.minY == 0)
    }

    @Test func theMatchIsHighlightedInItsRow() async throws {
        let list = try makeList()
        #expect(await scanned(list))
        list.showFind()
        await list.find("bad")
        let text = try row(list, 3).content.attributedStringValue
        #expect(text.attribute(.backgroundColor, at: 1, effectiveRange: nil) != nil)
        #expect(text.attribute(.backgroundColor, at: 0, effectiveRange: nil) == nil)
    }

    // MARK: How rows look

    @Test func theDotFollowsTheAppearance() async throws {
        let list = try makeList()
        #expect(await scanned(list))
        list.problems = [3: Diagnostic(range: NSRange(location: 1, length: 1), severity: .warning, message: "Odd.")]
        let dot = try row(list, 3).dot
        #expect(dot.severity == .warning)
        #expect(dot.wantsUpdateLayer)
        for name in [NSAppearance.Name.aqua, .darkAqua] {
            let appearance = try #require(NSAppearance(named: name))
            dot.appearance = appearance
            dot.updateLayer()
            var expected: CGColor?
            appearance.performAsCurrentDrawingAppearance { expected = NSColor.systemOrange.cgColor }
            #expect(dot.layer?.backgroundColor == expected)
        }
    }

    @Test func selectedRowsUseTheSelectedTextColor() async throws {
        let list = try makeList()
        #expect(await scanned(list))
        let cell = try row(list, 0)
        let colored = cell.content.attributedStringValue
        cell.backgroundStyle = .emphasized
        let selected = cell.content.attributedStringValue
        #expect(selected.string == colored.string)
        #expect(selected.attribute(.foregroundColor, at: 1, effectiveRange: nil) as? NSColor == .alternateSelectedControlTextColor)
        #expect(selected.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor == .alternateSelectedControlTextColor)
        #expect(selected.attribute(.font, at: 1, effectiveRange: nil) as? NSFont == list.font)
        cell.backgroundStyle = .normal
        #expect(cell.content.attributedStringValue == colored)
    }

    @Test func theHighlightIsBlackOnTheFindColor() async throws {
        let list = try makeList()
        #expect(await scanned(list))
        list.highlight = LineMatch(line: 3, range: NSRange(location: 1, length: 3))
        let cell = try row(list, 3)
        let text = cell.content.attributedStringValue
        #expect(text.attribute(.backgroundColor, at: 1, effectiveRange: nil) as? NSColor == .findHighlightColor)
        #expect(text.attribute(.foregroundColor, at: 1, effectiveRange: nil) as? NSColor == .black)
        #expect(text.attribute(.foregroundColor, at: 3, effectiveRange: nil) as? NSColor == .black)
        #expect(text.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor != .black)
        // Selected, the rest of the row takes the selected text color, and the match stays black.
        cell.backgroundStyle = .emphasized
        let selected = cell.content.attributedStringValue
        #expect(selected.attribute(.foregroundColor, at: 1, effectiveRange: nil) as? NSColor == .black)
        #expect(selected.attribute(.foregroundColor, at: 3, effectiveRange: nil) as? NSColor == .black)
        #expect(selected.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor == .alternateSelectedControlTextColor)
        #expect(selected.attribute(.foregroundColor, at: 4, effectiveRange: nil) as? NSColor == .alternateSelectedControlTextColor)
        #expect(selected.attribute(.backgroundColor, at: 1, effectiveRange: nil) as? NSColor == .findHighlightColor)
    }

    @Test func threeDigitNumbersEndWhereTheEditorsDo() async throws {
        #expect(RecordRow.gutter(forRowCount: 0) == 34)
        #expect(RecordRow.gutter(forRowCount: 999) == 34)
        #expect(RecordRow.gutter(forRowCount: 1000) > 34)
        let list = try makeList()
        #expect(await scanned(list))
        let window = inWindow(list)
        let cell = try shown(list, 0)
        cell.number.stringValue = "999"
        layOut(window, list)
        cell.layoutSubtreeIfNeeded()
        // Alignment rects are where the digits and the text are drawn.
        let digits = (cell.number.stringValue as NSString).size(withAttributes: [.font: RecordRow.numberFont]).width
        #expect(abs(cell.number.alignmentRect(forFrame: cell.number.frame).maxX - 34) < 0.5)
        #expect(cell.number.alignmentRect(forFrame: cell.number.frame).width >= digits)
        let text = cell.convert(cell.content.alignmentRect(forFrame: cell.content.frame), from: cell.content.superview)
        #expect(abs(text.minX - 56) < 0.5)
    }

    @Test func theSameFontDoesNotReload() async throws {
        let list = try makeList()
        #expect(await scanned(list))
        let window = inWindow(list)
        let cell = try shown(list, 0)
        cell.content.stringValue = "unchanged"
        let same = list.font
        list.font = same
        layOut(window, list)
        #expect(try shown(list, 0).content.stringValue == "unchanged")
        list.font = .monospacedSystemFont(ofSize: 14, weight: .regular)
        layOut(window, list)
        #expect(try shown(list, 0).content.stringValue == "{\"a\":1}")
    }

    @Test func voiceOverReadsTheRowAsOne() async throws {
        let list = try makeList()
        #expect(await scanned(list))
        let cell = try row(list, 0)
        #expect(cell.isAccessibilityElement())
        #expect(!cell.number.isAccessibilityElement())
        #expect(!cell.content.isAccessibilityElement())
        #expect(!cell.dot.isAccessibilityElement())
    }

    // MARK: Files

    @Test func filesLongerThanOneScanAreListedWhole() async throws {
        // 9.9 MB in lines of 9 bytes: three scans, and the first ends inside a line.
        let count = 1_100_000
        let text = String(repeating: "{\"n\":12}\n", count: count - 1) + "[\"end\"]\n"
        #expect(text.utf8.count > 2 * LineFile.chunkSize)
        let list = try makeList(text)
        let small = list.gutter
        #expect(await scanned(list, tries: 2000))
        #expect(list.lines.count == count)
        #expect(list.tableView.numberOfRows == count)
        let split = LineFile.chunkSize / 9   // the line the first scan ends in
        #expect(try row(list, split).content.stringValue == "{\"n\":12}")
        #expect(try row(list, count - 1).content.stringValue == "[\"end\"]")
        #expect(list.gutter > small)
    }

    @Test func closingStopsScanning() async throws {
        let list = try makeList()
        var reported = false
        list.onScanned = { _ in reported = true }
        list.close()
        try await Task.sleep(for: .milliseconds(100))
        #expect(!reported)
        #expect(!list.lines.isComplete)
    }

    @Test func emptyFilesHaveNoRows() async throws {
        for text in ["", "\u{FEFF}"] {
            let list = try makeList(text)
            #expect(await scanned(list))
            #expect(list.numberOfRows(in: list.tableView) == 0)
            #expect(list.tableView.numberOfRows == 0)
        }
    }

    @Test func rowsLeaveOutLineEnds() async throws {
        let list = try makeList("[1]\r\n{\"k\":2}\r\n\"last\"")
        #expect(await scanned(list))
        #expect(list.numberOfRows(in: list.tableView) == 3)
        #expect(try row(list, 0).content.stringValue == "[1]")
        #expect(try row(list, 1).content.stringValue == "{\"k\":2}")
        #expect(try row(list, 2).content.stringValue == "\"last\"")
    }

    @Test func aNewFontSetsTheRowHeight() async throws {
        let list = try makeList()
        #expect(await scanned(list))
        let before = list.tableView.rowHeight
        let font = NSFont.monospacedSystemFont(ofSize: 22, weight: .regular)
        list.font = font
        #expect(list.tableView.rowHeight == ceil(font.ascender - font.descender + font.leading) + 4)
        #expect(list.tableView.rowHeight > before)
        #expect(try row(list, 0).content.attributedStringValue.attribute(.font, at: 0, effectiveRange: nil) as? NSFont == font)
    }

    // MARK: Deleted and added lines

    /// A scanned list with the JSON expander, in a window.
    func scannedList(_ text: String) async throws -> RecordListView {
        let list = try makeList(text)
        list.expander = JSONLLanguage().recordExpander
        list.options = { FormatOptions(tabWidth: 2) }
        _ = inWindow(list)
        #expect(await scanned(list))
        return list
    }

    /// A complete list of `text`, another file.
    func otherList(_ text: String) throws -> LineList {
        var lines = LineList(file: try LineFile(data: Data(text.utf8)))
        lines.scanAll()
        return lines
    }

    @Test func rowsFollowDeletedAndAddedLines() async throws {
        let list = try await scannedList("{\"a\":0}\n{\"a\":1}\n{\"a\":2}\n")
        var edits = list.edits
        edits.delete(0..<1)
        edits.insert(["{\"new\":1}"], at: 2)
        list.move(LineMove(removed: [0..<1], inserted: [2..<3]), edits: edits)
        #expect(list.lineCount == 3)
        #expect(list.tableView.numberOfRows == 3)
        #expect(list.rowTextForTesting(0) == "{\"a\":1}")
        #expect(list.rowTextForTesting(2) == "{\"new\":1}")
    }

    @Test func expandedRecordsAndProblemsMoveWithTheirLines() async throws {
        let list = try await scannedList("{\"a\":0}\n{\"a\":1}\n{bad}\n")
        list.problems = [2: Diagnostic(range: NSRange(), message: "Line 3: Bad")]
        #expect(list.expand(line: 1))
        var edits = list.edits
        edits.delete(0..<1)
        list.move(LineMove(removed: [0..<1]), edits: edits)
        #expect(list.expandedLines == [0])
        #expect(list.expandedRecord(ofLine: 0)?.line == 0)
        #expect(list.problems[1]?.message == "Line 2: Bad")
    }

    @Test func theDeleteKeyAsksTheWindow() async throws {
        let list = try await scannedList("{}\n{}\n")
        var asked: IndexSet?
        list.onDeleteRequest = { asked = $0 }
        list.tableView.selectRowIndexes([1], byExtendingSelection: false)
        #expect(list.tableView.handle(key: .delete))
        #expect(asked == [1])
    }

    @Test func anEmptyLineExpandsAsAnEmptyRecordAndCollapsesBlank() async throws {
        let list = try await scannedList("{}\n\n")
        #expect(list.expand(line: 1))
        #expect(list.expandedRecord(ofLine: 1)?.text == "")
        #expect(list.collapse(line: 1))
    }

    @Test func aReadOnlyListExpandsNothing() async throws {
        let list = try await scannedList("{}\n{}\n")
        list.isReadOnly = true
        list.tableView.selectRowIndexes([0], byExtendingSelection: false)
        list.tableView.handle(key: .right)
        list.tableView.handle(key: .return)
        #expect(list.expandedLines.isEmpty)
    }

    @Test func rowsShownBeforeAMoveShowTheirNewLines() async throws {
        let list = try await scannedList("{\"a\":0}\n{\"a\":1}\n{\"a\":2}\n")
        // Made and cached before the move.
        #expect(try shown(list, 0).content.stringValue == "{\"a\":0}")
        var edits = list.edits
        edits.delete(0..<1)
        list.move(LineMove(removed: [0..<1]), edits: edits)
        layOut(try #require(list.tableView.window), list)
        #expect(try shown(list, 0).content.stringValue == "{\"a\":1}")
        #expect(try shown(list, 0).number.stringValue == "1")
        #expect(try shown(list, 1).content.stringValue == "{\"a\":2}")
        #expect(list.tableView.numberOfRows == 2)
    }

    @Test func rowsReadLinesOfAnotherFile() async throws {
        let list = try await scannedList("{\"a\":0}\n{\"a\":1}\n")
        let other = try otherList("{\"b\":0}\n{\"b\":1}\n{\"b\":2}\n")
        list.move(LineMove(removed: [0..<2], inserted: [0..<3]), edits: LineEdits.lines(of: other, replacing: list.lines))
        #expect(list.lineCount == 3)
        #expect(list.rowTextForTesting(2) == "{\"b\":2}")
        #expect(try row(list, 2).content.stringValue == "{\"b\":2}")
    }

    @Test func copyReadsEachRunOfRowsWhereItsLinesAre() async throws {
        let list = try await scannedList("a\r\nb\r\nc\r\nd\r\n")
        var edits = list.edits
        edits.delete(1..<2)
        list.move(LineMove(removed: [1..<2]), edits: edits)
        // a, c, d: a run of rows read from two places in the file.
        list.tableView.selectRowIndexes(IndexSet(0..<3), byExtendingSelection: false)
        #expect(list.copiedText() == "a\r\nc\r\nd")
        #expect(list.copiedText(limit: 7) == "a\r\nc\r\nd")
        #expect(list.copiedText(limit: 6) == nil)
        // Lines of another file, with its own line ends, after a new line, which gets this file's.
        let other = try otherList("x\ny\n")
        var mixed = LineEdits.lines(of: other, replacing: list.lines)
        mixed.insert(["new"], at: 0)
        list.move(LineMove(removed: [0..<3], inserted: [0..<3]), edits: mixed)
        list.tableView.selectRowIndexes(IndexSet(1..<3), byExtendingSelection: false)
        #expect(list.copiedText() == "x\ny")
        list.tableView.selectRowIndexes(IndexSet(0..<3), byExtendingSelection: false)
        #expect(list.copiedText() == "new\r\nx\ny")
    }

    @Test func aMoveKeepsTheSelectionOnItsLines() async throws {
        let list = try await scannedList("{\"a\":0}\n{\"a\":1}\n{\"a\":2}\n{\"a\":3}\n")
        #expect(list.expand(line: 0))
        list.tableView.selectRowIndexes(IndexSet([list.rows.row(ofLine: 2), list.rows.row(ofLine: 3)]), byExtendingSelection: false)
        var edits = list.edits
        edits.delete(1..<2)
        edits.insert(["{}"], at: 2)
        // 0 (expanded), 2, new, 3.
        list.move(LineMove(removed: [1..<2], inserted: [2..<3]), edits: edits)
        #expect(list.selectedLines == [1, 3])
        #expect(list.tableView.selectedRowIndexes == IndexSet([list.rows.row(ofLine: 1), list.rows.row(ofLine: 3)]))
    }

    @Test func aMoveMovesTheHighlightAndMatches() async throws {
        let list = try await scannedList("{\"a\":0}\n{\"b\":1}\n{\"b\":2}\n{\"a\":3}\n")
        list.showFind()
        list.findBar.field.stringValue = "b"
        await list.find("b")
        #expect(list.matches.map(\.line) == [1, 2])
        list.select(line: 2)
        list.findNext()
        #expect(list.highlight?.line == 1)
        var edits = list.edits
        edits.delete(0..<1)
        edits.insert(["{\"b\":9}"], at: 3)
        list.move(LineMove(removed: [0..<1], inserted: [3..<4]), edits: edits)
        #expect(list.highlight?.line == 0)
        #expect(list.matches.map(\.line) == [0, 1])
        // Found again, on the lines as they are now, the added one too, leaving the highlight where it moved.
        #expect(await eventually { !list.isSearching && list.matches.count == 3 })
        #expect(list.matches.map(\.line) == [0, 1, 3])
        #expect(list.highlight?.line == 0)
        #expect(list.findBar.count.stringValue == "3 lines")
    }

    @Test func aMovedRecordNamesItsNewLine() async throws {
        let list = try await scannedList("{\"a\":0}\n{\"a\":1}\n{\"a\":2}\n")
        #expect(list.expand(line: 2))
        let record = try #require(list.expandedRecord(ofLine: 2))
        record.text = "{"
        record.problem = Diagnostic(range: NSRange(), message: "Line 3: Bad")
        var edits = list.edits
        edits.delete(0..<1)
        list.move(LineMove(removed: [0..<1]), edits: edits)
        #expect(list.expandedRecord(ofLine: 1) === record)
        #expect(record.accessibilityLabel() == "Record on line 2")
        #expect(record.problem?.message == "Line 2: Bad")
        #expect(record.isChanged)
        #expect(list.expandedSavedLines() == [1: "{"])
        let row = try self.row(list, list.rows.row(ofLine: 1))
        #expect(row.toggle.accessibilityLabel() == "Collapse record on line 2")
        #expect(row.accessibilityLabel()?.hasPrefix("Line 2: ") == true)
        // The button and the keys reach the record on its new line.
        var collapsed: [Int] = []
        list.onCollapseRequest = { collapsed.append($0) }
        row.toggle.performClick(nil)
        list.select(line: 1)
        #expect(list.tableView.handle(key: .left))
        #expect(collapsed == [1, 1])
    }

    @Test func aMoveDropsARecordOfARemovedLineLeftToIt() async throws {
        let list = try await scannedList("{\"a\":0}\n{\"a\":1}\n")
        #expect(list.expand(line: 0))
        let record = try #require(list.expandedRecord(ofLine: 0))
        var edits = list.edits
        edits.delete(0..<1)
        list.move(LineMove(removed: [0..<1]), edits: edits)
        #expect(list.expandedLines.isEmpty)
        #expect(record.superview == nil)
        #expect(list.tableView.numberOfRows == 1)
    }

    @Test func newLinesKeepARecordOnALineAddedPastTheFilesEnd() async throws {
        // As after a save during which lines moved: the document keeps reading the old file, and saves again.
        let list = try await scannedList("{\"a\":0}\n")
        var edits = list.edits
        edits.insert(["", ""], at: 1)
        list.move(LineMove(inserted: [1..<3]), edits: edits)
        #expect(list.expand(line: 2))
        list.expandedRecord(ofLine: 2)?.text = "{\"new\":1}"
        list.problems = [1: Diagnostic(range: NSRange(), severity: .warning, message: "Line 2: Blank")]
        list.replaceLines(list.lines, edits: edits)
        #expect(list.expandedSavedLines() == [2: "{\"new\":1}"])
        #expect(list.problems[1] != nil)
        #expect(list.tableView.numberOfRows == list.rows.rowCount(lineCount: 3))
    }

    @Test func theDeleteKeysAskTheWindowOnlyWhenTheyCan() async throws {
        let list = try await scannedList("{}\n{}\n{}\n")
        var asked: [IndexSet] = []
        #expect(!list.tableView.handle(key: .delete))   // nobody to ask
        list.onDeleteRequest = { asked.append($0) }
        #expect(!list.tableView.handle(key: .delete))   // nothing selected
        #expect(list.expand(line: 0))
        list.tableView.selectRowIndexes(IndexSet(0..<(list.rows.row(ofLine: 1) + 1)), byExtendingSelection: false)
        #expect(list.tableView.handle(key: .delete))
        // Delete and Forward Delete, without modifiers.
        for code: UInt16 in [51, 117] {
            let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                                      windowNumber: 0, context: nil, characters: "\u{7F}",
                                                      charactersIgnoringModifiers: "\u{7F}", isARepeat: false, keyCode: code))
            list.tableView.keyDown(with: event)
        }
        #expect(asked == [[0, 1], [0, 1], [0, 1]])
        list.isReadOnly = true
        #expect(!list.tableView.handle(key: .delete))
        #expect(asked.count == 3)
    }

    @Test func anEmptiedRecordCollapsesToABlankLine() async throws {
        let list = try await scannedList("{\"a\":0}\n{\"a\":1}\n")
        var changed: [(Int, String)] = []
        list.onLineChange = { changed.append(($0, $1)) }
        #expect(list.expand(line: 0))
        list.expandedRecord(ofLine: 0)?.text = "  \n "
        #expect(list.expandedSavedLines() == [0: ""])
        #expect(list.collapse(line: 0))
        #expect(changed.map(\.0) == [0])
        #expect(changed.first?.1 == "")
    }

    @Test func anEmptyRecordHasNoProblem() async throws {
        let list = try await scannedList("{}\n\n")
        #expect(list.expand(line: 1))
        let record = try #require(list.expandedRecord(ofLine: 1))
        #expect(record.problem == nil)
        #expect(record.editor.controller.diagnostics.isEmpty)
        #expect(list.expandedSavedLines().isEmpty)
        record.text = "{"
        record.text = ""
        await list.validation(of: record)?.value
        #expect(record.problem == nil)
        #expect(list.expandedSavedLines().isEmpty)
    }

    @Test func aReadOnlyListChangesNoRecord() async throws {
        let list = try await scannedList("{\"a\":0}\n{\"a\":1}\n")
        #expect(list.expand(line: 0))
        var requests = 0
        list.onExpandRequest = { _ in requests += 1 }
        list.onCollapseRequest = { _ in requests += 1 }
        list.isReadOnly = true
        #expect(list.expandedRecord(ofLine: 0)?.editor.textView.isEditable == false)
        // A record expanded meanwhile, such as by undo, can't be typed in either.
        #expect(list.expand(line: 1))
        #expect(list.expandedRecord(ofLine: 1)?.editor.textView.isEditable == false)
        list.toggle(line: 0)
        list.select(line: 0)
        list.tableView.handle(key: .left)
        #expect(requests == 0)
        #expect(list.expandedLines == [0, 1])
        list.isReadOnly = false
        #expect(list.expandedRecord(ofLine: 0)?.editor.textView.isEditable == true)
        #expect(list.expandedRecord(ofLine: 1)?.editor.textView.isEditable == true)
    }

    @Test func aRecordTypedBackToItsTextKeepsItsOriginalLine() async throws {
        let line = "{ \"a\" :  1 , \"b\": [ 2 ] }"
        let list = try await scannedList(line + "\n{\"a\":2}\n")
        var changed: [(Int, String)] = []
        list.onLineChange = { changed.append(($0, $1)) }
        #expect(list.expand(line: 0))
        let record = try #require(list.expandedRecord(ofLine: 0))
        let textView = record.editor.textView
        textView.setSelectedRange(NSRange(location: 1, length: 0))
        textView.insertText("x", replacementRange: textView.selectedRange())
        #expect(record.isChanged)
        textView.setSelectedRange(NSRange(location: 1, length: 1))
        textView.insertText("", replacementRange: textView.selectedRange())
        #expect(!record.isChanged)
        #expect(list.expandedSavedLines().isEmpty)
        #expect(list.collapse(line: 0))
        #expect(changed.isEmpty)
        #expect(list.rowTextForTesting(0) == line)
    }

    @Test func aRestoredChangedRecordStaysChangedWhenTypedBack() async throws {
        let list = try await scannedList("{\"a\":1}\n")
        #expect(list.restore(line: 0, original: "{\"a\":1}", text: "{\n  \"a\": 5\n}", isChanged: true))
        let record = try #require(list.expandedRecord(ofLine: 0))
        let textView = record.editor.textView
        textView.setSelectedRange(NSRange(location: 0, length: 0))
        textView.insertText(" ", replacementRange: textView.selectedRange())
        textView.setSelectedRange(NSRange(location: 0, length: 1))
        textView.insertText("", replacementRange: textView.selectedRange())
        #expect(record.isChanged)
        #expect(list.expandedSavedLines() == [0: "{\"a\":5}"])
    }

    @Test func aMoveKeepsTheFocusAndTypingInARecord() async throws {
        let list = try await scannedList("{\"a\":0}\n{\"a\":1}\n{\"a\":2}\n")
        let window = try #require(list.tableView.window)
        #expect(list.expand(line: 2))
        let record = try #require(list.expandedRecord(ofLine: 2))
        let textView = record.editor.textView
        #expect(window.makeFirstResponder(textView))
        textView.setSelectedRange(NSRange(location: 0, length: 0))
        textView.insertText("x", replacementRange: textView.selectedRange())
        let typed = record.text
        #expect(record.undoManager?.canUndo == true)
        var edits = list.edits
        edits.delete(0..<1)
        list.move(LineMove(removed: [0..<1]), edits: edits)
        #expect(window.firstResponder === textView)
        #expect(list.expandedRecord(ofLine: 1) === record)
        #expect(record.text == typed)
        #expect(record.undoManager?.canUndo == true)
        record.undoManager?.undo()
        #expect(record.text == "{\n  \"a\": 2\n}")
    }

    @Test func aCheckWaitingWhenLinesMoveNamesTheNewLine() async throws {
        let list = try await scannedList("{\"a\":0}\n{\"a\":1}\n{\"a\":2}\n")
        #expect(list.expand(line: 2))
        let record = try #require(list.expandedRecord(ofLine: 2))
        record.text = "{"
        let check = try #require(list.validation(of: record))
        var edits = list.edits
        edits.delete(0..<2)
        list.move(LineMove(removed: [0..<2]), edits: edits)
        await check.value
        #expect(record.problem?.message.hasPrefix("Line 1: ") == true)
        #expect(try row(list, 0).accessibilityLabel()?.contains("Line 1: ") == true)
    }

    @Test func aRecordFollowsTheGutterWhenLinesGoBelowADigit() async throws {
        let list = try await scannedList(String(repeating: "{\"a\":0}\n", count: 1000))
        let wide = list.gutter
        #expect(list.expand(line: 0))
        let record = try #require(list.expandedRecord(ofLine: 0))
        var edits = list.edits
        edits.delete(999..<1000)
        list.move(LineMove(removed: [999..<1000]), edits: edits)
        #expect(list.gutter < wide)
        #expect(list.gutter == RecordRow.gutter(forRowCount: 999))
        let frame = list.tableView.convert(record.frame, from: try #require(record.superview))
        #expect(frame.minX == RecordRow.textStart(gutter: list.gutter))
        #expect(frame.width == list.tableView.bounds.width - RecordRow.textStart(gutter: list.gutter))
    }

    @Test func selectedLinesMoveRangeByRange() {
        func moved(_ lines: [Range<Int>], removed: [Range<Int>] = [], inserted: [Range<Int>] = []) -> [Int] {
            var set = IndexSet()
            for range in lines { set.insert(integersIn: range) }
            return Array(RecordListView.lines(set, movedBy: LineMove(removed: removed, inserted: inserted)))
        }
        // Nothing moved.
        #expect(moved([2..<4]) == [2, 3])
        // A line added in the middle of a selected run isn't selected; the run's lines after it move down.
        #expect(moved([0..<4], inserted: [2..<3]) == [0, 1, 3, 4])
        // Lines removed from inside, before and after runs.
        #expect(moved([0..<3, 5..<8, 10..<11], removed: [1..<2, 4..<6, 9..<10]) == [0, 1, 3, 4, 6])
        // Removed and added: 0..<10 selected; 2..<4 and 6..<7 go (0 1 4 5 7 8 9 → 0..<7), then 1..<3 and 5..<6 come.
        #expect(moved([0..<10], removed: [2..<4, 6..<7], inserted: [1..<3, 5..<6]) == [0, 3, 4, 6, 7, 8, 9])
        // Every selected line removed.
        #expect(moved([3..<5], removed: [2..<6], inserted: [0..<1]).isEmpty)
        // A whole selection of a million lines, in a few steps.
        #expect(moved([0..<1_000_000], removed: [10..<20], inserted: [500_000..<500_002]).count == 999_990)
    }

    @Test func copyAfterAMoveGivesAChangedRecordsSavedLine() async throws {
        let list = try await scannedList("{\"a\":0}\r\n{\"a\":1}\r\n{\"a\":2}\r\n{\"a\":3}\r\n")
        #expect(list.expand(line: 2))
        list.expandedRecord(ofLine: 2)?.text = "{\n  \"b\": 2\n}"
        var edits = list.edits
        edits.delete(0..<1)
        edits.insert(["{\"new\":1}"], at: 0)
        // new, a1, record (a2), a3.
        list.move(LineMove(removed: [0..<1], inserted: [0..<1]), edits: edits)
        #expect(list.expandedRecord(ofLine: 2) != nil)
        let rows = try #require(list.rows.expansion(ofLine: 2)).rows
        list.tableView.selectRowIndexes(IndexSet(0..<(list.rows.row(ofLine: 2) + rows + 1)), byExtendingSelection: false)
        #expect(list.selectedLines == IndexSet(0..<4))
        #expect(list.copiedText() == "{\"new\":1}\r\n{\"a\":1}\r\n{\"b\":2}\r\n{\"a\":3}")
        list.tableView.selectRowIndexes(IndexSet(integersIn: list.rows.row(ofLine: 1)...list.rows.row(ofLine: 2)),
                                        byExtendingSelection: false)
        #expect(list.copiedText() == "{\"a\":1}\r\n{\"b\":2}")
    }

    @Test func aMoveKeepsALineWaitingForTheScan() async throws {
        let list = try makeList()
        #expect(!list.lines.isComplete)
        list.select(line: 3)
        #expect(list.pendingLine == 3)
        var edits = LineEdits()
        edits.insert(["{\"new\":1}"], at: 0)
        list.move(LineMove(inserted: [0..<1]), edits: edits)
        #expect(list.pendingLine == 4)
        #expect(await scanned(list))
        #expect(await eventually { list.selectedLine == 4 })
        #expect(list.rowTextForTesting(4) == "{bad}")
    }

    @Test func undoInAReadOnlyRecordChangesNothing() async throws {
        let list = try await scannedList("{\"a\":0}\n")
        let window = try #require(list.tableView.window)
        #expect(list.expand(line: 0))
        let record = try #require(list.expandedRecord(ofLine: 0))
        let textView = record.editor.textView
        #expect(window.makeFirstResponder(textView))
        textView.setSelectedRange(NSRange(location: 0, length: 0))
        textView.insertText("x", replacementRange: textView.selectedRange())
        let typed = record.text
        list.isReadOnly = true
        // ⌘Z reaches the record's own undo, through the text view.
        let undo = try #require(textView.undoManager)
        #expect(undo === record.undoManager)
        #expect(!undo.canUndo)
        undo.undo()
        #expect(record.text == typed)
        // Edit > Undo, from the focused record, is off and does nothing.
        let item = NSMenuItem(title: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        #expect(!window.validateUserInterfaceItem(item))
        textView.tryToPerform(Selector(("undo:")), with: nil)
        #expect(record.text == typed)
        list.isReadOnly = false
        #expect(window.validateUserInterfaceItem(item))
        #expect(undo.canUndo)
        textView.tryToPerform(Selector(("undo:")), with: nil)
        #expect(record.text == "{\n  \"a\": 0\n}")
    }
}
