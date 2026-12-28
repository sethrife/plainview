import AppKit
import Testing
import PlainviewEditor
import PlainviewKit
@testable import PlainviewApp

extension AppTests {
    /// Large CSV and TSV files in the record list: one row per CSV row, which may span several file lines.
    @MainActor @Suite(.serialized) final class LargeCSVTests {
        let folder = FileManager.default.temporaryDirectory
            .appending(path: "plainview-large-csv-\(UUID().uuidString)").resolvingSymlinksInPath()
        /// Enough rows of about 95 bytes to pass the 5 MB limit, the header included.
        static let rowCount = DocumentWindowController.largeFileLimit / 95 + 100

        init() throws {
            _ = testController
            AppSettings.shared.disabledBundles = []
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }

        /// Every document a test opened, closed when it ends so no window or background work outlives it.
        private var documents: [Document] = []

        isolated deinit {
            for document in documents { document.close() }
            try? FileManager.default.removeItem(at: folder)
        }

        static let pad = String(repeating: "x", count: 90)

        /// Row `n` (from 1) of two fields, about 95 bytes.
        static func row(_ n: Int, separator: String = ",") -> String { "\(n)\(separator)" + pad }

        /// The header `id,note`, then rows 1 onwards, with `changes` in place of the rows they name (0 is the header),
        /// each followed by `ending`.
        static func contents(_ changes: [Int: String] = [:], ending: String = "\n", separator: String = ",") -> String {
            joined(rows(changes, separator: separator), ending: ending)
        }

        /// The rows of `contents(_:ending:separator:)`.
        static func rows(_ changes: [Int: String] = [:], separator: String = ",") -> [String] {
            var rows = ["id\(separator)note"] + (1..<rowCount).map { row($0, separator: separator) }
            for (index, text) in changes { rows[index] = text }
            return rows
        }

        /// Rows, each followed by `ending`.
        static func joined(_ rows: [String], ending: String = "\n") -> String { rows.map { $0 + ending }.joined() }

        func write(_ data: Data, name: String) throws -> Document {
            let url = folder.appending(path: name)
            try data.write(to: url)
            let document = try Document(contentsOf: url, ofType: "public.data")
            testController.addDocument(document)
            documents.append(document)
            return document
        }

        func open(_ data: Data, name: String) throws -> (Document, DocumentWindowController) {
            let document = try write(data, name: name)
            document.makeWindowControllers()
            let window = try #require(document.windowControllers.first as? DocumentWindowController)
            return (document, window)
        }

        func open(_ text: String = LargeCSVTests.contents(), name: String = "big.csv") throws
            -> (Document, DocumentWindowController) {
            try open(Data(text.utf8), name: name)
        }

        func waitUntil(_ condition: () -> Bool) async -> Bool {
            for _ in 0..<1000 {
                if condition() { return true }
                try? await Task.sleep(for: .milliseconds(10))
            }
            return false
        }

        func list(_ window: DocumentWindowController) async throws -> RecordListView {
            let list = try #require(window.surface as? RecordListView)
            #expect(await waitUntil { list.lines.isComplete })
            return list
        }

        /// The list, once scanned and checked.
        func checked(_ window: DocumentWindowController) async throws -> RecordListView {
            let list = try await list(window)
            #expect(await waitUntil { !window.status.isChecking })
            return list
        }

        /// Ends the current event, which closes the undo manager's group.
        func endEvent() { RunLoop.current.run(until: Date()) }

        func saved(_ document: Document) async {
            await withCheckedContinuation { done in document.saveNow { done.resume() } }
        }

