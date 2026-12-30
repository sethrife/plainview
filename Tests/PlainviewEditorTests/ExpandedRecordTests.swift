import AppKit
import Testing
import JSONBundle
import PlainviewKit
@testable import PlainviewEditor

@MainActor @Suite(.serialized) final class ExpandedRecordTests {
    let sample = "{\"a\":1,\"b\":[1,2]}\n[2]\n\n{bad}\n{\"c\":3}\n"
    private var made: [RecordListView] = []
    private var windows: [NSWindow] = []

    isolated deinit {
        for list in made { list.close() }
        for window in windows { window.close() }
    }

    func makeList(_ text: String? = nil) async throws -> RecordListView {
        writingToolsOffForTesting = true
        var lines = LineList(file: try LineFile(data: Data((text ?? sample).utf8)))
        lines.scanAll()
        let list = RecordListView(lines: lines, grammar: JSONLLanguage().grammar,
                                  font: .monospacedSystemFont(ofSize: 13, weight: .regular))
        list.expander = JSONLLanguage().recordExpander
        list.options = { FormatOptions(tabWidth: 2) }
        made.append(list)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 600), styleMask: [.titled, .resizable],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = list.scrollView
        window.layoutIfNeeded()
        windows.append(window)
        return list
    }

    func layOut(_ list: RecordListView) {
        list.scrollView.window?.contentView?.layoutSubtreeIfNeeded()
        list.tableView.layoutSubtreeIfNeeded()
    }

    func row(_ list: RecordListView, _ index: Int) throws -> RecordRow {
        try #require(list.tableView(list.tableView, viewFor: list.tableView.tableColumns.first, row: index) as? RecordRow)
    }

    /// The record's frame in the table's coordinates.
    func frameInTable(_ record: ExpandedRecordView, _ list: RecordListView) throws -> NSRect {
        let superview = try #require(record.superview)
        return list.tableView.convert(record.frame, from: superview)
    }

    /// Whether the record lies over its rows: from its line's row, for its rows, from where the rows' text starts.
    func isAligned(_ record: ExpandedRecordView, _ list: RecordListView) throws -> Bool {
        let rows = try #require(list.rows.expansion(ofLine: record.line)).rows
        let frame = try frameInTable(record, list)
        let first = list.tableView.rect(ofRow: list.rows.row(ofLine: record.line))
        // In the window too, which scrolling changes for both.
        let inWindow = record.convert(record.bounds, to: nil)
        let rowInWindow = list.tableView.convert(first, to: nil)
        return frame.minY == first.minY && frame.height == CGFloat(rows) * list.tableView.rowHeight
            && frame.minX == RecordRow.textStart(gutter: list.gutter)
            && inWindow.maxY == rowInWindow.maxY
    }

    // MARK: From the plan

    @Test func expandingShowsTheRecordIndentedOverFillerRows() async throws {
        let list = try await makeList()
        #expect(list.expand(line: 0))
        let record = try #require(list.expandedRecord(ofLine: 0))
        #expect(record.text == "{\n  \"a\": 1,\n  \"b\": [\n    1,\n    2\n  ]\n}")
        let rows = try #require(list.rows.expansion(ofLine: 0)).rows
        #expect(rows >= 2)
        #expect(list.numberOfRows(in: list.tableView) == 5 + rows - 1)
        #expect(list.selectedLine == 0)
        #expect(try frameInTable(record, list).minY == list.tableView.rect(ofRow: 0).minY)
        #expect(record.frame.height == CGFloat(rows) * list.tableView.rowHeight)
        // The next line's row comes after the filler rows.
        list.select(line: 1)
        #expect(list.tableView.selectedRow == rows)
    }

    @Test func invalidLinesDoNotExpand() async throws {
        let list = try await makeList()
        var problems: [Diagnostic] = []
        list.onProblem = { problems.append($0) }
        // A blank line expands as an empty record (`RecordListViewTests`).
        #expect(!list.expand(line: 3))
        #expect(problems.first?.message.hasPrefix("Line 4:") == true)
        #expect(problems.count == 1)
        #expect(list.numberOfRows(in: list.tableView) == 5)
    }

    @Test func atMostTenExpand() async throws {
        let list = try await makeList((0..<12).map { "{\"n\":\($0)}" }.joined(separator: "\n") + "\n")
        var notices: [String] = []
        list.onNotice = { notices.append($0) }
        for line in 0..<10 { #expect(list.expand(line: line)) }
        #expect(!list.expand(line: 10))
        #expect(notices == ["You can expand up to 10 records at a time. Collapse one first."])
    }

    @Test func collapsingAnUnchangedRecordChangesNothing() async throws {
        let list = try await makeList()
        var changed: [(Int, String)] = []
        list.onLineChange = { changed.append(($0, $1)) }
        list.expand(line: 0)
        #expect(list.collapse(line: 0))
        #expect(changed.isEmpty)
        #expect(list.expandedRecord(ofLine: 0) == nil)
        #expect(list.numberOfRows(in: list.tableView) == 5)
        #expect(list.tableView.numberOfRows == 5)
    }

    @Test func collapsingAChangedRecordGivesCompactJSON() async throws {
        let list = try await makeList()
        var changed: [(Int, String)] = []
        list.onLineChange = { changed.append(($0, $1)) }
        list.expand(line: 1)
        list.expandedRecord(ofLine: 1)!.text = "[\n  2,\n  3\n]"
        #expect(list.collapse(line: 1))
        #expect(changed.map(\.0) == [1])
        #expect(changed.first?.1 == "[2,3]")
    }

    @Test func anInvalidRecordStaysExpanded() async throws {
        let list = try await makeList()
        var problems: [Diagnostic] = []
        list.onProblem = { problems.append($0) }
        list.expand(line: 1)
        list.expandedRecord(ofLine: 1)!.text = "[2,"
        #expect(!list.collapse(line: 1))
        #expect(list.expandedRecord(ofLine: 1) != nil)
        #expect(problems.first?.message.hasPrefix("Line 2:") == true)
    }

    @Test func changedRecordsGiveTheirSavedLines() async throws {
        let list = try await makeList()
        list.expand(line: 0)
        list.expand(line: 1)
        list.expandedRecord(ofLine: 1)!.text = "[2,"   // invalid: saved joined
        #expect(list.expandedSavedLines() == [1: "[2,"])
    }

    @Test func theRowGrowsWithItsWholeText() async throws {
        let list = try await makeList()
        list.expand(line: 1)
        let before = list.rows.expansion(ofLine: 1)!.rows
        list.expandedRecord(ofLine: 1)!.text = "[\n" + (0..<200).map { "  \($0)," }.joined(separator: "\n") + "\n  0\n]"
        let after = list.rows.expansion(ofLine: 1)!.rows
        #expect(after > before)
        #expect(CGFloat(after) * list.tableView.rowHeight > list.scrollView.contentSize.height)
        #expect(list.tableView.numberOfRows == 5 + after - 1)
        // And shrinks again.
        list.expandedRecord(ofLine: 1)!.text = "[2]"
        #expect(list.rows.expansion(ofLine: 1)!.rows < after)
        #expect(list.tableView.numberOfRows == 5 + list.rows.expansion(ofLine: 1)!.rows - 1)
    }

    @Test func keysExpandAndCollapse() async throws {
        let list = try await makeList()
        list.select(line: 0)
        list.tableView.handle(key: .return)
        #expect(list.expandedRecord(ofLine: 0) != nil)
        list.tableView.handle(key: .left)
        #expect(list.expandedRecord(ofLine: 0) == nil)
        list.tableView.handle(key: .right)
        #expect(list.expandedRecord(ofLine: 0) != nil)
    }

    @Test func theRowsButtonIsNamedForVoiceOver() async throws {
        let list = try await makeList()
        let row = try row(list, 0)
        #expect(row.toggle.accessibilityLabel() == "Expand record on line 1")
        list.expand(line: 0)
        let expanded = try self.row(list, 0)
        #expect(expanded.toggle.accessibilityLabel() == "Collapse record on line 1")
    }

    @Test func typingHasItsOwnUndo() async throws {
        let list = try await makeList()
        list.expand(line: 1)
        let record = list.expandedRecord(ofLine: 1)!
        #expect(record.undoManager !== list.tableView.undoManager)
        #expect(record.editor.textView.delegate === record)
        #expect(record.editor.textView.undoManager === record.undoManager)
    }

    // MARK: Rows

    @Test func fillerRowsShowNothingAndVoiceOverSkipsThem() async throws {
        let list = try await makeList()
        list.expand(line: 0)
        let filler = try row(list, 1)
        #expect(filler.number.stringValue.isEmpty)
        #expect(filler.content.stringValue.isEmpty)
        #expect(filler.dot.isHidden)
        #expect(filler.toggle.isHidden)
        #expect(!filler.isAccessibilityElement())
        let own = try row(list, 0)
        #expect(own.number.stringValue == "1")
        #expect(own.isAccessibilityElement())
        let rows = list.rows.expansion(ofLine: 0)!.rows
        #expect(try row(list, rows).number.stringValue == "2")
    }

    @Test func blankLinesHaveNoToggle() async throws {
        let list = try await makeList()
        #expect(try row(list, 2).toggle.isHidden)
        #expect(!(try row(list, 1).toggle.isHidden))
    }

    @Test func theToggleExpandsAndCollapses() async throws {
        let list = try await makeList()
        let row = try row(list, 4)
        row.toggle.performClick(nil)
        #expect(list.expandedRecord(ofLine: 4) != nil)
        try self.row(list, list.rows.row(ofLine: 4)).toggle.performClick(nil)
        #expect(list.expandedRecord(ofLine: 4) == nil)
    }

    @Test func choosingAFillerRowChoosesItsRecord() async throws {
        let list = try await makeList()
        list.expand(line: 0)
        let rows = list.rows.expansion(ofLine: 0)!.rows
        list.select(line: 1)
        // Up from the next line lands on the record's row.
        let up = list.tableView(list.tableView, selectionIndexesForProposedSelection: IndexSet(integer: rows - 1))
        #expect(up == IndexSet(integer: 0))
        // Down from the record's row skips its filler rows.
        list.select(line: 0)
        let down = list.tableView(list.tableView, selectionIndexesForProposedSelection: IndexSet(integer: 1))
        #expect(down == IndexSet(integer: rows))
    }

    @Test func copyingGivesEachLineOnce() async throws {
        let list = try await makeList()
        list.expand(line: 1)
        let rows = list.rows.expansion(ofLine: 1)!.rows
        list.tableView.selectRowIndexes(IndexSet(0..<(rows + 2)), byExtendingSelection: false)
        #expect(list.copiedText() == "{\"a\":1,\"b\":[1,2]}\n[2]\n")
    }

    @Test func problemsShowOnTheLinesRow() async throws {
        let list = try await makeList()
        list.expand(line: 1)
        let rows = list.rows.expansion(ofLine: 1)!.rows
        list.problems = [3: Diagnostic(range: NSRange(location: 0, length: 1), message: "Line 4: Bad.")]
        #expect(!(try row(list, 3 + rows - 1).dot.isHidden))
        #expect(try row(list, 3).dot.isHidden)
    }

    @Test func anExpandedRecordsProblemShowsOnItsRow() async throws {
        let list = try await makeList()
        list.expand(line: 1)
        let record = list.expandedRecord(ofLine: 1)!
        record.text = "[2,"
        await list.validation(of: record)?.value
        #expect(!(try row(list, 1).dot.isHidden))
        #expect(!record.editor.controller.diagnostics.isEmpty)
        #expect(try row(list, 1).accessibilityLabel()?.contains("Line 2:") == true)
        record.text = "[2]"
        await list.validation(of: record)?.value
        #expect(try row(list, 1).dot.isHidden)
        #expect(record.editor.controller.diagnostics.isEmpty)
    }

    // MARK: Laying out

    @Test func recordsStayOverTheirRows() async throws {
        let text = (0..<60).map { "{\"n\":\($0),\"list\":[1,2,3]}" }.joined(separator: "\n") + "\n"
        let list = try await makeList(text)
        list.expand(line: 10)
        let lower = list.expandedRecord(ofLine: 10)!
        #expect(try isAligned(lower, list))
        // A record above it pushes it down.
        list.expand(line: 2)
        layOut(list)
        #expect(try isAligned(lower, list))
        #expect(try isAligned(list.expandedRecord(ofLine: 2)!, list))
        // And collapsing that one pulls it back.
        list.collapse(line: 2)
        layOut(list)
        #expect(try isAligned(lower, list))
        // A larger font makes taller rows.
        list.font = .monospacedSystemFont(ofSize: 20, weight: .regular)
        layOut(list)
        #expect(try isAligned(lower, list))
        // A wider window makes a wider record, to the table's edge.
        list.scrollView.window?.setContentSize(NSSize(width: 1200, height: 700))
        layOut(list)
        #expect(try isAligned(lower, list))
        #expect(try frameInTable(lower, list).maxX == list.tableView.bounds.maxX)
        // Scrolling moves it with its rows.
        list.select(line: 59)
        layOut(list)
        #expect(try isAligned(lower, list))
        // The find bar over the rows leaves it over its rows.
        list.showFind()
        layOut(list)
        #expect(try isAligned(lower, list))
        // Wider numbers move it right with the rows' text.
        list.updateGutter(rowCount: 100_000)
        #expect(try isAligned(lower, list))
    }

    @Test func clicksInARecordReachIt() async throws {
        let list = try await makeList()
        list.expand(line: 0)
        let record = list.expandedRecord(ofLine: 0)!
        layOut(list)
        let content = try #require(list.scrollView.window?.contentView)
        let point = record.convert(NSPoint(x: record.bounds.midX, y: record.bounds.midY), to: content.superview)
        let hit = try #require(content.hitTest(point))
        #expect(hit.isDescendant(of: record))
    }

    @Test func scrollingMovesTheRecordWithItsRows() async throws {
        let text = (0..<200).map { "{\"n\":\($0)}" }.joined(separator: "\n") + "\n"
        let list = try await makeList(text)
        list.expand(line: 3)
        let record = list.expandedRecord(ofLine: 3)!
        let before = record.convert(record.bounds, to: nil)
        list.tableView.scroll(NSPoint(x: 0, y: 40))
        layOut(list)
        let after = record.convert(record.bounds, to: nil)
        #expect(after.minY == before.minY + 40)   // the window's y goes up
        #expect(try isAligned(record, list))
    }

    @Test func expandingNearTheEndOfAMillionLinesIsQuick() async throws {
        let count = 1_000_000
        let list = try await makeList(String(repeating: "{\"n\":12}\n", count: count))
        let clock = ContinuousClock()
        let took = clock.measure { #expect(list.expand(line: count - 5)) }
        #expect(list.tableView.numberOfRows == count + list.rows.expansion(ofLine: count - 5)!.rows - 1)
        // Well under a second even on a loaded machine; the work is a few rows, not the million lines.
        #expect(took < .seconds(2))
        #expect(list.selectedLine == count - 5)
    }

    // MARK: Focus

    @Test func tabMovesIntoTheRecordAndEscapeBack() async throws {
        let list = try await makeList()
        let window = try #require(list.scrollView.window)
        list.expand(line: 1)
        window.makeFirstResponder(list.tableView)
        #expect(list.tableView.handle(key: .tab))
        let record = list.expandedRecord(ofLine: 1)!
        #expect(window.firstResponder === record.editor.textView)
        record.text = "[2,"
        record.editor.textView.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        // Invalid: it stays, with the focus.
        #expect(list.expandedRecord(ofLine: 1) != nil)
        #expect(window.firstResponder === record.editor.textView)
        record.text = "[2, 3]"
        record.editor.textView.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        #expect(list.expandedRecord(ofLine: 1) == nil)
        #expect(window.firstResponder === list.tableView)
        #expect(list.selectedLine == 1)
    }

    @Test func tabWithoutARecordIsLeftToTheWindow() async throws {
        let list = try await makeList()
        list.select(line: 0)
        #expect(!list.tableView.handle(key: .tab))
    }

    @Test func clickingInARecordSelectsItsLine() async throws {
        let list = try await makeList()
        let window = try #require(list.scrollView.window)
        list.expand(line: 0)
        list.expand(line: 1)
        let record = list.expandedRecord(ofLine: 0)!
        window.makeFirstResponder(record.editor.textView)
        #expect(list.selectedLine == 0)
    }

    // MARK: Find

    @Test func findSearchesExpandedRecords() async throws {
        let list = try await makeList()
        list.expand(line: 0)
        let record = list.expandedRecord(ofLine: 0)!
        list.showFind()
        await list.find("\"a\": 1")   // only in the indented text
        #expect(list.findBar.count.stringValue == "1 line")
        #expect(list.highlight?.line == 0)
        let range = (record.text as NSString).range(of: "\"a\": 1")
        // The caret, not a selection, which would hide the match's highlight.
        #expect(record.editor.textView.selectedRange() == NSRange(location: range.location, length: 0))
        // A match only on the record's line as it was in the file isn't one.
        await list.find("{\"a\":1")
        #expect(list.findBar.count.stringValue == "Not found")
    }

    @Test func findFollowsTypingInARecord() async throws {
        let list = try await makeList()
        list.expand(line: 1)
        list.showFind()
        await list.find("zebra")
        #expect(list.findBar.count.stringValue == "Not found")
        list.expandedRecord(ofLine: 1)!.text = "[\"zebra\"]"
        #expect(list.findBar.count.stringValue == "1 line")
        list.findNext()
        #expect(list.selectedLine == 1)
    }

    @Test func findInARecordUsesTheListsFindBar() async throws {
        let list = try await makeList()
        let window = try #require(list.scrollView.window)
        list.expand(line: 0)
        let textView = list.expandedRecord(ofLine: 0)!.editor.textView
        window.makeFirstResponder(textView)
        let item = NSMenuItem(title: "Find…", action: #selector(NSResponder.performTextFinderAction(_:)), keyEquivalent: "f")
        item.tag = NSTextFinder.Action.showFindInterface.rawValue
        #expect(textView.validateUserInterfaceItem(item))
        textView.performTextFinderAction(item)
        #expect(list.scrollView.isFindBarVisible)
        #expect(window.firstResponder === list.findBar.field.currentEditor())
    }

    /// An array of numbers, one to a line once expanded.
    func tallText(_ count: Int) -> String { "[\n" + (0..<count).map { "  \($0)," }.joined(separator: "\n") + "\n  0\n]" }

    /// Whether a range of a record's text is in sight in the list, not only in the record.
    func isInSight(_ range: NSRange, of record: ExpandedRecordView, _ list: RecordListView) throws -> Bool {
        let window = try #require(list.scrollView.window)
        let onScreen = record.editor.textView.firstRect(forCharacterRange: range, actualRange: nil)
        let rect = window.convertFromScreen(onScreen)
        let clip = list.scrollView.contentView
        let sight = clip.convert(clip.bounds, to: nil)
        return rect.height > 0 && rect.minY >= sight.minY - 1 && rect.maxY <= sight.maxY + 1
    }

    @Test func expandingATallRecordShowsItsStart() async throws {
        let list = try await makeList("[1]\n[" + (0..<200).map(String.init).joined(separator: ",") + "]\n[3]\n")
        list.expand(line: 1)
        layOut(list)
        let record = list.expandedRecord(ofLine: 1)!
        #expect(!record.scrolls)
        #expect(record.frame.height > list.scrollView.contentSize.height)
        #expect(try isInSight(NSRange(location: 0, length: 1), of: record, list))
    }

    @Test func theCaretStaysInSightInATallRecord() async throws {
        let list = try await makeList()
        list.expand(line: 1)
        let record = list.expandedRecord(ofLine: 1)!
        record.text = tallText(200)
        layOut(list)
        let textView = record.editor.textView
        list.scrollView.window?.makeFirstResponder(textView)
        let end = (textView.string as NSString).length
        textView.setSelectedRange(NSRange(location: 0, length: 0))
        textView.doCommand(by: #selector(NSResponder.moveToEndOfDocument(_:)))
        layOut(list)
        #expect(try isInSight(NSRange(location: end - 1, length: 1), of: record, list))
        for _ in 0..<60 { textView.insertNewline(nil) }
        layOut(list)
        #expect(try isInSight(NSRange(location: (textView.string as NSString).length - 1, length: 1), of: record, list))
        textView.doCommand(by: #selector(NSResponder.moveToBeginningOfDocument(_:)))
        layOut(list)
        #expect(try isInSight(NSRange(location: 0, length: 1), of: record, list))
    }

    @Test func aMatchFarDownATallRecordIsShown() async throws {
        let list = try await makeList()
        list.expand(line: 1)
        let record = list.expandedRecord(ofLine: 1)!
        record.text = tallText(200)
        layOut(list)
        let match = (record.text as NSString).range(of: "150")
        list.reveal(match, in: record)
        layOut(list)
        #expect(try isInSight(match, of: record, list))
    }

    @Test func collapsingATallRecordFromItsEndShowsItsLine() async throws {
        let numbers = "[" + (0..<200).map(String.init).joined(separator: ",") + "]"
        let list = try await makeList("[1]\n\(numbers)\n" + (0..<300).map { "[\($0)]" }.joined(separator: "\n") + "\n")
        list.expand(line: 1)
        let record = list.expandedRecord(ofLine: 1)!
        layOut(list)
        let textView = record.editor.textView
        list.scrollView.window?.makeFirstResponder(textView)
        textView.doCommand(by: #selector(NSResponder.moveToEndOfDocument(_:)))
        layOut(list)
        textView.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        layOut(list)
        #expect(list.expandedRecord(ofLine: 1) == nil)
        #expect(list.tableView.visibleRect.intersects(list.tableView.rect(ofRow: 1)))
    }

    @Test func pageKeysInATallRecordScrollTheList() async throws {
        let list = try await makeList()
        list.expand(line: 1)
        let record = list.expandedRecord(ofLine: 1)!
        record.text = tallText(200)
        layOut(list)
        let clip = list.scrollView.contentView
        let top = clip.bounds.minY
        record.editor.textView.doCommand(by: #selector(NSResponder.scrollPageDown(_:)))
        #expect(clip.bounds.minY > top + clip.bounds.height / 2)
        record.editor.textView.doCommand(by: #selector(NSResponder.scrollPageUp(_:)))
        #expect(clip.bounds.minY <= top)
    }

    @Test func aTallRecordStillScrollsSidewaysWithoutWrapping() async throws {
        let list = try await makeList()
        list.wrapsLines = false
        list.expand(line: 1)
        let record = list.expandedRecord(ofLine: 1)!
        record.text = "[\n  \"" + String(repeating: "long ", count: 400) + "\"," + tallText(200).dropFirst()
        layOut(list)
        try await Task.sleep(for: .milliseconds(100))   // the text view widens a moment later
        layOut(list)
        let scroll = try #require(record.editor.scrollView as? RecordScrollView)
        #expect(scroll.hasHorizontalScroller && !scroll.hasVerticalScroller)
        #expect(scroll.passesOn(dx: 10, dy: 1) == false)
        #expect(scroll.passesOn(dx: 1, dy: 10) == true)
        // Without the long line, there is nothing to scroll to.
        record.text = tallText(200)
        try await Task.sleep(for: .milliseconds(100))
        layOut(list)
        #expect(scroll.passesOn(dx: 10, dy: 1) == true)
    }

    @Test func onlyARecordOfMoreThanTheMostRowsScrolls() async throws {
        let list = try await makeList()
        list.expand(line: 1)
        let record = list.expandedRecord(ofLine: 1)!
        #expect(!record.scrolls)
        #expect(!record.editor.scrollView.hasVerticalScroller)
        record.text = tallText(200)
        #expect(!record.scrolls)
        #expect(!record.editor.scrollView.hasVerticalScroller)
        record.text = tallText(RecordListView.mostRecordRows * 2)
        #expect(list.rows.expansion(ofLine: 1)!.rows == RecordListView.mostRecordRows)
        #expect(record.scrolls)
        #expect(record.editor.scrollView.hasVerticalScroller)
    }

    // MARK: Undo and saving

    @Test func restoreBringsBackARecordAsItWas() async throws {
        let list = try await makeList()
        var changed: [(Int, String)] = []
        list.onLineChange = { changed.append(($0, $1)) }
        list.restore(line: 1, original: "[2]", text: "[\n  2,", isChanged: true)
        let record = try #require(list.expandedRecord(ofLine: 1))
        #expect(record.text == "[\n  2,")
        #expect(record.isChanged)
        #expect(record.original == "[2]")
        #expect(list.expandedSavedLines() == [1: "[ 2,"])
        #expect(changed.isEmpty)
        #expect(try isAligned(record, list))
    }

    @Test func restoringNeedsTheLineCollapsedAndFewerThanTenOpen() async throws {
        let list = try await makeList((0..<12).map { "[\($0)]" }.joined(separator: "\n") + "\n")
        #expect(list.canRestore(line: 0))
        list.expand(line: 0)
        #expect(!list.canRestore(line: 0))
        #expect(!list.canRestore(line: 12))
        for line in 1..<10 { list.expand(line: line) }
        #expect(!list.canRestore(line: 10))
        #expect(!list.restore(line: 10, original: "[10]", text: "[10]", isChanged: false))
    }

    @Test func collapsingComparesWithTheLineAsItIsNow() async throws {
        let list = try await makeList()
        var changed: [(Int, String)] = []
        list.onLineChange = { changed.append(($0, $1)) }
        list.expand(line: 1)
        // The line changed while its record was expanded: collapsing the unchanged record puts back its original.
        var edits = LineEdits()
        edits.replace(line: 1, with: "[9]", original: "[2]")
        list.edits = edits
        #expect(list.collapse(line: 1))
        #expect(changed.map(\.0) == [1])
        #expect(changed.first?.1 == "[2]")
    }

    @Test func recordsReportTheirChanges() async throws {
        let list = try await makeList()
        var reports = 0
        list.onRecordsChange = { reports += 1 }
        list.expand(line: 1)
        #expect(reports == 1)
        list.expandedRecord(ofLine: 1)!.text = "[3]"
        #expect(reports == 2)
        list.collapse(line: 1)
        #expect(reports == 3)
    }

    @Test func newLinesKeepExpandedRecords() async throws {
        let list = try await makeList()
        list.expand(line: 0)
        list.expand(line: 1)
        list.expandedRecord(ofLine: 1)!.text = "[3]"
        // As after a save that wrote line 1 as "[3]".
        var lines = LineList(file: try LineFile(data: Data(sample.replacingOccurrences(of: "[2]", with: "[3]").utf8)))
        lines.scanAll()
        list.replaceLines(lines, edits: LineEdits())
        let record = try #require(list.expandedRecord(ofLine: 1))
        #expect(record.original == "[3]")
        #expect(!record.isChanged)
        #expect(list.expandedSavedLines().isEmpty)
        #expect(list.expandedRecord(ofLine: 0) != nil)
        #expect(list.tableView.numberOfRows == list.rows.rowCount(lineCount: 5))
        #expect(try isAligned(record, list))
    }

    @Test func newLinesKeepTypingDoneDuringTheSave() async throws {
        let list = try await makeList()
        list.expand(line: 1)
        list.expandedRecord(ofLine: 1)!.text = "[3]"
        // The save wrote "[3]", but typing went on meanwhile.
        list.expandedRecord(ofLine: 1)!.text = "[4]"
        var lines = LineList(file: try LineFile(data: Data(sample.replacingOccurrences(of: "[2]", with: "[3]").utf8)))
        lines.scanAll()
        list.replaceLines(lines, edits: LineEdits())
        let record = try #require(list.expandedRecord(ofLine: 1))
        #expect(record.original == "[3]")
        #expect(record.isChanged)
        #expect(list.expandedSavedLines() == [1: "[4]"])
    }

    @Test func aLastLineThatIsGoneCollapsesWithoutAChange() async throws {
        let list = try await makeList("[1]\n[2]\n[3]")
        var changed: [(Int, String)] = []
        list.onLineChange = { changed.append(($0, $1)) }
        list.expand(line: 2)
        list.expand(line: 0)
        var lines = LineList(file: try LineFile(data: Data("[1]\n[2]\n".utf8)))
        lines.scanAll()
        list.replaceLines(lines, edits: LineEdits())
        #expect(list.expandedRecord(ofLine: 2) == nil)
        #expect(list.expandedRecord(ofLine: 0) != nil)
        #expect(changed.isEmpty)
        #expect(list.tableView.numberOfRows == list.rows.rowCount(lineCount: 2))
        #expect(list.expandedRecord(ofLine: 0)?.superview != nil)
    }

    @Test func closingRemovesTheRecordsAndIgnoresThemAfter() async throws {
        let list = try await makeList()
        var reports = 0
        list.onRecordsChange = { reports += 1 }
        list.expand(line: 1)
        let record = list.expandedRecord(ofLine: 1)!
        list.close()
        #expect(record.superview == nil)
        record.text = "[9]"
        record.editor.textView.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        #expect(!list.expand(line: 0))
        #expect(!list.collapse(line: 1))
        #expect(reports == 1)
    }

    // MARK: Review fixes

    @Test func anInvalidRecordStaysExpandedAfterASave() async throws {
        let list = try await makeList()
        var problems: [Diagnostic] = []
        var changed: [(Int, String)] = []
        list.onProblem = { problems.append($0) }
        list.onLineChange = { changed.append(($0, $1)) }
        list.expand(line: 1)
        list.expandedRecord(ofLine: 1)!.text = "[\n  2,"
        let saved = try #require(list.expandedSavedLines()[1])
        #expect(saved == "[ 2,")
        // As after a save that wrote the record joined.
        var lines = LineList(file: try LineFile(data: Data(sample.replacingOccurrences(of: "[2]", with: saved).utf8)))
        lines.scanAll()
        list.replaceLines(lines, edits: LineEdits())
        let record = try #require(list.expandedRecord(ofLine: 1))
        #expect(record.original == saved)
        #expect(record.isChanged)
        // Saved as it is: nothing more to save.
        #expect(list.expandedSavedLines().isEmpty)
        #expect(!list.collapse(line: 1))
        #expect(list.expandedRecord(ofLine: 1) != nil)
        #expect(problems.first?.message.hasPrefix("Line 2:") == true)
        #expect(changed.isEmpty)
    }

    @Test func theCountSaysWhenFindStoppedAtTheLimitWithRecords() async throws {
        let list = try await makeList(String(repeating: "{\"n\":1}\n", count: 5))
        list.findLimit = 3
        list.expand(line: 0)
        list.showFind()
        // Lines 0 to 2 match; the record's indented text doesn't.
        await list.find("{\"n")
        #expect(list.matches.map(\.line) == [1, 2])
        #expect(list.findBar.count.stringValue == "2+ lines")
        // Lines 0 to 2 match, the record's text too; then typing makes it not match.
        await list.find("\"n\"")
        #expect(list.findBar.count.stringValue == "3+ lines")
        list.expandedRecord(ofLine: 0)!.text = "[1]"
        #expect(list.matches.map(\.line) == [1, 2])
        #expect(list.findBar.count.stringValue == "2+ lines")
    }

    @Test func draggingIntoAFillerRowKeepsTheRecordsRow() async throws {
        let list = try await makeList()
        list.expand(line: 0)
        let rows = list.rows.expansion(ofLine: 0)!.rows
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseDragged, .leftMouseUp] {
            list.select(line: 0)
            list.currentEventType = { type }
            let chosen = list.tableView(list.tableView, selectionIndexesForProposedSelection: IndexSet([0, 1]))
            #expect(chosen == IndexSet(integer: 0), "\(type)")
        }
        // With the keyboard, down from the record's row goes to the next line.
        list.currentEventType = { .keyDown }
        list.select(line: 0)
        #expect(list.tableView(list.tableView, selectionIndexesForProposedSelection: IndexSet(integer: 1)) == IndexSet(integer: rows))
    }

    @Test func copyingAChangedRecordGivesItsSavedLine() async throws {
        let list = try await makeList()
        list.expand(line: 1)
        list.expandedRecord(ofLine: 1)!.text = "[\n  2,\n  3\n]"
        let rows = list.rows.expansion(ofLine: 1)!.rows
        list.tableView.selectRowIndexes(IndexSet(integer: 1), byExtendingSelection: false)
        #expect(list.copiedText() == "[2,3]")
        list.tableView.selectRowIndexes(IndexSet(0..<(rows + 2)), byExtendingSelection: false)
        #expect(list.copiedText() == "{\"a\":1,\"b\":[1,2]}\n[2,3]\n")
        // Invalid: joined, as it would be saved.
        list.expandedRecord(ofLine: 1)!.text = "[\n  2,"
        list.tableView.selectRowIndexes(IndexSet(integer: 1), byExtendingSelection: false)
        #expect(list.copiedText() == "[ 2,")
    }

    /// A record of about 150 KB, as one line.
    static let bigRecord = "{" + (0..<4000).map { "\"key\($0)\":[\($0),{\"x\":\"some text here\"}]" }.joined(separator: ",") + "}"

    static func median(_ times: [Duration]) -> Duration { times.sorted()[times.count / 2] }

    @Test func typingInABigRecordIsAboutAsQuickAsInAnEditor() async throws {
        #expect(Self.bigRecord.utf8.count > 140_000)
        let list = try await makeList(Self.bigRecord + "\n[1]\n")
        #expect(list.expand(line: 0))
        let record = try #require(list.expandedRecord(ofLine: 0))
        let clock = ContinuousClock()
        func keystrokes(_ textView: NSTextView) -> Duration {
            var times: [Duration] = []
            for i in 0..<8 {
                let took = clock.measure { textView.insertText("x", replacementRange: NSRange(location: 5 + i, length: 0)) }
                if i > 0 { times.append(took) }   // the first lays out what's in sight
            }
            return Self.median(times)
        }
        let inList = keystrokes(record.editor.textView)
        // The same text in a plain editor, measured the same way.
        writingToolsOffForTesting = true
        let editor = EditorView(text: record.text, grammar: JSONLLanguage().grammar)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 600), styleMask: [.titled],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = editor.scrollView
        windows.append(window)
        window.layoutIfNeeded()
        let plain = keystrokes(editor.textView)
        print("Keystroke in a \(Self.bigRecord.utf8.count)-byte record: \(inList) in the list, \(plain) in an editor")
        // A few times an editor's at most, or 30 ms, whichever is more, so a loaded machine doesn't fail it.
        #expect(inList < max(.milliseconds(30), plain * 4))
    }

    @Test func checkingWaitsForAPauseInTyping() async throws {
        let list = try await makeList()
        list.expand(line: 1)
        let record = list.expandedRecord(ofLine: 1)!
        #expect(record.text == "[\n  2\n]")
        record.editor.textView.insertText(",", replacementRange: NSRange(location: 5, length: 0))
        // Not checked yet while typing goes on.
        #expect(record.problem == nil)
        await list.validation(of: record)?.value
        #expect(record.problem?.message.hasPrefix("Line 2:") == true)
        #expect(!(try row(list, 1).dot.isHidden))
        // Collapsing checks at once.
        var problems: [Diagnostic] = []
        list.onProblem = { problems.append($0) }
        record.editor.textView.insertText("9", replacementRange: NSRange(location: 6, length: 0))
        #expect(record.text == "[\n  2,9\n]")
        #expect(list.collapse(line: 1))
        #expect(problems.isEmpty)
    }

    @Test func liveResizingFitsTheRecordsWhenItEnds() async throws {
        let long = String(repeating: "word ", count: 30)
        let list = try await makeList("{\"text\":\"\(long)\"}\n[1]\n")
        list.expand(line: 0)
        let record = list.expandedRecord(ofLine: 0)!
        let before = list.rows.expansion(ofLine: 0)!.rows
        let window = try #require(list.scrollView.window)
        list.tableView.viewWillStartLiveResize()
        window.setContentSize(NSSize(width: 300, height: 600))
        layOut(list)
        // While resizing, the record follows the width, keeping its rows.
        #expect(list.rows.expansion(ofLine: 0)!.rows == before)
        #expect(try frameInTable(record, list).maxX == 300)
        list.tableView.viewDidEndLiveResize()
        #expect(list.rows.expansion(ofLine: 0)!.rows > before)
        #expect(try isAligned(record, list))
    }

    @Test func foldingInARecordResizesIt() async throws {
        let list = try await makeList("{\"a\":1,\"b\":[1,2,3,4,5,6,7,8,9,10]}\n[1]\n")
        list.expand(line: 0)
        let record = list.expandedRecord(ofLine: 0)!
        let before = list.rows.expansion(ofLine: 0)!.rows
        let controller = record.editor.controller
        #expect(controller.state.fold(atLine: 2) != nil)
        record.editor.gutter.needsDisplay = false
        controller.toggle(line: 2)
        let folded = list.rows.expansion(ofLine: 0)!.rows
        #expect(folded < before)
        #expect(list.tableView.numberOfRows == 2 + folded - 1)
        #expect(try isAligned(record, list))
        // The gutter still hears of it.
        #expect(record.editor.gutter.needsDisplay)
        controller.toggle(line: 2)
        #expect(list.rows.expansion(ofLine: 0)!.rows == before)
    }

    @Test func aCollapsedRecordLetsGoOfItsTextView() async throws {
        let list = try await makeList()
        list.expand(line: 1)
        let record = list.expandedRecord(ofLine: 1)!
        record.editor.textView.insertText("9", replacementRange: NSRange(location: 4, length: 0))
        #expect(record.undoManager?.canUndo == true)
        #expect(list.collapse(line: 1))
        #expect(record.editor.textView.delegate == nil)
        #expect(record.undoManager?.canUndo == false)
    }

    @Test func returnOnAnExpandedLineMovesIntoItsRecord() async throws {
        let list = try await makeList()
        let window = try #require(list.scrollView.window)
        list.expand(line: 1)
        window.makeFirstResponder(list.tableView)
        list.select(line: 1)
        #expect(list.tableView.handle(key: .return))
        #expect(window.firstResponder === list.expandedRecord(ofLine: 1)!.editor.textView)
    }

    @Test func theChevronsAreShared() async throws {
        let list = try await makeList()
        list.expand(line: 0)
        #expect(try row(list, 0).toggle.image === RecordRow.expandedImage)
        #expect(try row(list, list.rows.row(ofLine: 1)).toggle.image === RecordRow.collapsedImage)
    }
}
