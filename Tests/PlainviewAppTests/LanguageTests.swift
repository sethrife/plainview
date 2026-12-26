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

        /// Every document `open` opened, closed when the test ends so no window or background work outlives it.
        private var documents: [Document] = []

        isolated deinit {
            for document in documents { document.close() }
            try? FileManager.default.removeItem(at: folder)
        }

        func open(_ contents: String, name: String = "a.json") throws -> (Document, DocumentWindowController) {
            let url = folder.appending(path: name)
            try Data(contents.utf8).write(to: url)
            let document = try Document(contentsOf: url, ofType: "public.data")
            testController.addDocument(document)
            documents.append(document)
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
            #expect(view.items.map(\.title)
                == ["Command Palette…", "", "Collapse All", "Expand All", "", "Expand Record", "Collapse Record", "Add Record Below",
                    "", "Separator", "First Row Is Header", "Convert Separator To…", "", "Stop"])
            let separators = try #require(view.items.first { $0.title == "Separator" }?.submenu)
            #expect(separators.items.map(\.title) == ["Comma", "Semicolon", "Tab", "Pipe", "", "Other…"])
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

        func expandSecondLine(_ window: DocumentWindowController) {
            let textView = window.surface.textView
            textView.setSelectedRange(NSRange(location: (textView.string as NSString).range(of: "\n").location + 1, length: 0))
            window.expandRecord(nil)
        }

        @Test func goToLineMovesTheCaretInTheEditor() throws {
            let (_, window) = try open("[1]\n[2]\n[3]\n", name: "a.jsonl")
            window.go(toLine: 3)
            #expect(window.surface.textView.selectedRange().location == 8)
            #expect(window.status.position?.line == 3)
            window.go(toLine: 99)   // past the end: the last line
            #expect(window.surface.textView.selectedRange().location == 12)
        }

        @Test func goToLineCountsFileLinesPastExpandedRecords() throws {
            let (_, window) = try open("[1]\n{\"b\": 2}\n[3]\n", name: "a.jsonl")
            expandSecondLine(window)
            window.go(toLine: 3)
            #expect(window.status.position?.line == 3)
            #expect(window.surface.textView.selectedRange().location == (window.surface.textView.string as NSString).range(of: "[3]").location)
        }

        @Test func goToLineCountsFileLinesPastSeveralExpandedRecords() throws {
            let (_, window) = try open("{\"a\": 1}\n[2]\n{\"b\": 2}\n[4]\n{\"c\": 3}\n[6]\n", name: "a.jsonl")
            let textView = window.surface.textView
            // The last first, so the earlier records are where they were.
            for key in ["\"c\"", "\"b\"", "\"a\""] {
                let at = (textView.string as NSString).range(of: key).location - 1
                textView.setSelectedRange(NSRange(location: at, length: 0))
                window.expandRecord(nil)
            }
            #expect(window.recordEditor?.records.records.count == 3)
            let text = textView.string as NSString
            for (line, expected) in [(2, "[2]"), (4, "[4]"), (6, "[6]")] {
                window.go(toLine: line)
                #expect(textView.selectedRange().location == text.range(of: expected).location, "line \(line)")
                #expect(window.status.position?.line == line)
            }
            for (line, key) in [(1, "\"a\""), (3, "\"b\""), (5, "\"c\"")] {
                window.go(toLine: line)
                let record = text.range(of: "{", options: .backwards, range: NSRange(location: 0, length: text.range(of: key).location))
                #expect(textView.selectedRange().location == record.location, "line \(line)")
                #expect(window.status.position?.line == line)
            }
            window.go(toLine: 99)
            #expect(textView.selectedRange().location == text.length)
        }

        @Test func jsonlFilesOpenAsJSONL() throws {
            #expect(try open("[1]\n", name: "a.jsonl").1.status.typeID == "jsonl")
            #expect(try open("[1]\n", name: "b.ndjson").1.status.typeID == "jsonl")
            #expect(try open("[1]\n", name: "c.jsonl").1.isAvailable(#selector(DocumentWindowController.expandRecord(_:))))
            #expect(try !open("[1]\n").1.isAvailable(#selector(DocumentWindowController.expandRecord(_:))))
        }

        @Test func csvAndTSVFilesOpenWithTheirTypes() throws {
            #expect(try open("a,b\n", name: "a.csv").1.status.typeID == "csv")
            #expect(try open("a\tb\n", name: "b.tsv").1.status.typeID == "tsv")
            #expect(try open("a\tb\n", name: "c.tab").1.status.typeID == "tsv")
        }

        @Test func aSemicolonCSVIsReadWithSemicolons() throws {
            let (document, window) = try open("a;b\n1;2\n", name: "semi.csv")
            #expect(window.status.separator == ";")
            #expect(document.bundle?.separatorChoice?.separator == ";")
            #expect(window.status.diagnostics?.isEmpty != false)
        }

        @Test func theChosenSeparatorIsRememberedWithTheFile() throws {
            let (document, window) = try open("a,b\n1,2\n", name: "pipe.csv")
            window.setSeparator("|")
            #expect(window.status.separator == "|")
            let url = try #require(document.fileURL)
            #expect(Document.readSeparatorSettings(from: url)?.separator == "|")
            let reopened = try Document(contentsOf: url, ofType: "public.data")
            #expect(reopened.bundle?.separatorChoice?.separator == "|")
        }

        @Test func turningOffTheHeaderIsRememberedAndUndone() throws {
            let (document, window) = try open("a,b\n1,2\n", name: "header.csv")
            window.toggleFirstRowIsHeader(nil)
            #expect(document.bundle?.separatorChoice?.firstRowIsHeader == false)
            #expect(Document.readSeparatorSettings(from: try #require(document.fileURL))?.firstRowIsHeader == false)
            window.surface.textView.undoManager?.undo()
            #expect(document.bundle?.separatorChoice?.firstRowIsHeader == true)
        }

        @Test func changingTheSeparatorCollapsesExpandedRowsFirst() throws {
            let (_, window) = try open("a,b\n1,2\n", name: "collapse.csv")
            window.recordEditor?.toggle(line: 1)
            #expect(window.surface.textView.string == "a,b\na: 1\nb: 2\n")
            window.setSeparator(";")
            #expect(window.surface.textView.string == "a,b\n1,2\n")
            #expect(window.recordEditor?.records.isEmpty == true)
        }

        @Test func expandedRowsSaveAsRows() throws {
            let (document, window) = try open("id,name\n1,\"Ada\"\n", name: "save.csv")
            window.recordEditor?.toggle(line: 1)
            #expect(window.surface.textView.string == "id,name\nid:   1\nname: Ada\n")
            #expect(document.textSource?() == "id,name\n1,\"Ada\"\n")
        }

        @Test func convertingTheSeparatorIsOneUndoStep() async throws {
            let (_, window) = try open("a,\"b;c\"\n1,2\n", name: "convert.csv")
            await window.convertSeparator(to: ";")
            #expect(window.surface.textView.string == "a;\"b;c\"\n1;2\n")
            #expect(window.status.separator == ";")
            window.surface.textView.undoManager?.undo()
            #expect(window.surface.textView.string == "a,\"b;c\"\n1,2\n")
            #expect(window.status.separator == ",")
        }

        @Test func convertingTextWithoutSeparatorsStillChangesTheSeparator() async throws {
            let (_, window) = try open("a\n1\n", name: "column.csv")
            await window.convertSeparator(to: ";")
            #expect(window.surface.textView.string == "a\n1\n")
            #expect(window.status.separator == ";")
            window.surface.textView.undoManager?.undo()
            #expect(window.status.separator == ",")
        }

        @Test func theSettingsSurviveASave() async throws {
            let (document, window) = try open("a,b\n1,2\n", name: "saved.csv")
            window.setSeparator(";")
            window.surface.textView.insertText("x", replacementRange: NSRange(location: 0, length: 0))
            await withCheckedContinuation { done in document.saveNow { done.resume() } }
            let url = try #require(document.fileURL)
            #expect(try String(contentsOf: url, encoding: .utf8) == "xa,b\n1,2\n")
            #expect(Document.readSeparatorSettings(from: url)?.separator == ";")
        }

        @Test func formatRewritesCSV() async throws {
            let (_, window) = try open("\"a\",\"b\"\n\n1,2\n", name: "format.csv")
            await window.format()
            #expect(window.surface.textView.string == "a,b\n1,2\n")
        }

        @Test func largeCSVFilesKeepTheSimplifiedViewForNow() throws {
            let row = String(repeating: "x", count: 99) + "\n"
            let (_, window) = try open("h\n" + String(repeating: row, count: 52_000), name: "large.csv")
            #expect(window.status.isLarge)
            #expect(window.status.separator == nil)
        }

        @Test func otherSeparatorsAreOneCharacter() {
            #expect(SeparatorSheet.separator(from: "#") == "#")
            #expect(SeparatorSheet.separator(from: "") == nil)
            #expect(SeparatorSheet.separator(from: "ab") == nil)
            #expect(SeparatorSheet.separator(from: "\"") == nil)
            #expect(SeparatorSheet.separator(from: "😀") == nil)
            #expect(SeparatorSheet.separator(from: "\r") == nil)
            #expect(SeparatorSheet.separator(from: "\n") == nil)
        }

        @Test func expandedRecordsSaveAsOneLine() async throws {
            let (document, window) = try open("{\"a\":1}\n{\"b\": 2}\n", name: "a.jsonl")
            let textView = window.surface.textView
            expandSecondLine(window)
            #expect(textView.string == "{\"a\":1}\n{\n    \"b\": 2\n}\n")
            #expect(document.text == "{\"a\":1}\n{\"b\": 2}\n")
            textView.insertText("0", replacementRange: NSRange(location: (textView.string as NSString).range(of: "2").location + 1, length: 0))
            #expect(document.text == "{\"a\":1}\n{\"b\":20}\n")
            await withCheckedContinuation { done in document.saveNow { done.resume() } }
            #expect(try Data(contentsOf: try #require(document.fileURL)) == Data("{\"a\":1}\n{\"b\":20}\n".utf8))
        }

        @Test func theStatusBarShowsFileLines() throws {
            let (_, window) = try open("[1]\n{\"b\": 2}\n[3]", name: "a.jsonl")
            expandSecondLine(window)
            let textView = window.surface.textView
            textView.setSelectedRange(NSRange(location: (textView.string as NSString).range(of: "[3]").location, length: 0))
            #expect(window.status.position?.line == 3)
        }

        @Test func formatCollapsesRecordsFirst() async throws {
            let (document, window) = try open("{\"a\":1}\n{\"b\": 2}\n", name: "a.jsonl")
            expandSecondLine(window)
            await window.format()
            #expect(window.surface.textView.string == "{\"a\":1}\n{\"b\":2}\n")
            #expect(window.recordEditor?.records.isEmpty == true)
            document.undoManager?.undo()
            #expect(window.surface.textView.string == "{\"a\":1}\n{\n    \"b\": 2\n}\n")
            #expect(window.recordEditor?.records.records.count == 1)
        }

        @Test func formatWithAnInvalidExpandedRecordChangesNothing() async throws {
            let (_, window) = try open("{\"a\":1}\n{\"b\": 2}\n", name: "a.jsonl")
            expandSecondLine(window)
            let textView = window.surface.textView
            textView.insertText("x", replacementRange: NSRange(location: (textView.string as NSString).range(of: "2").location + 1, length: 0))
            let before = textView.string
            await window.format()
            #expect(textView.string == before)
            #expect(window.status.diagnostics?.count == 1)
        }

        @Test func problemsPointIntoTheEditor() async throws {
            let (_, window) = try open("{\"a\":1}\n{\"b\": 2}\n{c}\n", name: "a.jsonl")
            expandSecondLine(window)
            let location = (window.surface.textView.string as NSString).range(of: "{c}").location + 1
            #expect(await waitUntil { window.status.diagnostics?.map(\.range.location) == [location] })
        }

        @Test func collapseAllCollapsesRecords() throws {
            let (_, window) = try open("{\"a\":1}\n{\"b\": 2}\n", name: "a.jsonl")
            expandSecondLine(window)
            window.collapseAll(nil)
            #expect(window.surface.textView.string == "{\"a\":1}\n{\"b\": 2}\n")
        }

        @Test func reloadingCollapsesRecords() async throws {
            let (document, window) = try open("{\"a\":1}\n{\"b\": 2}\n", name: "a.jsonl")
            expandSecondLine(window)
            await withCheckedContinuation { done in document.saveNow { done.resume() } }
            try await Task.sleep(for: .milliseconds(50))
            try Data("[1]\n[2]\n".utf8).write(to: try #require(document.fileURL))
            document.checkDisk()
            #expect(window.surface.textView.string == "[1]\n[2]\n")
            #expect(window.recordEditor?.records.isEmpty == true)
        }

        @Test func changingTheTypeCollapsesRecords() throws {
            let (document, window) = try open("{\"a\":1}\n{\"b\": 2}\n", name: "a.jsonl")
            expandSecondLine(window)
            document.chooseType(Document.plainTextID)
            #expect(window.surface.textView.string == "{\"a\":1}\n{\"b\": 2}\n")
            #expect(window.recordEditor?.records.isEmpty == true)
        }

        @Test func theLimitIsShownAsANotice() throws {
            let (document, window) = try open((0...10).map { "[\($0)]" }.joined(separator: "\n"), name: "a.jsonl")
            let records = try #require(window.recordEditor)
            for line in (1...10).reversed() { records.expand(line: line) }
            records.expand(line: 0)
            #expect(document.problem == .notice(RecordEditor.limitNotice))
        }

        @Test func undoingATypeChangeKeepsTheRecordsWorking() async throws {
            let (document, window) = try open("{\"b\": 2}\n[1]\n", name: "a.jsonl")
            let textView = window.surface.textView
            textView.setSelectedRange(NSRange(location: 0, length: 0))
            window.expandRecord(nil)
            try await Task.sleep(for: .milliseconds(20)) // lets the undo group close with its event
            document.chooseType("json")
            #expect(textView.string == "{\"b\": 2}\n[1]\n")
            try await Task.sleep(for: .milliseconds(20))
            #expect(document.undoManager?.undoActionName == "Change File Type")
            document.undoManager?.undo()
            #expect(textView.string == "{\n    \"b\": 2\n}\n[1]\n")
            #expect(window.recordEditor?.records.records.count == 1)
            let controller = try #require((window.surface as? EditorView)?.controller)
            #expect(controller.recordMark?(0) == .expanded)
            textView.setSelectedRange(NSRange(location: 2, length: 0))
            #expect(window.isAvailable(#selector(DocumentWindowController.collapseRecord(_:))))
            #expect(window.isAvailable(#selector(DocumentWindowController.collapseAll(_:))))
            // JSON allows one value, so the second line is a problem, shown where it is in the editor.
            let location = (textView.string as NSString).range(of: "[1]").location
            #expect(await waitUntil { window.status.diagnostics?.first?.range.location == location })
            window.collapseRecord(nil)
            #expect(textView.string == "{\"b\": 2}\n[1]\n")
        }

        @Test func collapseAllKeepsAnInvalidRecordsProblemInView() throws {
            let (_, window) = try open("{\"a\":1}\n{\"b\": [2]}\n", name: "a.jsonl")
            expandSecondLine(window)
            let textView = window.surface.textView
            textView.insertText("x", replacementRange: NSRange(location: (textView.string as NSString).range(of: "2").location + 1, length: 0))
            window.collapseAll(nil)
            #expect(window.status.diagnostics?.count == 1)
            #expect(window.status.diagnostics?.first?.message.hasPrefix("Line 2: ") == true)
            #expect((window.surface as? EditorView)?.controller.state.hiddenRanges.isEmpty == true)
        }

        @Test func formatNamesItsUndoStep() async throws {
            let (document, window) = try open("{\"a\":1}\n{\"b\": 2}\n", name: "a.jsonl")
            expandSecondLine(window)
            try await Task.sleep(for: .milliseconds(20))
            await window.format()
            try await Task.sleep(for: .milliseconds(20))
            #expect(document.undoManager?.undoActionName == "Format")
            expandSecondLine(window)
            try await Task.sleep(for: .milliseconds(20))
            await window.run(try command("jsonl.sortKeys", window))
            try await Task.sleep(for: .milliseconds(20))
            #expect(document.undoManager?.undoActionName == "Sort Keys")
        }

        @Test func aNoticeDoesNotHideASaveProblem() async throws {
            let (document, window) = try open("{\"a\":1}\n[2]\n", name: "a.jsonl")
            // Left open with unsaved changes over a changed file, AppKit's own autosave would later show an alert
            // on this window, so the window tests' new windows would join it as tabs. The test closes it when it ends.
            let textView = window.surface.textView
            textView.insertText(" ", replacementRange: NSRange(location: 0, length: 0))
            try await Task.sleep(for: .milliseconds(50))
            try Data("outside".utf8).write(to: try #require(document.fileURL))
            document.checkDisk()
            #expect(document.problem == .changedOnDisk)
            let records = try #require(window.recordEditor)
            records.toggle(line: 1)
            #expect(records.records.records.count == 1)
            let two = [NSValue(range: NSRange(location: 0, length: 1)), NSValue(range: NSRange(location: 2, length: 1))]
            #expect(!textView.shouldChangeText(inRanges: two, replacementStrings: ["x", "y"]))
            #expect(document.problem == .changedOnDisk)
        }

        @Test func theNoticeReplacesAnEarlierNotice() throws {
            let (document, window) = try open("{\"a\":1}\n[2]\n", name: "a.jsonl")
            document.show(notice: "Earlier.")
            expandSecondLine(window)
            let two = [NSValue(range: NSRange(location: 0, length: 1)), NSValue(range: NSRange(location: 2, length: 1))]
            #expect(!window.surface.textView.shouldChangeText(inRanges: two, replacementStrings: ["x", "y"]))
            #expect(document.problem == .notice(RecordEditor.batchNotice))
        }

        @Test func aDraftIsNamedAfterItsFirstRecordAsOneLine() throws {
            let draft = try testController.openDraft(text: "{\"name\": \"Shopping\"}\n[2]\n", type: "jsonl", display: false)
            defer { draft.close() }
            draft.makeWindowControllers()
            let window = try #require(draft.windowControllers.first as? DocumentWindowController)
            window.surface.textView.setSelectedRange(NSRange(location: 0, length: 0))
            window.expandRecord(nil)
            #expect(window.surface.textView.string.hasPrefix("{\n"))
            #expect(draft.displayName == "{\"name\": \"Shopping\"}")
        }

        @Test func recordCommandsFollowTheCaret() throws {
            let (_, window) = try open("{\"a\":1}\n{\"b\": 2}\n", name: "a.jsonl")
            let expand = #selector(DocumentWindowController.expandRecord(_:))
            let collapse = #selector(DocumentWindowController.collapseRecord(_:))
            #expect(window.isAvailable(expand) && !window.isAvailable(collapse))
            expandSecondLine(window)
            let textView = window.surface.textView
            textView.setSelectedRange(NSRange(location: (textView.string as NSString).range(of: "2").location, length: 0))
            #expect(!window.isAvailable(expand) && window.isAvailable(collapse))
            textView.setSelectedRange(NSRange(location: 0, length: 0))
            #expect(window.isAvailable(expand) && !window.isAvailable(collapse))
        }

        @Test func expandingAndCollapsingLeaveTheFileUnedited() async throws {
            let (document, window) = try open("{\"a\":1}\n{\"b\": 2}\n", name: "a.jsonl")
            // Each check comes well before the save a second after a change, which would also clear the flag.
            func settle() async throws { try await Task.sleep(for: .milliseconds(30)) }
            expandSecondLine(window)
            try await settle()
            #expect(!document.hasUnautosavedChanges && !document.isDocumentEdited)
            window.collapseRecord(nil)
            try await settle()
            #expect(!document.hasUnautosavedChanges)
            document.undoManager?.undo()
            #expect(window.recordEditor?.records.records.count == 1)
            try await settle()
            #expect(!document.hasUnautosavedChanges)
            let textView = window.surface.textView
            textView.insertText("0", replacementRange: NSRange(location: (textView.string as NSString).range(of: "2").location + 1, length: 0))
            try await settle()
            #expect(document.hasUnautosavedChanges)
        }

        @Test func expandingAfterKeepingMyVersionStillSaves() async throws {
            let (document, window) = try open("{\"a\":1}\n{\"b\": 2}\n", name: "a.jsonl")
            try await Task.sleep(for: .milliseconds(50))
            try Data("[9]\n".utf8).write(to: try #require(document.fileURL))
            document.keepMine()
            expandSecondLine(window)
            try await Task.sleep(for: .milliseconds(20))
            await withCheckedContinuation { done in document.saveNow { done.resume() } }
            #expect(try Data(contentsOf: try #require(document.fileURL)) == Data("{\"a\":1}\n{\"b\": 2}\n".utf8))
        }

        @Test func aRefusedCollapseKeepsTheOtherProblems() async throws {
            let (_, window) = try open("{\"a\":1}\n{\"b\": 2}\n\n{c}\n", name: "a.jsonl")
            expandSecondLine(window)
            let textView = window.surface.textView
            textView.insertText("x", replacementRange: NSRange(location: (textView.string as NSString).range(of: "2").location + 1, length: 0))
            #expect(await waitUntil { window.status.diagnostics?.count == 3 })
            window.collapseRecord(nil)
            #expect(window.recordEditor?.records.records.count == 1)
            #expect(window.status.diagnostics?.count == 3)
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
