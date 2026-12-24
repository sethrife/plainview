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
}