        func fileText(_ document: Document) throws -> String {
            try String(contentsOf: try #require(document.fileURL), encoding: .utf8)
        }

        /// A row of the list as the document has it now.
        func text(_ list: RecordListView, _ line: Int) -> String { list.edits.text(ofLine: line, in: list.lines) }

        // MARK: Opening

        @Test func largeCSVAndTSVFilesOpenAsTheList() async throws {
            let (_, window) = try open()
            let list = try await list(window)
            #expect(list.lineCount == Self.rowCount)
            #expect(window.status.typeID == "csv")
            #expect(window.status.separator == ",")
            #expect(!window.status.isLarge)
            #expect(list.tokenizer != nil)
            #expect(window.isAvailable(#selector(DocumentWindowController.chooseSeparator(_:))))
            #expect(window.isAvailable(#selector(DocumentWindowController.chooseOtherSeparator(_:))))
            #expect(window.isAvailable(#selector(DocumentWindowController.toggleFirstRowIsHeader(_:))))
            #expect(window.isAvailable(#selector(DocumentWindowController.convertSeparator(_:))))
            #expect(window.isAvailable(#selector(DocumentWindowController.formatDocument(_:))))

            let (_, tsv) = try open(Self.contents(separator: "\t"), name: "big.tsv")
            let tsvList = try await self.list(tsv)
            #expect(tsv.status.typeID == "tsv")
            #expect(tsv.status.separator == "\t")
            #expect(tsvList.lineCount == Self.rowCount)

            let (_, wide) = try open(try #require(Self.contents().data(using: .utf16)), name: "wide.csv")
            #expect(wide.surface is LargeTextView)
            #expect(wide.status.isLarge)
            #expect(wide.status.separator == nil)
        }

        @Test func aSemicolonFileIsGuessedFromItsStart() async throws {
            let (document, window) = try open(Self.contents([3: "3;\"a;b\nc\""], separator: ";"), name: "semi.csv")
            let list = try await checked(window)
            #expect(window.status.separator == ";")
            #expect(document.bundle?.separatorChoice?.separator == ";")
            // The quote opens a field only after a semicolon: row 3 is one row of two lines.
            #expect(list.lineCount == Self.rowCount)
            #expect(text(list, 3) == "3;\"a;b\nc\"")
            #expect(window.status.totalProblems == 0)
        }

        @Test func rowsWithLineBreaksAreOneRowAndProblemsNameFileLines() async throws {
            let (_, window) = try open(Self.contents([3: "3,\"two\nlines\"", 4: "short"]))
            let list = try await checked(window)
            #expect(list.lineCount == Self.rowCount)
            #expect(list.fileLine(ofLine: 4) == 5)
            #expect(window.status.totalProblems == 1)
            #expect(list.problems[4]?.message == "Line 6: Row has 1 field; the header has 2.")
            #expect(window.status.diagnostics?.map(\.message) == ["Line 6: Row has 1 field; the header has 2."])
        }

        // MARK: Editing rows

        @Test func expandEditAndSaveWritesOnlyThatRow() async throws {
            let (document, window) = try open(Self.contents([2: "2,\"a\nb\""], ending: "\r\n"), name: "crlf.csv")
            let list = try await checked(window)
            window.expandRecord(line: 5)
            endEvent()
            let record = try #require(list.expandedRecord(ofLine: 5))
            #expect(record.text == "id:   5\nnote: " + Self.pad)
            record.text = "id:   5\nnote: first\n      second"
            window.collapseRecord(line: 5)
            endEvent()
            #expect(document.lineEdits.replacement(ofLine: 5) == "5,\"first\r\nsecond\"")
            await saved(document)
            // The new line break is CRLF, the file's; the quoted LF in row 2 stays as it was.
            #expect(try fileText(document) == Self.contents([2: "2,\"a\nb\"", 5: "5,\"first\r\nsecond\""], ending: "\r\n"))
            #expect(list.lineCount == Self.rowCount)
            #expect(list.fileLine(ofLine: 6) == 8)
            #expect(await waitUntil { !window.status.isChecking })
            #expect(window.status.totalProblems == 0)
        }

        @Test func aRowHoldingALineBreakSavesWhileExpandedAndItsCollapseUndoes() async throws {
            let (document, window) = try open(Self.contents([2: "2,\"a\nb\""]), name: "breaks.csv")
            let list = try await checked(window)
            window.expandRecord(line: 2)
            endEvent()
            let record = try #require(list.expandedRecord(ofLine: 2))
            #expect(record.text == "id:   2\nnote: a\n      b")
            record.text = "id:   22\nnote: a\n      b"
            // Saved while expanded: the row's saved text holds a line break.
            await saved(document)
            #expect(try fileText(document) == Self.contents([2: "22,\"a\nb\""]))
            record.text = "id:   22\nnote: a\n      c"
            window.collapseRecord(line: 2)
            endEvent()
            #expect(text(list, 2) == "22,\"a\nc\"")
            document.undoManager?.undo()   // Collapse Record
            endEvent()
            #expect(list.expandedRecord(ofLine: 2)?.text == "id:   22\nnote: a\n      c")
            #expect(text(list, 2) == "22,\"a\nb\"")
            document.undoManager?.redo()
            endEvent()
            #expect(text(list, 2) == "22,\"a\nc\"")
            await saved(document)
            #expect(try fileText(document) == Self.contents([2: "22,\"a\nc\""]))
        }

        @Test func problemsFollowTheirFileLinesAfterAnEditAddsLines() async throws {
            let (document, window) = try open(Self.contents([10: "short"]), name: "moves.csv")
            let list = try await checked(window)
            #expect(list.problems[10]?.message == "Line 11: Row has 1 field; the header has 2.")
            window.expandRecord(line: 3)
            endEvent()
            try #require(list.expandedRecord(ofLine: 3)).text = "id:   3\nnote: one\n      two\n      three"
            window.collapseRecord(line: 3)
            endEvent()
            #expect(document.lineEdits.replacement(ofLine: 3) == "3,\"one\ntwo\nthree\"")
            #expect(list.problems[10]?.message == "Line 13: Row has 1 field; the header has 2.")
            #expect(window.status.diagnostics?.map(\.message) == ["Line 13: Row has 1 field; the header has 2."])
            // Deleting the row moves them back.
            window.deleteLines([3])
            endEvent()
            #expect(list.problems[9]?.message == "Line 10: Row has 1 field; the header has 2.")
            #expect(window.status.diagnostics?.map(\.message) == ["Line 10: Row has 1 field; the header has 2."])
            window.showFirstProblemForTesting()
            #expect(list.selectedLine == 9)
        }

        @Test func aCheckThatStartedBeforeAnEditNamesTheLinesAsTheyAreNow() async throws {
            let (document, window) = try open(Self.contents([5000: "short"]), name: "late.csv")
            let list = try await checked(window)
            let lines = try #require(document.lines)
            // The result of a check of the file as it was.
            let old = LineChecker(expander: try #require(window.typeBundle?.recordExpander)).check(lines, header: { _ in
                RecordContext(labels: ["id", "note"])
            })
            #expect(old.problems.map(\.diagnostic.message) == ["Line 5001: Row has 1 field; the header has 2."])
            // A row before the problem gains two lines.
            window.lineChanged(3, to: "3,\"a\nb\nc\"")
            #expect(window.status.diagnostics?.map(\.message) == ["Line 5003: Row has 1 field; the header has 2."])
            #expect(list.problems[5000]?.message == "Line 5003: Row has 1 field; the header has 2.")
            // The check that started before the edit comes back late.
            window.showForTesting(old, checked: LineDocument(lines: lines))
            #expect(window.status.diagnostics?.map(\.message) == ["Line 5003: Row has 1 field; the header has 2."])
            #expect(list.problems[5000]?.message == "Line 5003: Row has 1 field; the header has 2.")
        }

        @Test func deleteAndAddRecordBelow() async throws {
            let (document, window) = try open(Self.contents([3: "3,\"two\nlines\""]), name: "rows.csv")
            let list = try await checked(window)
            window.deleteLines([3])
            endEvent()
            #expect(list.lineCount == Self.rowCount - 1)
            #expect(text(list, 3) == Self.row(4))
            #expect(document.undoManager?.undoActionName == "Delete Record")
            document.undoManager?.undo()
            endEvent()
            #expect(text(list, 3) == "3,\"two\nlines\"")
            #expect(document.lineEdits.isEmpty)
            document.undoManager?.redo()
            endEvent()
            await saved(document)
            var rows = Self.rows([3: "3,\"two\nlines\""])
            rows.remove(at: 3)
            #expect(try fileText(document) == Self.joined(rows))

            list.select(line: 1)
            window.addRecordBelow(nil)
            endEvent()
            #expect(text(list, 2) == ",")
            #expect(list.expandedRecord(ofLine: 2)?.text == "id:\nnote:")
            #expect(document.undoManager?.undoActionName == "Add Record")
            // Left empty, it collapses to separators only.
            window.collapseRecord(line: 2)
            endEvent()
            #expect(text(list, 2) == ",")
            await saved(document)
            rows.insert(",", at: 2)
            #expect(try fileText(document) == Self.joined(rows))
        }

        @Test func addRecordBelowWithoutAHeaderAddsRowZerosFields() async throws {
            let (document, window) = try open(Self.contents([0: "a,b,c"]), name: "noheader.csv")
            let list = try await checked(window)
            window.toggleFirstRowIsHeader(nil)
            endEvent()
            #expect(document.bundle?.separatorChoice?.firstRowIsHeader == false)
            list.select(line: 4)
            window.addRecordBelow(nil)
            endEvent()
            #expect(text(list, 5) == ",,")
            #expect(list.expandedRecord(ofLine: 5)?.text == "1:\n2:\n3:")
        }

        @Test func aRecordTypedWithALineBreakInAnAddedRowSaves() async throws {
            let (document, window) = try open(name: "added.csv")
            let list = try await checked(window)
            list.select(line: 1)
            window.addRecordBelow(nil)
            endEvent()
            try #require(list.expandedRecord(ofLine: 2)).text = "id:   new\nnote: line one\n      line two"
            await saved(document)
            var rows = Self.rows()
            rows.insert("new,\"line one\nline two\"", at: 2)
            #expect(try fileText(document) == Self.joined(rows))
        }

        // MARK: Format and Convert

        @Test func formatAndConvertRunInTheBackground() async throws {
            let original = Self.contents([1: "\"1\",\"one\"", 2: "", 3: "\"3\",\"a\nb\""], ending: "\r\n")
            let (document, window) = try open(original, name: "format.csv")
            let list = try await checked(window)
            await window.format()
            endEvent()
            #expect(document.undoManager?.undoActionName == "Format")
            #expect(list.lineCount == Self.rowCount - 1)
            #expect(text(list, 1) == "1,one")
            #expect(text(list, 2) == "3,\"a\nb\"")
            await saved(document)
            var rows = Self.rows([1: "1,one", 3: "3,\"a\nb\""])
            rows.remove(at: 2)
            let formatted = Self.joined(rows, ending: "\r\n")
            #expect(try fileText(document) == formatted)
            document.undoManager?.undo()
            endEvent()
            #expect(text(list, 1) == "\"1\",\"one\"")
            await saved(document)
            #expect(try fileText(document) == original)
            document.undoManager?.redo()
            endEvent()
            await saved(document)
            #expect(try fileText(document) == formatted)

            await window.convertSeparator(to: ";")
            endEvent()
            #expect(window.status.separator == ";")
            #expect(document.bundle?.separatorChoice?.separator == ";")
            #expect(document.undoManager?.undoActionName == "Convert Separator")
            #expect(text(list, 1) == "1;one")
            #expect(text(list, 2) == "3;\"a\nb\"")
            #expect(list.lineCount == Self.rowCount - 1)
            // The new separator is kept on the file with the rows written with it, not before.
            #expect(Document.readSeparatorSettings(from: try #require(document.fileURL))?.separator == nil)
            await saved(document)
            #expect(try fileText(document) == formatted.replacingOccurrences(of: ",", with: ";"))
            #expect(Document.readSeparatorSettings(from: try #require(document.fileURL))?.separator == ";")
            document.undoManager?.undo()
            endEvent()
            #expect(window.status.separator == ",")
            #expect(text(list, 1) == "1,one")
            #expect(list.lineCount == Self.rowCount - 1)
            #expect(Document.readSeparatorSettings(from: try #require(document.fileURL))?.separator == ";")
            await saved(document)
            #expect(try fileText(document) == formatted)
            #expect(Document.readSeparatorSettings(from: try #require(document.fileURL))?.separator == nil)
            document.undoManager?.redo()
            endEvent()
            #expect(window.status.separator == ";")
            #expect(text(list, 1) == "1;one")
        }

        @Test func formatKeepsEachRowsOwnLineEnding() async throws {
            func joined(_ rows: [String]) -> String {
                rows.enumerated().map { $0.element + ($0.offset == 2 || $0.offset == 4 ? "\n" : "\r\n") }.joined()
            }
            let original = joined(Self.rows([1: "\"1\",\"one\"", 4: "\"4\",\"a\r\nb\""]))
            let (document, window) = try open(original, name: "endings.csv")
            _ = try await checked(window)
            await window.format()
            endEvent()
            await saved(document)
            #expect(try fileText(document) == joined(Self.rows([1: "1,one", 4: "4,\"a\r\nb\""])))
        }

        @Test func convertStopsAtAnUnclosedQuote() async throws {
            let (document, window) = try open(Self.contents([3: "3,\"a\nb\"", 7: "7,\"never"]), name: "convertstop.csv")
            let list = try await checked(window)
            await window.convertSeparator(to: ";")
            endEvent()
            #expect(window.status.separator == ",")
            #expect(document.lineEdits.isEmpty)
            #expect(list.selectedLine == 7)
            #expect(document.problem == .notice("Line 9: This quote is never closed."))
            #expect(Document.readSeparatorSettings(from: try #require(document.fileURL)) == nil)
        }

        @Test func convertKeepsUnsavedChangesAndExpandedRecords() async throws {
            let (document, window) = try open(name: "convertchanges.csv")
            let list = try await checked(window)
            window.lineChanged(2, to: "2,changed")
            window.expandRecord(line: 4)
            endEvent()
            try #require(list.expandedRecord(ofLine: 4)).text = "id:   4\nnote: typed"
            await window.convertSeparator(to: ";")
            endEvent()
            #expect(window.status.separator == ";")
            #expect(list.expandedLines.isEmpty)
            #expect(text(list, 2) == "2;changed")
            #expect(text(list, 4) == "4;typed")
            await saved(document)
            #expect(try fileText(document) == Self.contents([2: "2;changed", 4: "4;typed"], separator: ";"))
            document.undoManager?.undo()
            endEvent()
            #expect(window.status.separator == ",")
            #expect(text(list, 2) == "2,changed")
            #expect(text(list, 4) == "4,typed")
            await saved(document)
            #expect(try fileText(document) == Self.contents([2: "2,changed", 4: "4,typed"]))
        }

        @Test func formatStopsAtAnUnclosedQuote() async throws {
            let (document, window) = try open(Self.contents([3: "3,\"a\nb\"", 7: "7,\"never"]), name: "unclosed.csv")
            let list = try await checked(window)
            await window.format()
            endEvent()
            #expect(document.lineEdits.isEmpty)
            #expect(list.selectedLine == 7)
            #expect(document.problem == .notice("Line 9: This quote is never closed."))
        }

        // MARK: Separators and the header

        @Test func changingTheSeparatorRescansTheFile() async throws {
            let (document, window) = try open(Self.contents([3: "3;\"a\nb\""]), name: "sep.csv")
            let list = try await checked(window)
            // With commas, the quote isn't at a field's start: two rows.
            #expect(list.lineCount == Self.rowCount + 1)
            window.setSeparator(";")
            endEvent()
            #expect(window.status.separator == ";")
            let rescanned = try await self.list(window)
            #expect(rescanned === list)
            #expect(list.lineCount == Self.rowCount)
            #expect(text(list, 3) == "3;\"a\nb\"")
            #expect(document.lines?.scanner != nil)
            #expect(document.undoManager?.undoActionName == "Change Separator")
            #expect(!document.hasUnautosavedChanges)
            document.undoManager?.undo()
            endEvent()
            #expect(window.status.separator == ",")
            #expect(await waitUntil { list.lines.isComplete })
            #expect(list.lineCount == Self.rowCount + 1)
            #expect(text(list, 3) == "3;\"a")
            #expect(!document.hasUnautosavedChanges)
            await window.undoNoticeCheckForTesting?.value
            #expect(document.problem == nil)
            document.undoManager?.redo()
            endEvent()
            #expect(await waitUntil { list.lines.isComplete })
            #expect(window.status.separator == ";")
            #expect(list.lineCount == Self.rowCount)
        }

        @Test func changingTheSeparatorWithAnUnsavedChangeSavesItFirst() async throws {
            let (document, window) = try open(Self.contents([3: "3;\"a\nb\""]), name: "unsaved.csv")
            let list = try await checked(window)
            window.expandRecord(line: 1)
            endEvent()
            try #require(list.expandedRecord(ofLine: 1)).text = "id:   1\nnote: changed"
            #expect(document.hasUnautosavedChanges)
            window.setSeparator(";")
            #expect(await waitUntil { window.status.separator == ";" })
            #expect(await waitUntil { list.lines.isComplete && list.lineCount == Self.rowCount })
            #expect(try fileText(document) == Self.contents([1: "1,changed", 3: "3;\"a\nb\""]))
            #expect(list.expandedLines.isEmpty)
            #expect(!document.hasUnautosavedChanges)
            #expect(text(list, 1) == "1,changed")
            #expect(await waitUntil { !window.status.isChecking })
            // Read with semicolons, the header is one field, and so is every row but row 3.
            #expect(list.problems[3]?.message == "Line 4: Row has 2 fields; the header has 1.")
            #expect(list.problems[1] == nil)
            document.undoManager?.undo()
            endEvent()
            #expect(window.status.separator == ",")
            #expect(await waitUntil { list.lines.isComplete })
            #expect(list.lineCount == Self.rowCount + 1)
            #expect(text(list, 1) == "1,changed")
        }

        @Test func undoingASeparatorChangeAfterChangesNotUndoneSaysItTakesThemOut() async throws {
            let (document, window) = try open(name: "notice.csv")
            let list = try await checked(window)
            window.setSeparator(";")
            endEvent()
            _ = try await self.list(window)
            window.expandRecord(line: 2)
            endEvent()
            // Read with semicolons, the header is one field.
            try #require(list.expandedRecord(ofLine: 2)).text = "id,note: typed"
            document.undoManager?.undo()   // Expand Record: what was typed stays in the row
            endEvent()
            #expect(text(list, 2) == "typed")
            document.undoManager?.undo()   // Change Separator
            endEvent()
            #expect(window.status.separator == ",")
            #expect(text(list, 2) == Self.row(2))
            await window.undoNoticeCheckForTesting?.value
            #expect(document.problem == .notice("Undoing Change Separator also removed changes made after it. "
                                                + "Choose Redo to bring them back."))
            document.undoManager?.redo()
            endEvent()
            #expect(window.status.separator == ";")
            #expect(text(list, 2) == "typed")
        }

