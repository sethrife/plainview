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
                == ["Command Palette…", "", "Collapse All", "Expand All", "", "Expand Record", "Collapse Record"])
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

        @Test func jsonlFilesOpenAsJSONL() throws {
            #expect(try open("[1]\n", name: "a.jsonl").1.status.typeID == "jsonl")
            #expect(try open("[1]\n", name: "b.ndjson").1.status.typeID == "jsonl")
            #expect(try open("[1]\n", name: "c.jsonl").1.isAvailable(#selector(DocumentWindowController.expandRecord(_:))))
            #expect(try !open("[1]\n").1.isAvailable(#selector(DocumentWindowController.expandRecord(_:))))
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
            #expect(window.records?.records.isEmpty == true)
            document.undoManager?.undo()
            #expect(window.surface.textView.string == "{\"a\":1}\n{\n    \"b\": 2\n}\n")
            #expect(window.records?.records.records.count == 1)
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
            #expect(window.records?.records.isEmpty == true)
        }

        @Test func changingTheTypeCollapsesRecords() throws {
            let (document, window) = try open("{\"a\":1}\n{\"b\": 2}\n", name: "a.jsonl")
            expandSecondLine(window)
            document.chooseType(Document.plainTextID)
            #expect(window.surface.textView.string == "{\"a\":1}\n{\"b\": 2}\n")
            #expect(window.records?.records.isEmpty == true)
        }

        @Test func theLimitIsShownAsANotice() throws {
            let (document, window) = try open((0...10).map { "[\($0)]" }.joined(separator: "\n"), name: "a.jsonl")
            let records = try #require(window.records)
            for line in (1...10).reversed() { records.expand(line: line) }
            records.expand(line: 0)
            #expect(document.problem == .notice(RecordEditor.limitNotice))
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
