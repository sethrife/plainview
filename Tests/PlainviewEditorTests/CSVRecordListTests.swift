import AppKit
import Testing
import CSVBundle
import PlainviewKit
@testable import PlainviewEditor

/// The record list in row mode: CSV rows, which may span several file lines.
@MainActor @Suite(.serialized) final class CSVRecordListTests {
    private var lists: [RecordListView] = []
    private var windows: [NSWindow] = []

    isolated deinit {
        for list in lists { list.close() }
        for window in windows { window.close() }
    }

    /// A list of CSV rows, as the app makes it: the CSV scanner, tokenizer and expander, and the header's labels for
    /// the rows after it. Not scanned yet.
    func unscannedCSVList(_ text: String, bundle: CSVLanguage = .csv) throws -> RecordListView {
        let scanner = try #require(bundle.recordFinder?.rowScanner)
        let list = RecordListView(lines: LineList(file: try LineFile(data: Data(text.utf8)), scanner: scanner),
                                  grammar: nil, font: .monospacedSystemFont(ofSize: 13, weight: .regular))
        list.tokenizer = bundle.tokenizer
        let expander = try #require(bundle.recordExpander)
        list.expander = expander
        list.recordContext = { [weak list] line in
            guard let list, line > 0 else { return .none }
            return expander.context(forHeader: list.edits.text(ofLine: 0, in: list.lines))
        }
        // The window's part: a collapse changes the document.
        list.onLineChange = { [weak list] line, text in
            guard let list else { return }
            var edits = list.edits
            edits.set(line: line, to: text, mayHoldLineBreaks: true)
            list.edits = edits
        }
        lists.append(list)
        writingToolsOffForTesting = true
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 600), styleMask: [.titled, .resizable],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = list.scrollView
        window.layoutIfNeeded()
        windows.append(window)
        return list
    }

    func csvList(_ text: String, bundle: CSVLanguage = .csv) async throws -> RecordListView {
        let list = try unscannedCSVList(text, bundle: bundle)
        #expect(await scanned(list))
        return list
    }

    func scanned(_ list: RecordListView, tries: Int = 2000) async -> Bool {
        for _ in 0..<tries {
            if list.lines.isComplete { return true }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return false
    }

    func row(_ list: RecordListView, _ index: Int) throws -> RecordRow {
        try #require(list.tableView(list.tableView, viewFor: list.tableView.tableColumns.first, row: index) as? RecordRow)
    }

    func color(_ list: RecordListView, row index: Int, at location: Int) throws -> NSColor? {
        try row(list, index).content.attributedStringValue.attribute(.foregroundColor, at: location, effectiveRange: nil)
            as? NSColor
    }

    // MARK: Line numbers

    @Test func csvRowsShowTheFileLineTheyStartOn() async throws {
        // Rows start on lines 1, 2 and 4.
        let list = try await csvList("a,b\n1,\"x\ny\"\n2,z\n")
        #expect(list.lineCount == 3)
        #expect(try (0..<3).map { try row(list, $0).number.stringValue } == ["1", "2", "4"])
        #expect(try row(list, 2).accessibilityLabel() == "Line 4: 2,z")
        #expect(try row(list, 2).toggle.accessibilityLabel() == "Expand record on line 4")
        #expect(list.fileLine(ofLine: 2) == 3)
        #expect(list.line(containingFileLine: 2) == 1)
    }

    @Test func lineNumbersFollowChangedRows() async throws {
        let list = try await csvList("a,b\n1,2\n3,4\n")
        var edits = list.edits
        edits.set(line: 0, to: "\"a\r\nb\",c", mayHoldLineBreaks: true)
        list.edits = edits
        #expect(try (0..<3).map { try row(list, $0).number.stringValue } == ["1", "3", "4"])
        list.select(fileLine: 2)
        #expect(list.selectedLine == 1)
    }

    @Test func theGutterFitsTheLargestFileLine() async throws {
        // Three rows, the last starting on line 1,003.
        let list = try await csvList("a\n\"" + String(repeating: "\n", count: 1000) + "\"\nb\n")
        #expect(list.lineCount == 3)
        #expect(try row(list, 2).number.stringValue == "1003")
        #expect(list.gutter == RecordRow.gutter(forRowCount: 1003))
        #expect(list.gutter > RecordRow.gutter(forRowCount: 3))
    }

    @Test func rowsLongerThanOneScanAreFoundWhole() async throws {
        // Quoted values with line breaks across the end of the first scan.
        let row = "1,\"a\nb\",c\n"
        let count = LineFile.chunkSize / row.utf8.count + 1000
        let list = try unscannedCSVList("h1,h2,h3\n" + String(repeating: row, count: count) + "end,\"x\ny\",z")
        #expect(await scanned(list, tries: 4000))
        #expect(list.lineCount == count + 2)
        #expect(list.rowTextForTesting(count + 1) == "end,\"x↵y\",z")
        #expect(list.fileLine(ofLine: count + 1) == 1 + 2 * count)
        #expect(try self.row(list, count + 1).number.stringValue == "\(2 + 2 * count)")
    }

    @Test func aRowLongerThanAChunkIsFoundWhole() async throws {
        // Longer than two scans, with 900 line breaks inside quotes.
        let long = "1," + String(repeating: "x", count: LineFile.chunkSize * 2) + ",\""
            + String(repeating: "ab\n", count: 900) + "\""
        let list = try unscannedCSVList("h\n" + long + "\n2,z\n")
        #expect(await scanned(list, tries: 4000))
        #expect(list.lineCount == 3)
        #expect(list.fileLine(ofLine: 2) == 902)
        list.select(fileLine: 500)
        #expect(list.selectedLine == 1)
    }

    @Test func theGutterWidensWhenAnEditAddsLines() async throws {
        // 999 rows on 999 lines; row 1 gains a line break, so the last row starts on line 1,000.
        let list = try await csvList("a\n" + (1..<999).map { "\($0)\n" }.joined())
        #expect(list.lineCount == 999)
        #expect(list.gutter == RecordRow.gutter(forRowCount: 999))
        var edits = list.edits
        edits.set(line: 1, to: "\"1\n1\"", mayHoldLineBreaks: true)
        list.edits = edits
        #expect(list.fileLine(ofLine: 998) == 999)
        #expect(list.gutter == RecordRow.gutter(forRowCount: 1000))
    }

    @Test func newLinesWhileScanningReplaceTheScan() async throws {
        let row = "1,\"a\nb\",c\n"
        let count = LineFile.chunkSize / row.utf8.count * 3
        let list = try unscannedCSVList("h1,h2,h3\n" + String(repeating: row, count: count))
        try await Task.sleep(for: .milliseconds(1))
        let other = LineList(file: try LineFile(data: Data(("x,y\n" + String(repeating: row, count: count / 2)).utf8)),
                             scanner: list.lines.scanner)
        list.replaceLines(other, edits: LineEdits())
        #expect(await scanned(list, tries: 4000))
        try await Task.sleep(for: .milliseconds(50))
        #expect(list.lineCount == count / 2 + 1)
        #expect(list.fileLine(ofLine: count / 2) == 1 + 2 * (count / 2 - 1))
    }

    // MARK: Text

    @Test func lineBreaksInsideARowShowAsReturnArrows() async throws {
        let list = try await csvList("a,b\n1,\"x\r\ny\"\n2,\"p\rq\nr\"\n")
        let shown = list.rowTextForTesting(1)
        // The same length, so ranges still line up.
        #expect(shown.utf16.count == "1,\"x\r\ny\"".utf16.count)
        #expect(shown == "1,\"x\u{200B}↵y\"")
        #expect(list.rowTextForTesting(2) == "2,\"p↵q↵r\"")
        #expect(try color(list, row: 1, at: 5) == TokenColors.color(for: .comment))
    }

    @Test func voiceOverReadsLineBreaksAsSpaces() async throws {
        let list = try await csvList("a,b\n1,\"x\r\ny\"\n2,\"p\rq\nr\"\n3,\"↵\"\n")
        #expect(try row(list, 1).accessibilityLabel() == "Line 2: 1,\"x y\"")
        #expect(try row(list, 2).accessibilityLabel() == "Line 4: 2,\"p q r\"")
        // An arrow in the text is read as it is.
        #expect(try row(list, 3).accessibilityLabel() == "Line 7: 3,\"↵\"")
    }

    @Test func copyingRowsCopiesTheirBytes() async throws {
        let list = try await csvList("a,b\r\n1,\"x\r\ny\"\r\n2,z\r\n")
        list.select(lines: IndexSet(0..<3))
        #expect(list.copiedText() == "a,b\r\n1,\"x\r\ny\"\r\n2,z")
    }

    @Test func csvRowsAreColoredByTheTokenizer() async throws {
        let list = try await csvList("name,age\nAda,36\n")
        #expect(try color(list, row: 0, at: 0) == TokenColors.color(for: .key))
        #expect(try color(list, row: 1, at: 4) == TokenColors.color(for: .number))
        #expect(try color(list, row: 1, at: 0) == NSColor.textColor)
    }

    @Test func aNewTokenizerColorsRowsAgain() async throws {
        let list = try await csvList("name,age\nAda,36\n")
        list.tokenizer = CSVLanguage.csv.configured(separator: ",", firstRowIsHeader: false).tokenizer
        #expect(try color(list, row: 0, at: 0) == NSColor.textColor)
    }

    // MARK: Go to Line

    @Test func goToLineFindsTheRowHoldingIt() async throws {
        let list = try await csvList("a,b\n1,\"x\ny\"\n2,z\n")
        list.select(fileLine: 2)   // line 3 is inside row 1
        #expect(list.selectedLine == 1)
        list.select(fileLine: 3)
        #expect(list.selectedLine == 2)
        list.select(fileLine: 99)   // past the end: the last row
        #expect(list.selectedLine == 2)
    }

    @Test func goToALineNotScannedYetWaitsForIt() async throws {
        let list = try unscannedCSVList("a,b\n1,\"x\ny\"\n2,z\n3,w\n")
        var waiting: [Int?] = []
        list.onPendingLineChange = { waiting.append($0) }
        list.select(fileLine: 4)
        #expect(list.selectedLine == nil)
        #expect(list.pendingLine == 4)   // the line asked for, as Go to Line shows it
        #expect(await scanned(list))
        try await Task.sleep(for: .milliseconds(20))
        #expect(list.selectedLine == 3)
        #expect(waiting == [4, nil])
    }

    // MARK: Expanded rows

    @Test func expandedCSVRowsAreLabeledByTheHeader() async throws {
        let list = try await csvList("name,age\nAda,36\n")
        #expect(list.expand(line: 1))
        #expect(list.expandedRecord(ofLine: 1)?.editor.textView.string == "name: Ada\nage:  36")
        #expect(list.expandedRecord(ofLine: 1)?.accessibilityLabel() == "Record on line 2")
    }

    @Test func expandedRowsAreColoredByTheTokenizer() async throws {
        let list = try await csvList("name,age\nAda,36\n")
        #expect(list.expand(line: 1))
        let record = try #require(list.expandedRecord(ofLine: 1))
        func color(of string: String) throws -> NSColor? {
            let textView = record.editor.textView
            let text = textView.string as NSString
            let target = text.range(of: string)
            let storage = try #require(textView.textContentStorage)
            let paragraph = text.paragraphRange(for: target)
            let display = record.editor.controller.textContentStorage(storage, textParagraphWith: paragraph)
            return display?.attributedString.attribute(.foregroundColor, at: target.location - paragraph.location,
                                                       effectiveRange: nil) as? NSColor
        }
        #expect(try color(of: "age:") == TokenColors.color(for: .key))
        #expect(try color(of: "36") == TokenColors.color(for: .number))
    }

    @Test func editingTheHeaderRelabelsRowsExpandedAfterIt() async throws {
        let list = try await csvList("name,age\nAda,36\n")
        var headerChanges = 0
        list.onHeaderChanged = { headerChanges += 1 }
        #expect(list.expand(line: 0))
        let header = try #require(list.expandedRecord(ofLine: 0))
        #expect(header.text == "1: name\n2: age")
        header.text = "1: name\n2: years"
        #expect(list.collapse(line: 0))
        #expect(list.edits.text(ofLine: 0, in: list.lines) == "name,years")
        #expect(headerChanges == 1)
        #expect(list.expand(line: 1))
        #expect(list.expandedRecord(ofLine: 1)?.text == "name:  Ada\nyears: 36")
    }

    @Test func theHeaderChangesWhenTheScanFindsIt() async throws {
        let list = try unscannedCSVList("name,age\nAda,36\n")
        var headerChanges = 0
        list.onHeaderChanged = { headerChanges += 1 }
        #expect(await scanned(list))
        try await Task.sleep(for: .milliseconds(20))
        #expect(headerChanges == 1)
    }

    @Test func theHeaderChangesWhenItsRowGoesOrNewLinesComeIn() async throws {
        let list = try await csvList("name,age\nAda,36\nBo,7\n")
        var headerChanges = 0
        list.onHeaderChanged = { headerChanges += 1 }
        var edits = list.edits
        edits.set(line: 2, to: "Cy,8")
        list.edits = edits
        #expect(headerChanges == 0)
        edits.delete(1..<2)
        list.move(LineMove(removed: [1..<2]), edits: edits)
        #expect(headerChanges == 0)
        edits.delete(0..<1)
        list.move(LineMove(removed: [0..<1]), edits: edits)
        #expect(headerChanges == 1)
        var lines = LineList(file: try LineFile(data: Data("Cy,8\n".utf8)), scanner: list.lines.scanner)
        lines.scanAll()
        list.replaceLines(lines, edits: LineEdits())
        #expect(headerChanges == 2)
    }

    @Test func aChangedValueGetsTheFilesLineBreakAndOthersKeepTheirs() async throws {
        // A CRLF file whose first value holds a bare LF.
        let list = try await csvList("a,b,c\r\n\"x\ny\",1,2\r\n")
        var changes: [String] = []
        let apply = list.onLineChange
        list.onLineChange = { changes.append($1); apply?($0, $1) }
        #expect(list.expand(line: 1))
        let record = try #require(list.expandedRecord(ofLine: 1))
        #expect(record.text == "a: x\n   y\nb: 1\nc: 2")
        record.text = "a: x\n   y\nb: 1\nc: \"p\n   q\""
        #expect(list.collapse(line: 1))
        #expect(changes == ["\"x\ny\",1,\"p\r\nq\""])
        #expect(list.rowTextForTesting(1) == "\"x↵y\",1,\"p\u{200B}↵q\"")
        #expect(try row(list, 1).number.stringValue == "2")
    }

    @Test func expandedRowsCheckAndCollapseWithTheirContext() async throws {
        let list = try await csvList("name,age\nAda,36\n")
        #expect(list.expand(line: 1))
        let record = try #require(list.expandedRecord(ofLine: 1))
        record.text = "name: Ada\nyears: 36"
        try #require(list.validation(of: record)).cancel()
        #expect(list.expandedSavedLines() == [1: "name: Ada years: 36"])   // invalid: joined, as for JSONL
        #expect(!list.collapse(line: 1))
        record.text = "name: Bea\nage:  36"
        #expect(list.expandedSavedLines() == [1: "Bea,36"])
        #expect(list.collapse(line: 1))
        #expect(list.edits.text(ofLine: 1, in: list.lines) == "Bea,36")
    }

    @Test func onlyEmptyCSVRowsAreBlank() async throws {
        let list = try await csvList("a\n\n \nb\n")
        #expect(try row(list, 1).toggle.isHidden)
        #expect(try !row(list, 2).toggle.isHidden)   // a field of one space
    }

    @Test func problemsNameFileLines() async throws {
        let list = try await csvList("a,b\n1,\"x\ny\"\n2,z\n3,\"w")
        var problems: [Diagnostic] = []
        list.onProblem = { problems.append($0) }
        #expect(!list.expand(line: 3))   // the quote is never closed
        #expect(problems.first?.message.hasPrefix("Line 5: ") == true)
        #expect(list.expand(line: 2))
        let record = try #require(list.expandedRecord(ofLine: 2))
        record.text = "a: 2\nc: z"
        #expect(!list.collapse(line: 2))
        #expect(problems.last?.message.hasPrefix("Line 4: ") == true)
        await list.validation(of: record)?.value
        #expect(record.problem?.message.hasPrefix("Line 4: ") == true)
    }

    // MARK: Rows deleted and added

    @Test func problemsAndRecordsMoveWithTheirRowsFileLines() async throws {
        let list = try await csvList("a,b\n1,\"x\ny\"\n2,z\n3,w\n")
        list.problems = [1: Diagnostic(range: NSRange(), message: "Line 3: Inside"),
                         2: Diagnostic(range: NSRange(), message: "Line 4: Bad")]
        #expect(list.expand(line: 3))
        let record = try #require(list.expandedRecord(ofLine: 3))
        #expect(record.accessibilityLabel() == "Record on line 5")
        record.problem = Diagnostic(range: NSRange(), message: "Line 5: Odd")
        var edits = list.edits
        edits.delete(0..<1)
        list.move(LineMove(removed: [0..<1]), edits: edits)
        #expect(list.problems[0]?.message == "Line 2: Inside")
        #expect(list.problems[1]?.message == "Line 3: Bad")
        #expect(record.line == 2 && record.accessibilityLabel() == "Record on line 4")
        #expect(record.problem?.message == "Line 4: Odd")
        // A row whose number stays moves in the file when rows before it gain lines.
        edits.insert(["\"p\nq\",r"], at: 0, mayHoldLineBreaks: true)
        edits.delete(1..<2)
        list.move(LineMove(removed: [0..<1], inserted: [0..<1]), edits: edits)
        #expect(list.problems[1]?.message == "Line 3: Bad")
        #expect(record.accessibilityLabel() == "Record on line 4")
        #expect(try row(list, 1).number.stringValue == "3")
    }

    @Test func aRecordIsRenamedWhenRowsBeforeItChange() async throws {
        let list = try await csvList("a,b\n1,2\n3,4\n")
        #expect(list.expand(line: 2))
        let record = try #require(list.expandedRecord(ofLine: 2))
        var edits = list.edits
        edits.set(line: 1, to: "\"1\n1\",2", mayHoldLineBreaks: true)
        list.edits = edits
        #expect(record.accessibilityLabel() == "Record on line 4")
        #expect(try row(list, 2).number.stringValue == "4")
    }

    @Test func problemsFollowAnEditThatAddsLines() async throws {
        let list = try await csvList("a,b\n1,2\n3,4\n")
        list.problems = [2: Diagnostic(range: NSRange(), message: "Line 3: Bad")]
        var edits = list.edits
        edits.set(line: 1, to: "\"1\n1\",2", mayHoldLineBreaks: true)
        list.edits = edits
        #expect(try row(list, 2).number.stringValue == "4")
        #expect(list.problems[2]?.message == "Line 4: Bad")
        #expect(try row(list, 2).accessibilityLabel() == "Line 4: 3,4. Line 4: Bad")
    }
}