        @Test func choosingTSVRescansTheFile() async throws {
            let (document, window) = try open(Self.contents([3: "3\t\"a\nb\""]), name: "type.csv")
            let list = try await checked(window)
            #expect(list.lineCount == Self.rowCount + 1)
            window.expandRecord(line: 6)
            endEvent()
            // Row 6: with commas, row 3 is two rows.
            try #require(list.expandedRecord(ofLine: 6)).text = "id:   5\nnote: changed"
            window.collapseRecord(line: 6)
            endEvent()
            // Unsaved: saved first, then the type changes.
            document.chooseType("tsv")
            #expect(await waitUntil { window.status.separator == "\t" })
            #expect(await waitUntil { list.lines.isComplete && list.lineCount == Self.rowCount })
            #expect(window.surface === list)
            #expect(try fileText(document) == Self.contents([3: "3\t\"a\nb\"", 5: "5,changed"]))
            #expect(document.undoManager?.undoActionName == "Change File Type")
            #expect(text(list, 5) == "5,changed")
            // Undo puts back CSV and the rows it found, and the steps before it work on their own rows.
            document.undoManager?.undo()
            endEvent()
            #expect(window.status.typeID == "csv")
            #expect(window.status.separator == ",")
            #expect(await waitUntil { list.lines.isComplete && list.lineCount == Self.rowCount + 1 })
            #expect(text(list, 6) == "5,changed")
            #expect(document.undoManager?.undoActionName == "Collapse Record")
            document.undoManager?.undo()
            endEvent()
            #expect(text(list, 6) == Self.row(5))
            #expect(list.expandedRecord(ofLine: 6)?.text == "id:   5\nnote: changed")
            document.undoManager?.redo()   // Collapse Record
            endEvent()
            document.undoManager?.redo()   // Change File Type
            endEvent()
            #expect(window.status.typeID == "tsv")
            #expect(await waitUntil { list.lines.isComplete && list.lineCount == Self.rowCount })
            #expect(text(list, 5) == "5,changed")
            await saved(document)
            #expect(try fileText(document) == Self.contents([3: "3\t\"a\nb\"", 5: "5,changed"]))
        }

        @Test func choosingCSVForALargeJSONLFileIsOneUndoStep() async throws {
            func record(_ n: Int) -> String { "{ \"id\": \(n), \"pad\": \"" + Self.pad + "\" }" }
            let count = DocumentWindowController.largeFileLimit / 100 + 100
            // A quote at a field's start in CSV, closed on the next line: one CSV row of two lines.
            var records = (0..<count).map(record)
            records[3] = "\"a"
            records[4] = "b\""
            let (document, window) = try open(records.joined(separator: "\n") + "\n", name: "rows.jsonl")
            let list = try await checked(window)
            #expect(list.lineCount == count)
            document.chooseType("csv")
            #expect(await waitUntil { list.lines.isComplete && list.lineCount == count - 1 })
            #expect(list.lines.scanner != nil)
            #expect(document.undoManager?.undoActionName == "Change File Type")
            document.undoManager?.undo()
            endEvent()
            #expect(window.status.typeID == "jsonl")
            #expect(await waitUntil { list.lines.isComplete && list.lineCount == count })
            #expect(list.lines.scanner == nil)
            #expect(text(list, 3) == "\"a")
        }

        @Test func rowsFoundAgainForAnotherExtensionClearUndo() async throws {
            let (document, window) = try open(Self.contents([3: "3\t\"a\nb\""]), name: "renamed.csv")
            let list = try await checked(window)
            // Row 6 is file row 5: with commas, row 3 is two rows.
            window.lineChanged(6, to: "5,changed")
            #expect(document.undoManager?.canUndo == false)   // a collapse's line change alone is no step
            window.expandRecord(line: 7)
            endEvent()
            #expect(document.undoManager?.canUndo == true)
            try #require(list.expandedRecord(ofLine: 7)).text = "id:   6\nnote: typed"
            // Another program renames the file: rows are found as TSV finds them once the changes are saved, and
            // until then the list keeps reading them as CSV.
            let url = try #require(document.fileURL)
            let renamed = url.deletingPathExtension().appendingPathExtension("tsv")
            try FileManager.default.moveItem(at: url, to: renamed)
            document.fileURL = renamed
            #expect(window.status.typeID == "tsv")
            #expect(document.lines.map { !$0.scansAlike(LineList(file: $0.file, scanner: document.rowScanner)) } == true)
            #expect(list.lineCount == Self.rowCount + 1)
            window.expandRecord(line: 8)
            endEvent()
            #expect(list.expandedRecord(ofLine: 8)?.text == "id:   7\nnote: " + Self.pad)
            #expect(await waitUntil { list.lines.isComplete && list.lineCount == Self.rowCount })
            #expect(try fileText(document) == Self.contents([3: "3\t\"a\nb\"", 5: "5,changed", 6: "6,typed"]))
            #expect(document.undoManager?.canUndo == false)
            #expect(document.problem == .notice("Undo isn't available because the file's rows were found again for its "
                                                + "new type."))
        }

        @Test func turningOffTheHeaderRechecksAndRelabels() async throws {
            let (document, window) = try open(Self.contents([4: "4,five,six"]), name: "header.csv")
            let list = try await checked(window)
            #expect(window.status.totalProblems == 1)
            window.expandRecord(line: 2)
            endEvent()
            #expect(list.expandedRecord(ofLine: 2)?.text == "id:   2\nnote: " + Self.pad)
            window.toggleFirstRowIsHeader(nil)
            endEvent()
            #expect(document.bundle?.separatorChoice?.firstRowIsHeader == false)
            // Expanded rows collapse first.
            #expect(list.expandedLines.isEmpty)
            #expect(await waitUntil { !window.status.isChecking && window.status.totalProblems == 0 })
            #expect(list.problems.isEmpty)
            window.expandRecord(line: 4)
            endEvent()
            #expect(list.expandedRecord(ofLine: 4)?.text == "1: 4\n2: five\n3: six")
            window.collapseRecord(line: 4)
            endEvent()
            document.undoManager?.undo()   // Collapse Record
            document.undoManager?.undo()   // Expand Record
            document.undoManager?.undo()   // First Row Is Header
            endEvent()
            #expect(document.bundle?.separatorChoice?.firstRowIsHeader == true)
            #expect(list.expandedRecord(ofLine: 2) != nil)
            #expect(await waitUntil { !window.status.isChecking && window.status.totalProblems == 1 })
        }

        @Test func editingTheHeaderRelabelsAndRechecks() async throws {
            let (_, window) = try open(name: "relabel.csv")
            let list = try await checked(window)
            #expect(window.status.totalProblems == 0)
            window.lineChanged(0, to: "key,value,extra")
            #expect(await waitUntil { !window.status.isChecking && window.status.totalProblems == Self.rowCount - 1 })
            #expect(list.problems[1]?.message == "Line 2: Row has 2 fields; the header has 3.")
            window.expandRecord(line: 1)
            endEvent()
            #expect(list.expandedRecord(ofLine: 1)?.text == "key:   1\nvalue: " + Self.pad)
        }

        // MARK: Going to a line

        @Test func goToLineGoesToTheRowHoldingTheLine() async throws {
            let (_, window) = try open(Self.contents([3: "3,\"a\nb\nc\""]), name: "goto.csv")
            let list = try await list(window)
            window.go(toLine: 5)   // the third line of row 3
            #expect(list.selectedLine == 3)
            #expect(window.status.line == 4)
            window.go(toLine: 7)
            #expect(list.selectedLine == 4)
            #expect(window.status.line == 7)
            #expect(window.window?.firstResponder === list.tableView)
        }

        @Test func aProblemFromCollapsingNamesItsFileLineAndSelectsItsRow() async throws {
            let (_, window) = try open(Self.contents([3: "3,\"a\nb\nc\""]), name: "collapse.csv")
            let list = try await checked(window)
            window.expandRecord(line: 6)
            endEvent()
            try #require(list.expandedRecord(ofLine: 6)).text = "wrong: 6"
            list.select(line: 1)
            window.collapseRecord(line: 6)
            endEvent()
            #expect(list.expandedRecord(ofLine: 6) != nil)
            #expect(list.selectedLine == 6)
        }

        // MARK: Saving

        @Test func aSaveThatClosesAnUnclosedQuoteScansTheFileAgain() async throws {
            let (document, window) = try open(Self.contents([5: "5,\"abc", 6: "6,def", 10: "short"]), name: "rescan.csv")
            let list = try await checked(window)
            #expect(list.lineCount == Self.rowCount)
            #expect(list.problems[5]?.severity == .error)
            window.expandRecord(line: 20)
            endEvent()
            #expect(document.undoManager?.canUndo == true)
            document.replaceLine(6, with: "6,de\"f")
            list.edits = document.lineEdits
            await saved(document)
            // The quote now closes in row 6: rows 5 and 6 are one row.
            #expect(document.lines?.count == Self.rowCount - 1)
            #expect(await waitUntil { list.lines.isComplete })
            #expect(list.lineCount == Self.rowCount - 1)
            #expect(text(list, 5) == "5,\"abc\n6,de\"f")
            #expect(text(list, 6) == Self.row(7))
            #expect(list.fileLine(ofLine: 6) == 7)
            // The expanded record moved with its row; undo, whose steps name rows by number, is cleared.
            #expect(list.expandedLines == [19])
            #expect(list.expandedRecord(ofLine: 19)?.original == Self.row(20))
            #expect(document.undoManager?.canUndo == false)
            #expect(document.problem == .notice("Undo isn't available because saving changed where rows end, as a quote "
                                                + "now opens or closes elsewhere."))
            // Every row checked again: the quote now closes, and row 10 is row 9.
            #expect(await waitUntil { !window.status.isChecking })
            #expect(window.lineProblems.map { "\($0.line) \($0.diagnostic.message)" }
                    == ["5 Line 7: Text after a closing quote is kept as part of the value.",
                        "9 Line 11: Row has 1 field; the header has 2."])
            #expect(!document.hasUnautosavedChanges)
        }

        // MARK: JSONL

        @Test func aLargeJSONLFileIsUnchanged() async throws {
            func record(_ n: Int) -> String { "{ \"id\": \(n), \"pad\": \"" + Self.pad + "\" }" }
            let count = DocumentWindowController.largeFileLimit / 100 + 100
            let contents = (0..<count).map(record).joined(separator: "\n") + "\n"
            let (document, window) = try open(contents, name: "big.jsonl")
            let list = try await checked(window)
            #expect(list.lines.scanner == nil)
            #expect(window.status.separator == nil)
            #expect(list.lineCount == count)
            #expect(window.status.totalProblems == 0)
            window.go(toLine: 10)
            #expect(list.selectedLine == 9)
            document.replaceLine(3, with: "{\"id\":3}")
            list.edits = document.lineEdits
            await saved(document)
            #expect(try fileText(document).components(separatedBy: "\n")[3] == "{\"id\":3}")
            await window.format()
            endEvent()
            #expect(text(list, 0) == "{\"id\":0,\"pad\":\"" + Self.pad + "\"}")
            list.select(line: 1)
            window.addRecordBelow(nil)
            endEvent()
            #expect(list.expandedRecord(ofLine: 2)?.text == "")
        }
    }
}
