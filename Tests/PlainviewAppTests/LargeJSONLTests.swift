import AppKit
import Testing
import PlainviewEditor
import PlainviewKit
import Synchronization
@testable import PlainviewApp

extension AppTests {
    @MainActor @Suite(.serialized) final class LargeJSONLTests {
        let folder = FileManager.default.temporaryDirectory
            .appending(path: "plainview-large-\(UUID().uuidString)").resolvingSymlinksInPath()
        /// Enough 90-byte records to pass the 5 MB limit.
        static let recordCount = DocumentWindowController.largeFileLimit / 90 + 100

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

        /// About 90 bytes, so the file passes 5 MB with few records.
        static func record(_ n: Int) -> String {
            "{\"id\":\(n),\"name\":\"row \(n)\",\"pad\":\"" + String(repeating: "x", count: 60) + "\"}"
        }

        /// Records with a blank line 3 and an invalid line 5, unless `clean`.
        static func contents(clean: Bool = false) -> String {
            var lines = (0..<recordCount).map(record)
            if !clean {
                lines[2] = ""
                lines[4] = "{bad}"
            }
            return lines.joined(separator: "\n") + "\n"
        }

        func write(_ data: Data, name: String) throws -> Document {
            let url = folder.appending(path: name)
            try data.write(to: url)
            let document = try Document(contentsOf: url, ofType: "public.data")
            testController.addDocument(document)
            documents.append(document)
            return document
        }

        func open(_ data: Data, name: String = "big.jsonl") throws -> (Document, DocumentWindowController) {
            let document = try write(data, name: name)
            document.makeWindowControllers()
            let window = try #require(document.windowControllers.first as? DocumentWindowController)
            return (document, window)
        }

        func open(_ text: String = LargeJSONLTests.contents(), name: String = "big.jsonl") throws -> (Document, DocumentWindowController) {
            try open(Data(text.utf8), name: name)
        }

        func waitUntil(_ condition: () -> Bool) async -> Bool {
            for _ in 0..<1000 {
                if condition() { return true }
                try? await Task.sleep(for: .milliseconds(10))
            }
            return false
        }

        @Test func largeJSONLOpensAsAList() async throws {
            let (_, window) = try open()
            let list = try #require(window.surface as? RecordListView)
            #expect(await waitUntil { list.lines.isComplete })
            #expect(list.lines.count == Self.recordCount)
            #expect(window.status.typeID == "jsonl")
            #expect(!window.status.isLarge)
            #expect(window.bundle == nil)   // no Format or commands in this stage
            #expect(window.typeBundle?.info.id == "jsonl")
        }

        @Test func problemsAreFoundAndCounted() async throws {
            let (_, window) = try open()
            let list = try #require(window.surface as? RecordListView)
            #expect(await waitUntil { !window.status.isChecking })
            #expect(window.status.totalProblems == 2)
            #expect(list.problems[2]?.severity == .warning)
            #expect(list.problems[4]?.severity == .error)
            #expect(window.status.validity?.hasPrefix("2 problems. Line 5:") == true)
        }

        @Test func validIsShownOnlyOnceCheckingEnds() async throws {
            let (_, window) = try open(Self.contents(clean: true))
            #expect(window.status.isChecking)
            #expect(window.status.validity == "Checking…")
            var seen: [String?] = []
            #expect(await waitUntil {
                if window.status.isChecking { seen.append(window.status.validity) }
                return !window.status.isChecking
            })
            #expect(!seen.contains("Valid"))
            #expect(window.status.validity == "Valid")
        }

        @Test func problemsFoundSoFarSayCheckingGoesOn() {
            let status = WindowStatus()
            status.isChecking = true
            #expect(status.validity == "Checking…")
            status.diagnostics = []
            #expect(status.validity == "Checking…")
            let problem = Diagnostic(range: NSRange(location: 0, length: 1), message: "Line 5: Bad.")
            status.diagnostics = [problem]
            #expect(status.validity == "1 problem so far. Line 5: Bad.")
            status.totalProblems = 2
            #expect(status.validity == "2 problems so far. Line 5: Bad.")
            status.isChecking = false
            #expect(status.validity == "2 problems. Line 5: Bad.")
            status.diagnostics = []
            status.totalProblems = 0
            #expect(status.validity == "Valid")
        }

        @Test func replacingTheListEndsChecking() throws {
            let (document, window) = try open()
            #expect(window.status.isChecking)
            document.chooseType(Document.plainTextID)
            #expect(!window.status.isChecking)
            #expect(window.status.validity == nil)
        }

        @Test func theFirstProblemCanBeShown() async throws {
            let (_, window) = try open()
            let list = try #require(window.surface as? RecordListView)
            #expect(await waitUntil { window.status.totalProblems == 2 })
            window.showFirstProblemForTesting()
            #expect(list.selectedLine == 4)
            #expect(window.status.line == 5)
            #expect(window.window?.firstResponder === list.tableView)
        }

        @Test func theTypeCanChangeBothWays() async throws {
            let (document, window) = try open()
            document.chooseType(Document.plainTextID)
            #expect(window.surface is LargeTextView)
            #expect(window.status.totalProblems == nil)
            #expect(window.status.isLarge)
            #expect(window.status.typeID == Document.plainTextID)
            document.chooseType("jsonl")
            #expect(window.surface is RecordListView)
            #expect(!window.status.isLarge)
            #expect(window.status.typeID == "jsonl")
        }

        @Test func otherLargeFilesKeepTheSimplifiedView() throws {
            #expect(try open(Self.contents(clean: true), name: "big.txt").1.surface is LargeTextView)
            var utf16 = Data([0xFF, 0xFE])
            utf16.append(Self.contents(clean: true).data(using: .utf16LittleEndian)!)
            #expect(try open(utf16, name: "wide.jsonl").1.surface is LargeTextView)
        }

        @Test func crlfFilesUseTheList() async throws {
            let (_, window) = try open(Self.contents(clean: true).replacingOccurrences(of: "\n", with: "\r\n"))
            let list = try #require(window.surface as? RecordListView)
            #expect(await waitUntil { list.lines.isComplete })
            #expect(list.lines.text(ofLine: 0) == Self.record(0))
        }

        @Test func utf8WithAByteOrderMarkUsesTheList() async throws {
            let (_, window) = try open(Data([0xEF, 0xBB, 0xBF]) + Data(Self.contents(clean: true).utf8))
            let list = try #require(window.surface as? RecordListView)
            #expect(await waitUntil { list.lines.isComplete })
            #expect(list.lines.count == Self.recordCount)
            #expect(list.lines.text(ofLine: 0) == Self.record(0))
        }

        @Test func smallJSONLKeepsTheEditor() throws {
            #expect(try open("{\"a\":1}\n", name: "small.jsonl").1.surface is EditorView)
        }

        @Test func reloadingKeepsTheList() async throws {
            let (document, window) = try open()
            try await Task.sleep(for: .milliseconds(50))
            try Data(Self.contents(clean: true).utf8).write(to: try #require(document.fileURL))
            document.checkDisk()
            let list = try #require(window.surface as? RecordListView)
            #expect(await waitUntil { list.lines.isComplete })
            #expect(list.lines.text(ofLine: 4) == Self.record(4))
            #expect(window.window?.firstResponder === list.tableView)
            #expect(await waitUntil { window.status.totalProblems == 0 })
        }

        // MARK: The document's lines

        @Test func theListHoldsNoCopyOfTheText() throws {
            let (document, window) = try open()
            #expect(document.isLineMode)
            #expect(document.text.isEmpty)
            #expect(window.surface.textView.string.isEmpty)
        }

        @Test func theListShowsTheDocumentsLines() throws {
            let (document, window) = try open()
            let list = try #require(window.surface as? RecordListView)
            #expect(list.lines.file.id == document.lines?.file.id)
        }

        @Test func theScannedListGoesBackToTheDocument() async throws {
            let (document, window) = try open()
            let list = try #require(window.surface as? RecordListView)
            #expect(await waitUntil { list.lines.isComplete })
            #expect(document.lines?.isComplete == true)
        }

        @Test func choosingPlainTextDecodesTheFile() throws {
            let (document, window) = try open()
            document.chooseType(Document.plainTextID)
            #expect(!document.isLineMode)
            #expect(window.surface is LargeTextView)
            #expect(window.surface.textView.string == Self.contents())
        }

        @Test func choosingPlainTextWithChangesSavesThemFirst() async throws {
            let (document, window) = try open()
            let list = try #require(window.surface as? RecordListView)
            #expect(await waitUntil { list.lines.isComplete })
            document.replaceLine(0, with: "{}")
            document.chooseType(Document.plainTextID)
            #expect(window.surface === list)
            #expect(await waitUntil { window.surface is LargeTextView })
            #expect(!document.isLineMode)
            #expect(!document.hasUnautosavedChanges)
            #expect(window.surface.textView.string.hasPrefix("{}\n" + Self.record(1) + "\n"))
            #expect(window.status.typeID == Document.plainTextID)
        }

        @Test func aFileThatCannotBeDecodedStaysAListAndSaysSoOnce() async throws {
            let name = "plainview-tests-\(UUID().uuidString)"
            let defaults = try #require(UserDefaults(suiteName: name))
            defer { defaults.removePersistentDomain(forName: name) }
            let settings = AppSettings(defaults: defaults)
            // A NUL byte past the sample `LineFile.listFormat` reads: a list, but not text Plainview can decode.
            let document = try write(Data((Self.contents(clean: true) + "[\"\u{0}\"]\n").utf8), name: "big.jsonl")
            let window = DocumentWindowController(document: document, settings: settings)
            document.addWindowController(window)
            let list = try #require(window.surface as? RecordListView)
            #expect(document.isLineMode)
            var notices = 0
            let shown = document.onStateChange
            document.onStateChange = {
                if case .notice = document.problem { notices += 1 }
                shown?()
            }
            document.chooseType(Document.plainTextID)
            #expect(window.surface === list)
            #expect(document.isLineMode)
            #expect(notices == 1)
            // The list's type comes back, so the type menu and reading the file agree with the list.
            #expect(window.status.typeID == "jsonl")
            #expect(document.bundle?.info.id == "jsonl")
            document.dismissNotice()
            // Nothing tries again until the file changes, such as when the settings change.
            document.chooseType(Document.plainTextID)
            #expect(window.status.typeID == "jsonl")
            settings.fontSize += 1
            try await Task.sleep(for: .milliseconds(100))
            #expect(notices == 1)
            #expect(window.surface === list)
        }

        @Test func aRevertAfterAFailedLeaveStillMapsTheFile() async throws {
            let (document, window) = try open(Self.contents(clean: true) + "[\"\u{0}\"]\n", name: "undecodable.jsonl")
            #expect(window.surface is RecordListView)
            document.chooseType(Document.plainTextID)
            #expect(document.isLineMode)
            try document.revert(toContentsOf: try #require(document.fileURL), ofType: "public.data")
            #expect(document.isLineMode)
            #expect(window.surface is RecordListView)
            #expect(window.status.typeID == "jsonl")
        }

        @Test func tryingAgainAfterTheSaveToLeaveTheListFailedLeavesIt() async throws {
            let (document, window) = try open(Self.contents(clean: true), name: "leaving.jsonl")
            let list = try #require(window.surface as? RecordListView)
            #expect(await waitUntil { list.lines.isComplete })
            document.replaceLine(0, with: "{}")
            try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path)
            defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path) }
            document.chooseType(Document.plainTextID)
            #expect(await waitUntil { if case .saveFailed = document.problem { true } else { false } })
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)
            #expect(window.surface === list)
            document.retrySave()
            #expect(await waitUntil { window.surface is LargeTextView })
            #expect(!document.isLineMode)
            #expect(window.surface.textView.string.hasPrefix("{}\n" + Self.record(1) + "\n"))
            #expect(window.status.typeID == Document.plainTextID)
        }

        @Test func aSaveGivesTheListTheNewFile() async throws {
            let (document, window) = try open(Self.contents(clean: true))
            let list = try #require(window.surface as? RecordListView)
            #expect(await waitUntil { list.lines.isComplete })
            list.select(line: 7)
            document.replaceLine(7, with: "{\"id\":7}")
            list.edits = document.lineEdits
            await withCheckedContinuation { done in document.saveNow { done.resume() } }
            #expect(window.surface === list)
            #expect(list.lines.file.id == document.lines?.file.id)
            #expect(list.edits.isEmpty)
            #expect(list.lines.text(ofLine: 7) == "{\"id\":7}")
            #expect(list.selectedLine == 7)
        }

        @Test func aSaveThatEndsAfterClosingLeavesTheListAsItWas() async throws {
            let (document, window) = try open(Self.contents(clean: true))
            let list = try #require(window.surface as? RecordListView)
            #expect(await waitUntil { list.lines.isComplete })
            let file = list.lines.file.id
            document.replaceLine(7, with: "{\"id\":7}")
            var saved = false
            document.saveNow { saved = true }
            window.close()
            #expect(await waitUntil { saved })
            #expect(document.lines?.file.id != file)
            #expect(list.lines.file.id == file)
        }

        @Test func lateProblemsOnALineThatIsGoneAreDropped() async throws {
            let (_, window) = try open(Self.contents(clean: true))
            let list = try #require(window.surface as? RecordListView)
            #expect(await waitUntil { list.lines.isComplete })
            #expect(await waitUntil { !window.status.isChecking })
            let problem = { (line: Int) in
                LineProblem(line: line, diagnostic: Diagnostic(range: NSRange(location: 0, length: 1), message: "Odd."))
            }
            window.showForTesting(LineChecker.Result(problems: [problem(1), problem(Self.recordCount)], errors: 2))
            #expect(list.problems.keys.sorted() == [1])
            #expect(window.status.diagnostics?.count == 1)
            #expect(window.status.totalProblems == 1)
        }

        @Test func aLargeDraftOfJSONLBecomesAList() async throws {
            let document = try testController.openDraft(text: Self.contents(clean: true), type: "jsonl", display: false)
            documents.append(document)
            let url = try #require(document.fileURL)
            document.makeWindowControllers()
            let window = try #require(document.windowControllers.first as? DocumentWindowController)
            #expect(document.isLineMode)
            #expect(document.text.isEmpty)
            let list = try #require(window.surface as? RecordListView)
            #expect(await waitUntil { list.lines.isComplete })
            #expect(list.lines.count == Self.recordCount)
            #expect(window.status.typeID == "jsonl")
            #expect(document.displayName == DraftStore.name(for: Self.record(0)))
            // Its text isn't in `text`, but the draft isn't empty: closing keeps it.
            document.close()
            #expect(FileManager.default.fileExists(atPath: url.path))
            try? FileManager.default.removeItem(at: url)
            try? testController.drafts.setType(nil, of: url)
        }

        @Test func aLargeDraftIsNamedBeforeItsScanEnds() async throws {
            let document = try testController.openDraft(text: Self.contents(clean: true), type: "jsonl", display: false)
            documents.append(document)
            let url = try #require(document.fileURL)
            defer {
                document.close()
                try? FileManager.default.removeItem(at: url)
                try? testController.drafts.setType(nil, of: url)
            }
            document.makeWindowControllers()
            #expect(document.isLineMode)
            #expect(document.lines?.isComplete == false)
            #expect(document.displayName == DraftStore.name(for: Self.record(0)))
            // With a change, the name reads the line as the document has it.
            document.replaceLine(0, with: "{\"renamed\":0}")
            #expect(document.lines?.isComplete == false)
            #expect(document.displayName == "{\"renamed\":0}")
            // A huge changed first line is read only as far as the name needs.
            let huge = "{\"big\":\"" + String(repeating: "x", count: 5_000_000) + "\"}"
            document.replaceLine(0, with: huge)
            #expect(document.displayName == DraftStore.name(for: huge))
        }

        // MARK: Go to Line

        @Test func goToLineSelectsTheRow() async throws {
            let (_, window) = try open()
            let list = try #require(window.surface as? RecordListView)
            #expect(await waitUntil { list.lines.isComplete })
            window.go(toLine: 500)
            #expect(list.selectedLine == 499)
            #expect(window.status.line == 500)
            #expect(window.window?.firstResponder === list.tableView)
        }

        @Test func goToLineWaitsForTheScanToReachTheLine() async throws {
            let (_, window) = try open()
            let list = try #require(window.surface as? RecordListView)
            #expect(!list.lines.isComplete)
            window.go(toLine: Self.recordCount)
            #expect(await waitUntil { list.selectedLine != nil })
            #expect(list.selectedLine == Self.recordCount - 1)
            #expect(window.status.line == Self.recordCount)
        }

        @Test func goToLineSaysItIsGoingWhileTheLineWaitsForTheScan() async throws {
            let (_, window) = try open()
            let list = try #require(window.surface as? RecordListView)
            #expect(!list.lines.isComplete)
            window.go(toLine: Self.recordCount)
            #expect(window.status.goingToLine == Self.recordCount)
            #expect(await waitUntil { list.selectedLine != nil })
            #expect(window.status.goingToLine == nil)
            #expect(window.status.line == Self.recordCount)
        }

        @Test func choosingARowStopsGoingToALine() async throws {
            let (_, window) = try open()
            let list = try #require(window.surface as? RecordListView)
            window.go(toLine: Self.recordCount)
            #expect(window.status.goingToLine == Self.recordCount)
            list.tableViewSelectionDidChange(Notification(name: NSTableView.selectionDidChangeNotification, object: list.tableView))
            #expect(window.status.goingToLine == nil)
        }

        @Test func replacingTheListStopsGoingToALine() throws {
            let (document, window) = try open()
            window.go(toLine: Self.recordCount)
            #expect(window.status.goingToLine == Self.recordCount)
            document.chooseType(Document.plainTextID)
            #expect(window.status.goingToLine == nil)
        }

        @Test func goToLineReadsWholeNumbersWithGroupingOnly() {
            let english = Locale(identifier: "en_US")
            for (text, number) in [("42", 42), (" 7 ", 7), ("1,000", 1000), ("1 000", 1000), ("1\u{202F}000", 1000),
                                   ("12,345,678", 12_345_678)] {
                #expect(GoToLineSheet.lineNumber(from: text, locale: english) == number, "\(text)")
            }
            for text in ["", " ", "abc", "0", "-3", "+3", "1.5", "12a", "١٢", "99999999999999999999999"] {
                #expect(GoToLineSheet.lineNumber(from: text, locale: english) == nil, "\(text)")
            }
            #expect(GoToLineSheet.lineNumber(from: "1.000", locale: Locale(identifier: "de_DE")) == 1000)
        }

        @Test func goToLineKeepsTheSheetOpenForANumberItCannotRead() async throws {
            let (document, window) = try open("{\"a\":1}\n[2]\n[3]\n", name: "small.jsonl")
            window.showWindow(nil)
            defer { document.close() }
            let parent = try #require(window.window)
            var went: [Int] = []
            let sheet = GoToLineSheet()
            sheet.begin(for: parent) { went.append($0) }
            #expect(parent.attachedSheet === sheet.alert.window)
            #expect(!window.isAvailable(#selector(DocumentWindowController.goToLine(_:))))
            for text in ["abc", "0", ""] {
                sheet.field.stringValue = text
                sheet.go(nil)
                #expect(parent.attachedSheet === sheet.alert.window, "\(text)")
            }
            #expect(went.isEmpty)
            sheet.field.stringValue = "2"
            sheet.go(nil)
            #expect(await waitUntil { parent.attachedSheet == nil && went == [2] })
            #expect(window.isAvailable(#selector(DocumentWindowController.goToLine(_:))))
        }

        @Test func goToLineIsOffInTheSimplifiedView() throws {
            let action = #selector(DocumentWindowController.goToLine(_:))
            #expect(try !open(Self.contents(clean: true), name: "big.txt").1.isAvailable(action))
            #expect(try open().1.isAvailable(action))
            #expect(try open("{\"a\":1}\n", name: "small.jsonl").1.isAvailable(action))
        }

        @Test func goToLineIsCommandLInTheEditMenu() throws {
            let menu = MainMenu(controller: testController).menu
            let edit = try #require(menu.items.first { $0.title == "Edit" }?.submenu)
            let item = try #require(edit.items.first { $0.action == #selector(DocumentWindowController.goToLine(_:)) })
            #expect(item.title == "Go to Line…")
            #expect(item.keyEquivalent == "l")
            #expect(item.keyEquivalentModifierMask == .command)
            func all(_ menu: NSMenu) -> [NSMenuItem] { menu.items.flatMap { [$0] + ($0.submenu.map(all) ?? []) } }
            let clashes = all(menu).filter { $0.keyEquivalent == "l" && $0.keyEquivalentModifierMask == .command }
            #expect(clashes.count == 1)
        }

        // MARK: The window's other features

        @Test func languageFeaturesAreOffForTheListUntilItsScanned() throws {
            let (_, window) = try open()
            #expect(window.surface is RecordListView)
            // Format waits for every line; Expand All never works in the list.
            for action in [#selector(DocumentWindowController.formatDocument(_:)),
                           #selector(DocumentWindowController.collapseAll(_:)),
                           #selector(DocumentWindowController.expandAll(_:)),
                           #selector(DocumentWindowController.expandRecord(_:)),
                           #selector(DocumentWindowController.collapseRecord(_:))] {
                #expect(!window.isAvailable(action), "\(action)")
            }
            let menu = MainMenu(controller: testController)
            menu.updateLanguageMenu(for: window)
            #expect(menu.languageMenu.title == "JSONL")
            #expect(menu.languageMenu.items.map(\.title) == ["Format", "", "Sort Keys"])
        }

        @Test func languageFeaturesDoNothingIfInvokedAnyway() async throws {
            let (document, window) = try open()
            let list = try #require(window.surface as? RecordListView)
            #expect(await waitUntil { list.lines.isComplete })
            let text = list.textView.string
            // Line 5 is invalid, so Format and Sort Keys change nothing; nothing is selected to expand or collapse.
            await window.format()
            window.collapseAll(nil)
            window.expandAll(nil)
            window.expandRecord(nil)
            window.collapseRecord(nil)
            let sortKeys = try #require(document.bundle?.commands.first { $0.id == "jsonl.sortKeys" })
            await window.run(sortKeys)
            #expect(window.surface === list)
            #expect(list.textView.string == text)
            #expect(!document.hasUnautosavedChanges)
        }

        @Test func theListTakesTheFocus() async throws {
            let (document, window) = try open()
            let list = try #require(window.surface as? RecordListView)
            #expect(window.window?.initialFirstResponder === list.tableView)
            #expect(window.window?.firstResponder === list.tableView)
            document.chooseType(Document.plainTextID)
            document.chooseType("jsonl")
            let again = try #require(window.surface as? RecordListView)
            #expect(window.window?.firstResponder === again.tableView)
        }

        @Test func replacingTheListStopsItsWork() async throws {
            let (document, window) = try open()
            let list = try #require(window.surface as? RecordListView)
            // Before the scan has found anything, so a scan left running would finish the old list.
            document.chooseType(Document.plainTextID)
            try await Task.sleep(for: .milliseconds(500))
            #expect(!list.lines.isComplete)
            #expect(window.status.diagnostics == nil)
        }

        @Test func checkingStopsWhenTheListIsReplaced() async throws {
            let (document, window) = try open()
            let list = try #require(window.surface as? RecordListView)
            #expect(await waitUntil { list.lines.isComplete })
            let checking = try #require(window.checkingForTesting)
            document.chooseType(Document.plainTextID)
            #expect(checking.isCancelled)
            try await Task.sleep(for: .milliseconds(500))
            #expect(window.status.diagnostics == nil)
            #expect(window.status.totalProblems == nil)
        }

        @Test func closingTheDocumentStopsScanning() async throws {
            let (document, window) = try open()
            let list = try #require(window.surface as? RecordListView)
            // Before the scan has found anything, so a scan left running would finish.
            document.close()
            try await Task.sleep(for: .milliseconds(500))
            #expect(!list.lines.isComplete)
        }

        @Test func closingTheDocumentStopsChecking() async throws {
            let (document, window) = try open()
            let list = try #require(window.surface as? RecordListView)
            #expect(await waitUntil { list.lines.isComplete })
            let checking = try #require(window.checkingForTesting)
            document.close()
            #expect(checking.isCancelled)
        }

        @Test func settingsGiveTheListTheFontAndRecordsWrapping() async throws {
            let name = "plainview-tests-\(UUID().uuidString)"
            let defaults = try #require(UserDefaults(suiteName: name))
            defer { defaults.removePersistentDomain(forName: name) }
            let settings = AppSettings(defaults: defaults)
            let document = try write(Data(Self.contents().utf8), name: "settings.jsonl")
            let window = DocumentWindowController(document: document, settings: settings)
            defer { window.close() }
            let list = try #require(window.surface as? RecordListView)
            #expect(list.wrapsLines)
            let item = NSMenuItem(title: "Wrap Lines", action: #selector(DocumentWindowController.toggleWrapLines(_:)), keyEquivalent: "")
            #expect(window.validateMenuItem(item))
            #expect(item.state == .on)
            window.toggleWrapLines(nil)
            #expect(!settings.wrapsLines)
            #expect(window.validateMenuItem(item))
            #expect(item.state == .off)
            settings.fontSize = 20
            #expect(await waitUntil { list.font.pointSize == 20 })
            #expect(!list.wrapsLines)
            #expect(window.surface === list)
            // The rows never wrap, whatever the setting, so they always scroll sideways.
            #expect(list.scrollView.hasHorizontalScroller)
            #expect(list.textView.font?.pointSize != 20)
        }

        @Test func choosingJSONLWithUnsavedEditsSavesThemFirst() async throws {
            let (document, window) = try open(Self.contents(clean: true), name: "edited.txt")
            window.surface.textView.insertText("[0]\n", replacementRange: NSRange(location: 0, length: 0))
            #expect(document.hasUnautosavedChanges)
            document.chooseType("jsonl")
            // The list reads the file, which doesn't have the edit yet.
            #expect(window.surface is LargeTextView)
            #expect(await waitUntil { window.surface is RecordListView })
            let list = try #require(window.surface as? RecordListView)
            #expect(!document.hasUnautosavedChanges)
            #expect(await waitUntil { list.lines.isComplete })
            #expect(list.lines.text(ofLine: 0) == "[0]")
            #expect(list.lines.text(ofLine: 1) == Self.record(0))
            #expect(window.status.typeID == "jsonl")
        }

        @Test func aSaveForTheListThatEndsAfterClosingChangesNothing() async throws {
            let (document, window) = try open(Self.contents(clean: true), name: "closing.txt")
            window.surface.textView.insertText("[0]\n", replacementRange: NSRange(location: 0, length: 0))
            document.chooseType("jsonl")
            let simplified = try #require(window.surface as? LargeTextView)
            document.close()
            // The save goes on after closing.
            #expect(await waitUntil { !document.hasUnautosavedChanges })
            try await Task.sleep(for: .milliseconds(100))
            #expect(window.surface === simplified)
        }

        /// Opens a large text file with an edit, and chooses JSONL while its folder can't be written, so the save fails.
        func failSavingForTheList() async throws -> (Document, DocumentWindowController) {
            let (document, window) = try open(Self.contents(clean: true), name: "readonly.txt")
            window.surface.textView.insertText("[0]\n", replacementRange: NSRange(location: 0, length: 0))
            try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path)
            document.chooseType("jsonl")
            #expect(await waitUntil { if case .saveFailed = document.problem { true } else { false } })
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)
            // Waiting for the file to hold the text, the type menu shows the type chosen.
            #expect(window.surface is LargeTextView)
            #expect(window.status.typeID == "jsonl")
            #expect(window.status.canChooseType)
            return (document, window)
        }

        @Test func tryingAgainAfterTheSaveForTheListFailedShowsTheList() async throws {
            let (document, window) = try await failSavingForTheList()
            defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path) }
            document.retrySave()
            #expect(await waitUntil { window.surface is RecordListView })
            #expect(window.status.typeID == "jsonl")
            #expect(document.problem == nil)
            let list = try #require(window.surface as? RecordListView)
            #expect(await waitUntil { list.lines.isComplete })
            #expect(list.lines.text(ofLine: 0) == "[0]")
        }

        @Test func aLaterAutosaveAfterTheSaveForTheListFailedShowsTheList() async throws {
            let (document, window) = try await failSavingForTheList()
            defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path) }
            window.surface.textView.insertText("[1]\n", replacementRange: NSRange(location: 0, length: 0))
            #expect(window.surface is LargeTextView)
            #expect(window.status.typeID == "jsonl")
            #expect(await waitUntil { window.surface is RecordListView })
            #expect(window.status.typeID == "jsonl")
            let list = try #require(window.surface as? RecordListView)
            #expect(await waitUntil { list.lines.isComplete })
            #expect(list.lines.text(ofLine: 0) == "[1]")
            #expect(list.lines.text(ofLine: 1) == "[0]")
        }

        /// Opens a large text file with an edit, changes the file on disk, and chooses JSONL, which then waits.
        func chooseJSONLOverAChangeOnDisk(settings: AppSettings? = nil) async throws -> (Document, DocumentWindowController) {
            let document = try write(Data(Self.contents(clean: true).utf8), name: "changed.txt")
            let window = if let settings { DocumentWindowController(document: document, settings: settings) } else {
                DocumentWindowController(document: document)
            }
            document.addWindowController(window)
            window.surface.textView.insertText("[0]\n", replacementRange: NSRange(location: 0, length: 0))
            try await Task.sleep(for: .milliseconds(50))
            try Data(Self.contents().utf8).write(to: try #require(document.fileURL))
            document.checkDisk()
            #expect(document.problem == .changedOnDisk)
            document.chooseType("jsonl")
            #expect(window.surface is LargeTextView)
            #expect(window.status.typeID == "jsonl")
            return (document, window)
        }

        @Test func usingTheirVersionAfterChoosingJSONLShowsTheList() async throws {
            let (document, window) = try await chooseJSONLOverAChangeOnDisk()
            document.useDiskVersion()
            #expect(document.problem == nil)
            let list = try #require(window.surface as? RecordListView)
            #expect(window.status.typeID == "jsonl")
            #expect(await waitUntil { list.lines.isComplete })
            #expect(list.lines.text(ofLine: 0) == Self.record(0))
            #expect(list.lines.text(ofLine: 4) == "{bad}")
        }

        @Test func keepingMineAfterChoosingJSONLShowsTheListOnceSaved() async throws {
            let (document, window) = try await chooseJSONLOverAChangeOnDisk()
            document.keepMine()
            #expect(await waitUntil { window.surface is RecordListView })
            #expect(window.status.typeID == "jsonl")
            let list = try #require(window.surface as? RecordListView)
            #expect(await waitUntil { list.lines.isComplete })
            #expect(list.lines.text(ofLine: 0) == "[0]")
        }

        @Test func aSettingsChangeWhileWaitingForTheListChangesOnlyTheSettings() async throws {
            let name = "plainview-tests-\(UUID().uuidString)"
            let defaults = try #require(UserDefaults(suiteName: name))
            defer { defaults.removePersistentDomain(forName: name) }
            let settings = AppSettings(defaults: defaults)
            let (document, window) = try await chooseJSONLOverAChangeOnDisk(settings: settings)
            let simplified = try #require(window.surface as? LargeTextView)
            settings.fontSize = 20
            #expect(await waitUntil { simplified.textView.font?.pointSize == 20 })
            try await Task.sleep(for: .milliseconds(200))
            #expect(window.surface === simplified)
            #expect(window.status.typeID == "jsonl")
            #expect(document.problem == .changedOnDisk)
            #expect(simplified.textView.string.hasPrefix("[0]\n"))
        }

        @Test func choosingJSONLOverAChangeOnDiskKeepsTheSimplifiedView() async throws {
            let (document, window) = try open(Self.contents(clean: true), name: "changed.txt")
            window.surface.textView.insertText("[0]\n", replacementRange: NSRange(location: 0, length: 0))
            try await Task.sleep(for: .milliseconds(50))
            try Data(Self.contents().utf8).write(to: try #require(document.fileURL))
            document.checkDisk()
            #expect(document.problem == .changedOnDisk)
            document.chooseType("jsonl")
            try await Task.sleep(for: .milliseconds(300))
            #expect(window.surface is LargeTextView)
            #expect(window.surface.textView.string.hasPrefix("[0]\n"))
        }

        @Test func switchingSurfacesClearsUndo() throws {
            let (document, window) = try open(Self.contents(clean: true), name: "undo.txt")
            let undo = try #require(document.undoManager)
            undo.beginUndoGrouping()
            undo.registerUndo(withTarget: window) { _ in }
            undo.endUndoGrouping()
            #expect(undo.canUndo)
            document.chooseType("jsonl")
            #expect(window.surface is RecordListView)
            #expect(!undo.canUndo)
        }

        @Test func aFileThatCannotBeMappedIsNotTriedAgain() throws {
            let (document, window) = try open(Self.contents(clean: true), name: "locked.txt")
            let url = try #require(document.fileURL)
            try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: url.path)
            defer { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: url.path) }
            document.chooseType("jsonl")
            let simplified = try #require(window.surface as? LargeTextView)
            document.chooseType("jsonl")
            #expect(window.surface === simplified)
        }

        @Test func turningJSONLBackOnInSettingsShowsTheList() async throws {
            AppSettings.shared.disabledBundles = ["jsonl"]
            defer { AppSettings.shared.disabledBundles = [] }
            let (_, window) = try open()
            #expect(window.surface is LargeTextView)
            AppSettings.shared.disabledBundles = []
            #expect(await waitUntil { window.surface is RecordListView })
            #expect(window.status.typeID == "jsonl")
            AppSettings.shared.disabledBundles = ["jsonl"]
            #expect(await waitUntil { window.surface is LargeTextView })
        }

        @Test func largeFilesOfferOnlyTypesThatMakeAList() throws {
            let all = BundleRegistry.builtIn.bundles.map(\.info.id)
            #expect(all.count > 1)
            #expect(try open("{\"a\":1}\n", name: "small.jsonl").1.status.typeChoices.map(\.id) == all)
            // JSONL, and since stage 2 of CSV, CSV and TSV, whose rows a scanner finds.
            let listTypes = BundleRegistry.builtIn.bundles.filter(\.canUseRecordList).map(\.info.id)
            #expect(Set(listTypes) == ["jsonl", "csv", "tsv"])
            #expect(try open().1.status.typeChoices.map(\.id) == listTypes)
            #expect(try open(Self.contents(clean: true), name: "big.txt").1.status.typeChoices.map(\.id) == listTypes)
        }

        @Test func choosingJSONLTurnsALargeTextFileIntoAList() async throws {
            let (document, window) = try open(Self.contents(clean: true), name: "big.txt")
            #expect(window.surface is LargeTextView)
            #expect(window.status.canChooseType)
            document.chooseType("jsonl")
            #expect(window.surface is RecordListView)
            #expect(window.status.typeID == "jsonl")
            var utf16 = Data([0xFF, 0xFE])
            utf16.append(Self.contents(clean: true).data(using: .utf16LittleEndian)!)
            #expect(try !open(utf16, name: "wide.txt").1.status.canChooseType)
        }

        // MARK: Expanded records

        func list(_ window: DocumentWindowController) async throws -> RecordListView {
            let list = try #require(window.surface as? RecordListView)
            #expect(await waitUntil { list.lines.isComplete })
            return list
        }

        /// Ends the current event. The undo manager groups by event and closes its group when the run loop turns,
        /// which never happens between calls in a test, so without this, separate actions would share one undo step.
        func endEvent() { RunLoop.current.run(until: Date()) }

        func saved(_ document: Document) async {
            await withCheckedContinuation { done in document.saveNow { done.resume() } }
        }

        func savedLine(_ document: Document, _ n: Int) throws -> String {
            String(try String(contentsOf: try #require(document.fileURL), encoding: .utf8)
                .split(separator: "\n", omittingEmptySubsequences: false)[n])
        }

        @Test func editingARecordSavesOneLine() async throws {
            let (document, window) = try open(Self.contents(clean: true))
            let list = try await list(window)
            window.expandRecord(line: 3)
            list.expandedRecord(ofLine: 3)!.text = "{\"id\":3}"
            #expect(document.hasUnautosavedChanges)
            await saved(document)
            #expect(try savedLine(document, 3) == "{\"id\":3}")
            #expect(try savedLine(document, 4) == Self.record(4))
            #expect(list.expandedRecord(ofLine: 3) != nil)   // still expanded after the save
            #expect(!document.hasUnautosavedChanges)
        }

        @Test func aRecordTypedBackIsNoChangeToSave() async throws {
            let (document, window) = try open(Self.spacedContents())
            let list = try await list(window)
            let data = try Data(contentsOf: try #require(document.fileURL))
            window.expandRecord(line: 3)
            endEvent()
            let record = try #require(list.expandedRecord(ofLine: 3))
            let opened = record.text
            record.text = opened + " "
            #expect(document.hasUnautosavedChanges)
            record.text = opened
            // Checked once typing pauses.
            #expect(await waitUntil { !document.hasUnautosavedChanges })
            window.collapseRecord(line: 3)
            endEvent()
            #expect(document.lineEdits.isEmpty)
            #expect(list.rowTextForTesting(3) == Self.spaced(3))
            #expect(!document.hasUnautosavedChanges)
            #expect(try Data(contentsOf: try #require(document.fileURL)) == data)
        }

        @Test func aRecordTypedBackAfterASaveGetsItsOriginalLineBack() async throws {
            let (document, window) = try open(Self.spacedContents())
            let list = try await list(window)
            let data = try Data(contentsOf: try #require(document.fileURL))
            window.expandRecord(line: 3)
            endEvent()
            let record = try #require(list.expandedRecord(ofLine: 3))
            let opened = record.text
            record.text = opened.replacingOccurrences(of: "\"row 3\",", with: "\"row 3\"x,")   // invalid
            await saved(document)
            #expect(try savedLine(document, 3) != Self.spaced(3))
            record.text = opened
            #expect(record.isChanged)   // the file has the other line now
            await saved(document)
            #expect(try Data(contentsOf: try #require(document.fileURL)) == data)
            window.collapseRecord(line: 3)
            endEvent()
            #expect(list.rowTextForTesting(3) == Self.spaced(3))
            #expect(document.lineEdits.isEmpty)
        }

        @Test func collapsingAChangedRecordChangesTheLineAndUndoes() async throws {
            let (document, window) = try open(Self.contents(clean: true))
            let list = try await list(window)
            window.expandRecord(line: 1)
            endEvent()
            list.expandedRecord(ofLine: 1)!.text = "{\n  \"id\": 1\n}"
            window.collapseRecord(line: 1)
            endEvent()
            #expect(document.lineEdits.replacement(ofLine: 1) == "{\"id\":1}")
            #expect(list.edits == document.lineEdits)
            #expect(list.expandedRecord(ofLine: 1) == nil)
            #expect(document.undoManager?.undoActionName == "Collapse Record")
            document.undoManager?.undo()   // Collapse Record
            #expect(list.expandedRecord(ofLine: 1)?.text == "{\n  \"id\": 1\n}")
            #expect(list.expandedRecord(ofLine: 1)?.isChanged == true)
            #expect(document.lineEdits.isEmpty)
            #expect(list.edits.isEmpty)
            // The restored record still holds a change.
            #expect(document.hasUnautosavedChanges)
            document.undoManager?.redo()
            #expect(document.lineEdits.replacement(ofLine: 1) == "{\"id\":1}")
            #expect(list.expandedRecord(ofLine: 1) == nil)
            #expect(document.undoManager?.undoActionName == "Collapse Record")
        }

        @Test func undoKeepsEachLinesTextAcrossASave() async throws {
            let (document, window) = try open(Self.contents(clean: true))
            let list = try await list(window)
            window.expandRecord(line: 1)
            endEvent()
            list.expandedRecord(ofLine: 1)!.text = "{\n  \"id\": 1\n}"
            window.collapseRecord(line: 1)
            endEvent()
            await saved(document)
            #expect(try savedLine(document, 1) == "{\"id\":1}")
            #expect(document.lineEdits.isEmpty)
            document.undoManager?.undo()   // Collapse Record: the line's text before it, against the new file
            #expect(document.lineEdits.replacement(ofLine: 1) == Self.record(1))
            #expect(list.expandedRecord(ofLine: 1)?.text == "{\n  \"id\": 1\n}")
            document.undoManager?.redo()
            // Collapsed again into what the new file holds: nothing is left to save.
            #expect(document.lineEdits.isEmpty)
            #expect(list.expandedRecord(ofLine: 1) == nil)
            #expect(!document.hasUnautosavedChanges)
        }

        /// Adds lines to the document and the list, as Add Record Below will, without an undo step.
        func add(_ texts: [String], at line: Int, _ document: Document, _ list: RecordListView) {
            var edits = document.lineEdits
            edits.insert(texts, at: line)
            document.setLineEdits(edits)
            list.move(LineMove(inserted: [line..<line + texts.count]), edits: document.lineEdits)
        }

        @Test func aRecordOnALineAddedPastTheFilesEndCollapsesAndUndoes() async throws {
            let (document, window) = try open(Self.contents(clean: true))
            let list = try await list(window)
            let line = Self.recordCount
            add(["{\"x\":1}"], at: line, document, list)
            list.select(line: line)
            #expect(window.isAvailable(#selector(DocumentWindowController.expandRecord(_:))))
            window.expandRecord(line: line)
            endEvent()
            list.expandedRecord(ofLine: line)?.text = "{\"x\": 2}"
            window.collapseRecord(line: line)
            endEvent()
            #expect(list.expandedRecord(ofLine: line) == nil)
            #expect(document.lineEdits.text(ofLine: line, in: document.lines!) == "{\"x\":2}")
            document.undoManager?.undo()   // Collapse Record
            #expect(list.expandedRecord(ofLine: line)?.text == "{\"x\": 2}")
            #expect(document.lineEdits.text(ofLine: line, in: document.lines!) == "{\"x\":1}")
            document.undoManager?.redo()
            #expect(list.expandedRecord(ofLine: line) == nil)
            #expect(document.lineEdits.text(ofLine: line, in: document.lines!) == "{\"x\":2}")
        }

        @Test func aSaveDuringWhichLinesMovedKeepsARecordAndProblemsPastTheFilesEnd() async throws {
            let (document, window) = try open(Self.contents(clean: true))
            let list = try await list(window)
            await window.checkingForTesting?.value
            let end = Self.recordCount
            add(["", "", "{bad"], at: end, document, list)
            window.expandRecord(line: end)
            endEvent()
            list.expandedRecord(ofLine: end)?.text = "{\"new\":1}"
            // Lines added at the start while the save writes, which the window's problems follow: the record and the
            // problem end up past the end of the file the save writes, which the document's lines read after it, as
            // well as the file before, until the next save.
            let source = try #require(document.expandedLinesSource)
            var first = true
            document.expandedLinesSource = { [unowned self] in
                if first {
                    first = false
                    DispatchQueue.main.async {
                        self.add(["{\"a\":1}", "{\"b\":2}", "{\"c\":3}"], at: 0, document, list)
                        window.showForTesting(LineChecker.Result(problems: [
                            LineProblem(line: end + 5, diagnostic: Diagnostic(range: NSRange(), message: "Line \(end + 6): Bad")),
                        ], errors: 1))
                    }
                }
                return source()
            }
            await saved(document)
            try #require(document.lines?.count == end + 3)
            #expect(list.expandedRecord(ofLine: end + 3)?.text == "{\"new\":1}")
            #expect(window.status.diagnostics?.map(\.message) == ["Line \(end + 6): Bad"])
            #expect(await waitUntil { !document.hasUnautosavedChanges })
            #expect(window.status.diagnostics?.map(\.message) == ["Line \(end + 6): Bad"])
            let written = try String(contentsOf: try #require(document.fileURL), encoding: .utf8)
            #expect(written == "{\"a\":1}\n{\"b\":2}\n{\"c\":3}\n" + Self.contents(clean: true) + "{\"new\":1}\n\n{bad\n")
        }

        @Test func undoingAnExpandCollapsesIt() async throws {
            let (document, window) = try open(Self.contents(clean: true))
            let list = try await list(window)
            window.expandRecord(line: 2)
            endEvent()
            #expect(document.undoManager?.undoActionName == "Expand Record")
            document.undoManager?.undo()
            #expect(list.expandedRecord(ofLine: 2) == nil)
            #expect(!document.hasUnautosavedChanges)
            #expect(document.undoManager?.redoActionName == "Expand Record")
            document.undoManager?.redo()
            #expect(list.expandedRecord(ofLine: 2) != nil)
            #expect(document.undoManager?.undoActionName == "Expand Record")
        }

        @Test func undoingTheExpandOfAnInvalidRecordLeavesIt() async throws {
            let (document, window) = try open(Self.contents(clean: true))
            let list = try await list(window)
            window.expandRecord(line: 2)
            endEvent()
            list.expandedRecord(ofLine: 2)!.text = "{"
            document.undoManager?.undo()
            endEvent()
            // It can't collapse: it stays, with what was typed, and the undo stack still works.
            #expect(list.expandedRecord(ofLine: 2)?.text == "{")
            #expect(document.lineEdits.isEmpty)
            list.expandedRecord(ofLine: 2)!.text = "{\"id\":2}"
            window.collapseRecord(line: 2)
            endEvent()
            #expect(document.lineEdits.replacement(ofLine: 2) == "{\"id\":2}")
            document.undoManager?.undo()
            #expect(list.expandedRecord(ofLine: 2)?.text == "{\"id\":2}")
            #expect(document.lineEdits.isEmpty)
        }

        @Test func expandingAloneLeavesTheDocumentUnedited() async throws {
            let (document, window) = try open(Self.contents(clean: true))
            _ = try await list(window)
            window.expandRecord(line: 0)
            endEvent()
            // The title bar too: AppKit marks the window edited when an undo step is registered.
            #expect(window.window?.isDocumentEdited == false)
            window.collapseRecord(line: 0)
            endEvent()
            #expect(!document.isDocumentEdited)
            #expect(window.window?.isDocumentEdited == false)
            document.undoManager?.undo()
            endEvent()
            #expect(!document.isDocumentEdited)
            #expect(window.window?.isDocumentEdited == false)
        }

        @Test func undoStepsWithoutChangesLeaveTheTitleBarUnedited() async throws {
            let (document, window) = try open(Self.contents(clean: true))
            let records = try await list(window)
            window.expandRecord(line: 0)
            // What AppKit does when the event's undo group closes, and after Undo and Redo.
            document.updateChangeCount(.changeDone)
            #expect(!document.appKitCountsAnEdit)
            document.undoManager?.undo()
            document.updateChangeCount(.changeUndone)
            #expect(!document.appKitCountsAnEdit)
            document.undoManager?.redo()
            document.updateChangeCount(.changeRedone)
            #expect(!document.appKitCountsAnEdit)
            // A real change still shows.
            records.expandedRecord(ofLine: 0)?.text = "{\"id\":0}"
            window.collapseRecord(line: 0)
            document.updateChangeCount(.changeDone)
            #expect(document.appKitCountsAnEdit)
        }

        @Test func aSaveThatLeavesNothingToSaveClearsTheTitleBar() async throws {
            let (document, window) = try open(Self.contents(clean: true))
            _ = try await list(window)
            document.replaceLine(1, with: "{\"id\":1}")
            // AppKit's count left behind, as by changes typed while a save writes.
            document.countAppKitEditForTesting()
            document.countAppKitEditForTesting()
            await saved(document)
            #expect(!document.hasUnautosavedChanges)
            #expect(await waitUntil { !document.appKitCountsAnEdit })
        }

        @Test func undoingAnInvalidEditAfterItWasSavedEndsSaved() async throws {
            let (document, window) = try open(Self.contents(clean: true))
            let records = try await list(window)
            window.expandRecord(line: 1)
            let record = try #require(records.expandedRecord(ofLine: 1))
            let original = record.text
            record.text = "Z" + original
            await saved(document)
            #expect(try savedLine(document, 1).hasPrefix("Z{"))
            record.text = original
            // Typing pauses, then the save it asked for runs.
            try await Task.sleep(for: .seconds(2.5))
            #expect(!document.hasUnautosavedChanges)
            #expect(try savedLine(document, 1).hasPrefix("{\"id\":1"))
            #expect(!document.appKitCountsAnEdit)
            #expect(window.window?.isDocumentEdited == false)
        }

        @Test func aSaveTellsTheWindowWhenNothingIsLeftToSave() async throws {
            let (document, window) = try open(Self.contents(clean: true))
            _ = try await list(window)
            document.replaceLine(1, with: "{\"id\":1}")
            await saved(document)
            // AppKit tells the window while the save ends, before the document counts it saved.
            window.window?.isDocumentEdited = true
            document.replaceLine(2, with: "{\"id\":2}")
            await saved(document)
            #expect(!document.hasUnautosavedChanges)
            #expect(window.window?.isDocumentEdited == false)
        }

        @Test func typingBackWhatWasThereClearsTheTitleBar() async throws {
            let (document, window) = try open(Self.contents(clean: true))
            _ = try await list(window)
            #expect(!document.hasUnautosavedChanges)
            document.countAppKitEditForTesting()
            document.linesMayMatchDisk()
            #expect(!document.appKitCountsAnEdit)
        }

        @Test func typingBackWhatWasThereLeavesTheDocumentUnedited() async throws {
            let (document, window) = try open(Self.contents(clean: true))
            let list = try await list(window)
            window.expandRecord(line: 0)
            let record = try #require(list.expandedRecord(ofLine: 0))
            let text = record.text
            record.text = "{}"
            #expect(document.isDocumentEdited)
            record.text = text
            #expect(await waitUntil { !document.isDocumentEdited })
        }

        @Test func theMenusExpandAndCollapseTheSelectedRecord() async throws {
            let (_, window) = try open(Self.contents(clean: true))
            let list = try await list(window)
            let expand = NSMenuItem(title: "", action: #selector(DocumentWindowController.expandRecord(_:)), keyEquivalent: "")
            let collapse = NSMenuItem(title: "", action: #selector(DocumentWindowController.collapseRecord(_:)), keyEquivalent: "")
            let collapseAll = NSMenuItem(title: "", action: #selector(DocumentWindowController.collapseAll(_:)), keyEquivalent: "")
            list.select(line: 4)
            #expect(window.validateMenuItem(expand))
            #expect(!window.validateMenuItem(collapse))
            #expect(!window.validateMenuItem(collapseAll))
            window.expandRecord(expand)
            #expect(list.expandedRecord(ofLine: 4) != nil)
            #expect(!window.validateMenuItem(expand))
            #expect(window.validateMenuItem(collapse))
            #expect(window.validateMenuItem(collapseAll))
            window.collapseRecord(collapse)
            #expect(list.expandedRecord(ofLine: 4) == nil)
            // Expand All stays off; Format is on once the list is scanned.
            #expect(!window.isAvailable(#selector(DocumentWindowController.expandAll(_:))))
            #expect(window.isAvailable(#selector(DocumentWindowController.formatDocument(_:))))
        }

        @Test func theListsButtonsAndKeysExpandAndCollapseAsUndoSteps() async throws {
            let (document, window) = try open(Self.contents(clean: true))
            let list = try await list(window)
            list.select(line: 5)
            #expect(list.tableView.handle(key: .right))
            endEvent()
            #expect(list.expandedRecord(ofLine: 5) != nil)
            #expect(document.undoManager?.undoActionName == "Expand Record")
            #expect(list.tableView.handle(key: .left))
            endEvent()
            #expect(list.expandedRecord(ofLine: 5) == nil)
            #expect(document.undoManager?.undoActionName == "Collapse Record")
        }

        @Test func collapseAllCollapsesValidRecords() async throws {
            let (document, window) = try open(Self.contents(clean: true))
            let list = try await list(window)
            window.expandRecord(line: 0)
            endEvent()
            window.expandRecord(line: 1)
            endEvent()
            window.expandRecord(line: 2)
            endEvent()
            list.expandedRecord(ofLine: 1)!.text = "{"
            list.expandedRecord(ofLine: 2)!.text = "{\"id\":2}"
            window.collapseAll(nil)
            endEvent()
            #expect(list.expandedRecord(ofLine: 0) == nil)
            #expect(list.expandedRecord(ofLine: 1) != nil)
            #expect(list.expandedRecord(ofLine: 2) == nil)
            #expect(document.lineEdits.changedLines == [2])
            // One undo step brings both back.
            document.undoManager?.undo()
            #expect(list.expandedLines == [0, 1, 2])
            #expect(list.expandedRecord(ofLine: 2)?.text == "{\"id\":2}")
            #expect(document.lineEdits.isEmpty)
            document.undoManager?.redo()
            #expect(list.expandedLines == [1])
            #expect(document.lineEdits.changedLines == [2])
        }

        @Test func aChangedLineIsCheckedAgain() async throws {
            let (_, window) = try open()   // lines 3 (blank) and 5 ({bad}) have problems
            let list = try await list(window)
            #expect(await waitUntil { !window.status.isChecking && window.status.totalProblems == 2 })
            window.expandRecord(line: 0)
            list.expandedRecord(ofLine: 0)!.text = "{\"ok\":true}"
            window.collapseRecord(line: 0)
            #expect(list.problems[0] == nil)
            #expect(window.status.totalProblems == 2)
            // A duplicate key is valid, so it collapses, with a warning.
            window.expandRecord(line: 1)
            list.expandedRecord(ofLine: 1)!.text = "{\"a\":1,\"a\":2}"
            window.collapseRecord(line: 1)
            #expect(list.expandedRecord(ofLine: 1) == nil)
            #expect(list.problems[1]?.severity == .warning)
            #expect(list.problems[1]?.message.hasPrefix("Line 2:") == true)
            #expect(window.status.totalProblems == 3)
            #expect(window.status.diagnostics?.count == 3)
        }

        @Test func anInvalidRecordSavedIsCheckedAgain() async throws {
            let (document, window) = try open(Self.contents(clean: true))
            let list = try await list(window)
            #expect(await waitUntil { !window.status.isChecking })
            #expect(window.status.totalProblems == 0)
            window.expandRecord(line: 6)
            list.expandedRecord(ofLine: 6)!.text = "{\n\"id\":"
            await saved(document)
            #expect(try savedLine(document, 6) == "{ \"id\":")
            #expect(window.status.totalProblems == 1)
            #expect(window.status.diagnostics?.first?.message.hasPrefix("Line 7:") == true)
            // It stays changed, so collapsing reports its problem, but the document has nothing left to save.
            #expect(list.expandedRecord(ofLine: 6)?.isChanged == true)
            #expect(!document.hasUnautosavedChanges)
        }

        @Test func choosingPlainTextSavesAChangedRecordFirst() async throws {
            let (document, window) = try open(Self.contents(clean: true))
            let list = try await list(window)
            window.expandRecord(line: 0)
            list.expandedRecord(ofLine: 0)!.text = "{\n  \"id\": 0\n}"
            document.chooseType(Document.plainTextID)
            #expect(await waitUntil { window.surface is LargeTextView })
            #expect(window.surface.textView.string.hasPrefix("{\"id\":0}\n" + Self.record(1) + "\n"))
        }

        @Test func closingSavesAChangedRecord() async throws {
            let (document, window) = try open(Self.contents(clean: true))
            let list = try await list(window)
            window.expandRecord(line: 0)
            list.expandedRecord(ofLine: 0)!.text = "{\n  \"id\": 0\n}"
            var closed = false
            let delegate = CloseDelegate { closed = $0 }
            // As the window's close button asks first: the document saves, then closes with its windows.
            document.canClose(withDelegate: delegate,
                              shouldClose: #selector(CloseDelegate.document(_:shouldClose:contextInfo:)), contextInfo: nil)
            #expect(await waitUntil { closed })
            #expect(try savedLine(document, 0) == "{\"id\":0}")
            #expect(list.expandedRecord(ofLine: 0) != nil)   // the window hasn't closed yet
        }

        @Test func undoingACollapseAfterASaveKeepsACarriageReturnAtTheEndOfALine() async throws {
            // Line 0 ends in "\r\r\n": its text is `{"id":-1}\r`. The last line ends in "\r" with no line feed.
            let last = Self.recordCount + 1
            let (document, window) = try open("{\"id\":-1}\r\r\n" + Self.contents(clean: true) + "{\"id\":-2}\r")
            let list = try await list(window)
            for line in [0, last] {
                window.expandRecord(line: line)
                endEvent()
                list.expandedRecord(ofLine: line)!.text = "{\n  \"id\": \(line)\n}"
            }
            window.collapseAll(nil)
            endEvent()
            await saved(document)
            let written = try Data(contentsOf: try #require(document.fileURL))
            #expect(written.starts(with: Data("{\"id\":0}\r\n".utf8)))   // its CRLF ending kept
            document.undoManager?.undo()   // Collapse All Records
            endEvent()
            #expect(document.lineEdits.replacement(ofLine: 0) == "{\"id\":-1}\r")
            #expect(document.lineEdits.replacement(ofLine: last) == "{\"id\":-2}\r")
            #expect(list.expandedLines == [0, last])
            #expect(list.expandedRecord(ofLine: 0)?.original == "{\"id\":-1}\r")
            document.undoManager?.redo()
            endEvent()
            #expect(list.expandedLines.isEmpty)
            #expect(document.lineEdits.isEmpty)
        }

        @Test func undoingACollapseWithTenRecordsOpenLeavesTheLineAsItIs() async throws {
            let (document, window) = try open(Self.contents(clean: true))
            let list = try await list(window)
            for line in 0..<10 {
                window.expandRecord(line: line)
                endEvent()
            }
            list.expandedRecord(ofLine: 0)!.text = "{\"id\":100}"
            window.collapseRecord(line: 0)
            endEvent()
            #expect(document.lineEdits.replacement(ofLine: 0) == "{\"id\":100}")
            window.expandRecord(line: 10)
            endEvent()
            list.expandedRecord(ofLine: 10)!.text = "{"
            document.undoManager?.undo()   // Expand Record of line 10: invalid, so it stays
            endEvent()
            #expect(list.expandedRecord(ofLine: 10) != nil)
            document.undoManager?.undo()   // Collapse Record of line 0: ten are open, so it can't come back
            endEvent()
            // The line keeps the record's change, rather than losing it with the record left collapsed.
            #expect(document.lineEdits.replacement(ofLine: 0) == "{\"id\":100}")
            #expect(list.expandedRecord(ofLine: 0) == nil)
            #expect(document.problem == .notice(RecordListView.limitNotice))
            #expect(document.hasUnautosavedChanges)
        }

        @Test func undoingACollapseOfALineExpandedAgainLeavesTheLineAsItIs() async throws {
            let (document, window) = try open(Self.contents(clean: true))
            let list = try await list(window)
            window.expandRecord(line: 2)
            endEvent()
            list.expandedRecord(ofLine: 2)!.text = "{\"id\":2}"
            window.collapseRecord(line: 2)
            endEvent()
            window.expandRecord(line: 2)
            endEvent()
            list.expandedRecord(ofLine: 2)!.text = "{"
            document.undoManager?.undo()   // Expand Record: invalid, so it stays
            endEvent()
            document.undoManager?.undo()   // Collapse Record: the line is expanded already
            endEvent()
            #expect(document.lineEdits.replacement(ofLine: 2) == "{\"id\":2}")
            #expect(list.expandedRecord(ofLine: 2)?.original == "{\"id\":2}")
            list.expandedRecord(ofLine: 2)!.text = "{\"id\":2}"
            window.collapseRecord(line: 2)
            endEvent()
            #expect(document.lineEdits.replacement(ofLine: 2) == "{\"id\":2}")
        }

        @Test func recordsCollapseAndComeBackBeforeTheScanEnds() async throws {
            let (document, window) = try open(String(repeating: Self.contents(clean: true), count: 20))   // about 100 MB
            let list = try #require(window.surface as? RecordListView)
            #expect(await waitUntil { list.lines.count > 10 })
            let isComplete = list.lines.isComplete
            try #require(!isComplete)
            // The document has its lines once the scan ends. Expectations here leave out the list, which is large.
            let documentLines = document.lines?.count
            #expect(documentLines == 0)
            list.select(line: 3)
            let canExpand = window.isAvailable(#selector(DocumentWindowController.expandRecord(_:)))
            #expect(canExpand)
            window.expandRecord(line: 3)
            endEvent()
            list.expandedRecord(ofLine: 3)!.text = "{\"id\":3}"
            window.collapseRecord(line: 3)
            endEvent()
            let collapsed = list.expandedRecord(ofLine: 3) == nil
            #expect(collapsed)
            #expect(document.lineEdits.replacement(ofLine: 3) == "{\"id\":3}")
            document.undoManager?.undo()
            endEvent()
            let restored = list.expandedRecord(ofLine: 3)?.text
            #expect(restored == "{\"id\":3}")
            #expect(document.lineEdits.isEmpty)
        }

        @Test func savingACleanListAsPlainTextSavesOnce() async throws {
            let (document, window) = try open(Self.contents(clean: true))
            _ = try await list(window)
            let url = folder.appending(path: "copy.txt")
            let error: (any Error)? = await withCheckedContinuation { done in
                document.save(to: url, ofType: "public.data", for: .saveAsOperation) { done.resume(returning: $0) }
            }
            #expect(error == nil)
            #expect(await waitUntil { window.surface is LargeTextView })
            // No second save of the whole text after leaving the list: nothing was left to save.
            #expect(!document.hasUnautosavedChanges)
            try await Task.sleep(for: .milliseconds(100))
            #expect(!document.hasUnautosavedChanges)
            #expect(try Data(contentsOf: url) == Data(Self.contents(clean: true).utf8))
        }

        @Test func savingAChangedListAsPlainTextSavesTheChange() async throws {
            let (document, window) = try open(Self.contents(clean: true))
            let list = try await list(window)
            window.expandRecord(line: 0)
            list.expandedRecord(ofLine: 0)!.text = "{\n  \"id\": 0\n}"
            let url = folder.appending(path: "copy.txt")
            let error: (any Error)? = await withCheckedContinuation { done in
                document.save(to: url, ofType: "public.data", for: .saveAsOperation) { done.resume(returning: $0) }
            }
            #expect(error == nil)
            #expect(await waitUntil { window.surface is LargeTextView && !document.hasUnautosavedChanges })
            #expect(try String(contentsOf: url, encoding: .utf8).hasPrefix("{\"id\":0}\n" + Self.record(1) + "\n"))
            #expect(window.surface.textView.string.hasPrefix("{\"id\":0}\n"))
        }

        @Test func aLineEmptiedBySavingARecordGetsTheBlankLineWarning() async throws {
            let (document, window) = try open(Self.contents(clean: true))
            let list = try await list(window)
            #expect(await waitUntil { !window.status.isChecking })
            #expect(window.status.totalProblems == 0)
            window.expandRecord(line: 6)
            list.expandedRecord(ofLine: 6)!.text = ""
            await saved(document)
            #expect(try savedLine(document, 6) == "")
            #expect(window.status.totalProblems == 1)
            #expect(window.status.diagnostics?.first?.severity == .warning)
            #expect(window.status.diagnostics?.first?.message.hasPrefix("Line 7:") == true)
            list.expandedRecord(ofLine: 6)!.text = "{\"id\":6}"
            await saved(document)
            #expect(window.status.totalProblems == 0)
        }

        @Test func aDraftsTitleFollowsItsFirstLine() async throws {
            let document = try testController.openDraft(text: Self.contents(clean: true), type: "jsonl", display: false)
            documents.append(document)
            let url = try #require(document.fileURL)
            defer {
                try? FileManager.default.removeItem(at: url)
                try? testController.drafts.setType(nil, of: url)
            }
            document.makeWindowControllers()
            let window = try #require(document.windowControllers.first as? DocumentWindowController)
            let list = try await list(window)
            window.expandRecord(line: 0)
            list.expandedRecord(ofLine: 0)!.text = "{\"first\":true}"
            window.collapseRecord(line: 0)
            #expect(document.displayName == DraftStore.name(for: "{\"first\":true}"))
            #expect(window.window?.title == document.displayName)
        }

        // MARK: Deleting and adding rows

        @Test func deletingRowsIsOneUndoStep() async throws {
            let (document, window) = try open(Self.contents(clean: true))
            let list = try await list(window)
            let count = list.lineCount
            window.deleteLines([1, 2, 5])
            endEvent()
            #expect(list.lineCount == count - 3)
            #expect(list.rowTextForTesting(1) == Self.record(3))
            #expect(list.selectedLine == 1)
            #expect(document.hasUnautosavedChanges)
            #expect(document.undoManager?.undoActionName == "Delete Records")
            document.undoManager?.undo()
            endEvent()
            #expect(list.lineCount == count)
            #expect(list.rowTextForTesting(1) == Self.record(1))
            #expect(document.lineEdits.isEmpty)
            #expect(!document.hasUnautosavedChanges)   // back as saved
            document.updateChangeCount(.changeUndone)   // what AppKit does after Undo
            #expect(!document.appKitCountsAnEdit)
            #expect(document.undoManager?.redoActionName == "Delete Records")
            document.undoManager?.redo()
            #expect(list.lineCount == count - 3)
            #expect(list.rowTextForTesting(2) == Self.record(4))
            #expect(document.hasUnautosavedChanges)
            #expect(document.undoManager?.undoActionName == "Delete Records")
        }

        @Test func deletingOneRowIsNamedForOne() async throws {
            let (document, window) = try open(Self.contents(clean: true))
            _ = try await list(window)
            window.deleteLines([4])
            endEvent()
            #expect(document.undoManager?.undoActionName == "Delete Record")
        }

        @Test func undoingADeleteAfterTheSaveBringsTheLinesBack() async throws {
            let (document, window) = try open(Self.contents(clean: true))
            let list = try await list(window)
            window.deleteLines([0])
            endEvent()
            await saved(document)
            #expect(list.rowTextForTesting(0) == Self.record(1))
            #expect(try savedLine(document, 0) == Self.record(1))
            document.undoManager?.undo()
            #expect(list.rowTextForTesting(0) == Self.record(0))
            await saved(document)
            let text = try String(contentsOf: try #require(document.fileURL), encoding: .utf8)
            #expect(text == Self.contents(clean: true))
            // Redo after two saves deletes the line again.
            document.undoManager?.redo()
            #expect(list.rowTextForTesting(0) == Self.record(1))
            await saved(document)
            #expect(try savedLine(document, 0) == Self.record(1))
        }

        @Test func deletingAnExpandedRecordKeepsItsTextForUndo() async throws {
            let (document, window) = try open(Self.contents(clean: true))
            let list = try await list(window)
            window.expandRecord(line: 1)
            endEvent()
            let record = try #require(list.expandedRecord(ofLine: 1))
            record.editor.textView.string = "{\"changed\":true}"
            record.editor.textView.didChangeText()
            window.deleteLines([1])
            endEvent()
            #expect(list.expandedLines.isEmpty)
            #expect(list.rowTextForTesting(1) == Self.record(2))
            document.undoManager?.undo()
            endEvent()
            // The record comes back as it was, with what was typed in it, still to save.
            let back = try #require(list.expandedRecord(ofLine: 1))
            #expect(back.text == "{\"changed\":true}")
            #expect(back.isChanged)
            #expect(back.original == Self.record(1))
            #expect(document.lineEdits.isEmpty)
            #expect(document.hasUnautosavedChanges)
            document.undoManager?.redo()
            #expect(list.expandedLines.isEmpty)
            #expect(list.rowTextForTesting(1) == Self.record(2))
            document.undoManager?.undo()
            #expect(list.expandedRecord(ofLine: 1)?.text == "{\"changed\":true}")
            await saved(document)
            #expect(try savedLine(document, 1) == "{\"changed\":true}")
        }

        @Test func undoingADeleteOfAnExpandedRecordAfterASaveBringsItBack() async throws {
            let (document, window) = try open(Self.contents(clean: true))
            let list = try await list(window)
            window.expandRecord(line: 1)
            endEvent()
            list.expandedRecord(ofLine: 1)!.text = "{\"changed\":true}"
            window.deleteLines([1])
            endEvent()
            await saved(document)
            #expect(try savedLine(document, 1) == Self.record(2))
            document.undoManager?.undo()
            #expect(list.expandedRecord(ofLine: 1)?.text == "{\"changed\":true}")
            #expect(document.hasUnautosavedChanges)
            await saved(document)
            #expect(try savedLine(document, 1) == "{\"changed\":true}")
            #expect(try savedLine(document, 2) == Self.record(2))
        }

        @Test func undoingADeleteWithTenRecordsOpenKeepsTheRecordsTextInItsLine() async throws {
            let (document, window) = try open(Self.contents(clean: true))
            let list = try await list(window)
            let count = list.lineCount
            window.expandRecord(line: 0)
            endEvent()
            list.expandedRecord(ofLine: 0)!.text = "{\"id\":100}"
            window.deleteLines([0])
            endEvent()
            for line in 0..<10 { list.expand(line: line) }   // not undo steps, so the delete is undone next
            document.undoManager?.undo()   // Delete Record: no room for the record
            #expect(list.lineCount == count)
            #expect(list.expandedRecord(ofLine: 0) == nil)
            #expect(list.expandedLines == Array(1...10))
            // The line keeps what was typed in the record, rather than losing it.
            #expect(document.lineEdits.replacement(ofLine: 0) == "{\"id\":100}")
            #expect(document.problem == .notice(RecordListView.limitNotice))
            #expect(document.hasUnautosavedChanges)
            await saved(document)
            #expect(try savedLine(document, 0) == "{\"id\":100}")
        }

        @Test func problemsMoveWithTheirLines() async throws {
            let (_, window) = try open(Self.contents())   // blank line 3, invalid line 5
            let list = try await list(window)
            #expect(await waitUntil { !window.status.isChecking && window.status.totalProblems == 2 })
            window.deleteLines([0])
            endEvent()
            #expect(list.problems[3]?.message.hasPrefix("Line 4: ") == true)
            #expect(list.problems[1]?.message.hasPrefix("Line 2: ") == true)
            #expect(window.status.totalProblems == 2)
            #expect(window.status.diagnostics?.map(\.message).allSatisfy {
                $0.hasPrefix("Line 2: ") || $0.hasPrefix("Line 4: ")
            } == true)
        }

        @Test func deletingAProblemLineTakesItsProblem() async throws {
            let (document, window) = try open(Self.contents())
            let list = try await list(window)
            #expect(await waitUntil { !window.status.isChecking && window.status.totalProblems == 2 })
            window.deleteLines([4])
            endEvent()
            #expect(window.status.totalProblems == 1)
            #expect(list.problems[4] == nil)
            document.undoManager?.undo()
            #expect(window.status.totalProblems == 2)
            #expect(list.problems[4]?.severity == .error)
            #expect(list.problems[4]?.message.hasPrefix("Line 5: ") == true)
        }

        @Test func aDeleteWhileCheckingShowsProblemsOnTheLinesAsTheyAreNow() async throws {
            let (_, window) = try open(Self.contents())
            let list = try await list(window)
            window.deleteLines([0, 1])
            endEvent()
            #expect(await waitUntil { !window.status.isChecking })
            #expect(window.status.totalProblems == 2)
            #expect(list.problems[0]?.message.hasPrefix("Line 1: ") == true)   // the blank line, now first
            #expect(list.problems[2]?.message.hasPrefix("Line 3: ") == true)
            #expect(window.status.diagnostics?.map { $0.message.prefix(8) } == ["Line 1: ", "Line 3: "])
        }

        @Test func aLineLeftBlankBeforeTheEndLosesItsWarningWhenTheRecordsAfterItGo() async throws {
            let (_, window) = try open(Self.contents())
            let list = try await list(window)
            #expect(await waitUntil { !window.status.isChecking && window.status.totalProblems == 2 })
            // Everything after the blank line goes: it ends the file, and isn't before a record any more.
            window.deleteLines(IndexSet(integersIn: 3..<list.lineCount))
            endEvent()
            #expect(list.lineCount == 3)
            #expect(window.status.totalProblems == 0)
            #expect(list.problems.isEmpty)
        }

        @Test func deletingEveryRowAndUndoing() async throws {
            let (document, window) = try open(Self.contents(clean: true))
            let list = try await list(window)
            let count = list.lineCount
            list.tableView.selectAll(nil)
            window.delete(nil)
            endEvent()
            #expect(list.lineCount == 0)
            document.undoManager?.undo()
            #expect(list.lineCount == count)
            #expect(document.lineEdits.isEmpty)
            #expect(list.rowTextForTesting(count - 1) == Self.record(count - 1))
        }

        @Test func theDeleteKeyDeletesTheSelectedRowsAsAnUndoStep() async throws {
            let (document, window) = try open(Self.contents(clean: true))
            let list = try await list(window)
            list.select(line: 3)
            #expect(list.tableView.handle(key: .delete))
            endEvent()
            #expect(list.rowTextForTesting(3) == Self.record(4))
            #expect(document.undoManager?.undoActionName == "Delete Record")
        }

        @Test func deleteAndAddRecordBelowWaitForTheScan() async throws {
            let (_, window) = try open(Self.contents(clean: true))
            let list = try #require(window.surface as? RecordListView)
            let delete = NSMenuItem(title: "", action: #selector(DocumentWindowController.delete(_:)), keyEquivalent: "")
            let add = NSMenuItem(title: "", action: #selector(DocumentWindowController.addRecordBelow(_:)), keyEquivalent: "")
            list.select(line: 0)
            if !list.lines.isComplete {
                #expect(!window.validateMenuItem(delete))
                #expect(!window.validateMenuItem(add))
                let count = list.lineCount
                window.deleteLines([0])
                window.addRecordBelow(nil)
                #expect(list.lineCount == count)
            }
            _ = try await self.list(window)
            #expect(window.validateMenuItem(delete))
            #expect(window.validateMenuItem(add))
            list.tableView.deselectAll(nil)
            #expect(!window.validateMenuItem(delete))
            #expect(window.validateMenuItem(add))
        }

        @Test func addRecordBelowAddsAnEmptyExpandedRecord() async throws {
            let (document, window) = try open(Self.contents(clean: true))
            let list = try await list(window)
            let count = list.lineCount
            list.select(line: 2)
            window.addRecordBelow(nil)
            endEvent()
            #expect(list.lineCount == count + 1)
            let record = try #require(list.expandedRecord(ofLine: 3))
            #expect(record.text == "")
            #expect(list.selectedLine == 3)
            #expect(list.rowTextForTesting(4) == Self.record(3))
            #expect(document.undoManager?.undoActionName == "Add Record")
            document.undoManager?.undo()
            #expect(list.lineCount == count)
            #expect(list.expandedLines.isEmpty)
            #expect(document.lineEdits.isEmpty)
            #expect(!document.hasUnautosavedChanges)
            #expect(document.undoManager?.redoActionName == "Add Record")
            document.undoManager?.redo()
            #expect(list.lineCount == count + 1)
            #expect(list.expandedRecord(ofLine: 3)?.text == "")
        }

        @Test func undoingAnAddedRecordWithTextAndRedoingBringsItBack() async throws {
            let (document, window) = try open(Self.contents(clean: true))
            let list = try await list(window)
            list.select(line: 0)
            window.addRecordBelow(nil)
            endEvent()
            list.expandedRecord(ofLine: 1)!.text = "{\"new\":1}"
            document.undoManager?.undo()   // Add Record: the row and its record go in one step
            #expect(list.expandedLines.isEmpty)
            #expect(list.rowTextForTesting(1) == Self.record(1))
            #expect(!document.hasUnautosavedChanges)
            document.undoManager?.redo()
            #expect(list.expandedRecord(ofLine: 1)?.text == "{\"new\":1}")
            await saved(document)
            #expect(try savedLine(document, 1) == "{\"new\":1}")
            #expect(try savedLine(document, 2) == Self.record(1))
        }

        @Test func addRecordBelowWithNothingSelectedAddsAtTheEndAndSaves() async throws {
            let (document, window) = try open(Self.contents(clean: true))
            let list = try await list(window)
            list.tableView.deselectAll(nil)
            let end = list.lineCount
            window.addRecordBelow(nil)
            endEvent()
            let record = try #require(list.expandedRecord(ofLine: end))
            record.text = "{\"last\":true}"
            await saved(document)
            #expect(list.expandedRecord(ofLine: end) != nil)   // still expanded
            let text = try String(contentsOf: try #require(document.fileURL), encoding: .utf8)
            #expect(text == Self.contents(clean: true) + "{\"last\":true}\n")
        }

        @Test func aRecordAddedAtTheEndCollapsesUndoesAndRedoes() async throws {
            let (document, window) = try open(Self.contents(clean: true))
            let list = try await list(window)
            let end = list.lineCount
            list.select(line: end - 1)
            window.addRecordBelow(nil)
            endEvent()
            list.expandedRecord(ofLine: end)!.text = "{\"x\": 2}"
            window.collapseRecord(line: end)
            endEvent()
            #expect(list.expandedRecord(ofLine: end) == nil)
            #expect(document.lineEdits.text(ofLine: end, in: document.lines!) == "{\"x\":2}")
            document.undoManager?.undo()   // Collapse Record
            #expect(list.expandedRecord(ofLine: end)?.text == "{\"x\": 2}")
            document.undoManager?.redo()
            #expect(list.expandedRecord(ofLine: end) == nil)
            #expect(document.lineEdits.text(ofLine: end, in: document.lines!) == "{\"x\":2}")
            document.undoManager?.undo()   // Collapse Record
            document.undoManager?.undo()   // Add Record
            #expect(list.lineCount == end)
            #expect(list.expandedLines.isEmpty)
            #expect(document.lineEdits.isEmpty)
        }

        @Test func addRecordBelowStopsAtTenRecords() async throws {
            let (document, window) = try open(Self.contents(clean: true))
            let list = try await list(window)
            for line in 0..<10 {
                window.expandRecord(line: line)
                endEvent()
            }
            let count = list.lineCount
            let add = NSMenuItem(title: "", action: #selector(DocumentWindowController.addRecordBelow(_:)), keyEquivalent: "")
            #expect(window.validateMenuItem(add))
            window.addRecordBelow(nil)
            #expect(list.lineCount == count)
            #expect(document.problem == .notice(RecordListView.limitNotice))
        }

        @Test func addRecordBelowAfterASaveUndoes() async throws {
            let (document, window) = try open(Self.contents(clean: true))
            let list = try await list(window)
            list.select(line: 4)
            window.addRecordBelow(nil)
            endEvent()
            list.expandedRecord(ofLine: 5)!.text = "{\"new\":5}"
            await saved(document)
            #expect(try savedLine(document, 5) == "{\"new\":5}")
            document.undoManager?.undo()
            #expect(list.expandedLines.isEmpty)
            #expect(list.rowTextForTesting(5) == Self.record(5))
            await saved(document)
            let text = try String(contentsOf: try #require(document.fileURL), encoding: .utf8)
            #expect(text == Self.contents(clean: true))
        }

        @Test func anAddedRecordIsChecked() async throws {
            let (_, window) = try open(Self.contents(clean: true))
            let list = try await list(window)
            #expect(await waitUntil { !window.status.isChecking })
            list.select(line: 0)
            window.addRecordBelow(nil)
            endEvent()
            list.expandedRecord(ofLine: 1)!.text = "{bad"
            window.collapseRecord(line: 1)   // invalid: stays expanded
            list.expandedRecord(ofLine: 1)!.text = ""
            window.collapseRecord(line: 1)   // an empty record collapses to a blank line, which gets the warning
            endEvent()
            #expect(list.expandedLines.isEmpty)
            #expect(window.status.totalProblems == 1)
            #expect(list.problems[1]?.severity == .warning)
        }

        @Test func undoingADeleteKeepsTypingSavedSinceInARecordThatMoved() async throws {
            let (document, window) = try open(Self.contents(clean: true))
            let list = try await list(window)
            window.expandRecord(line: 5)
            endEvent()
            window.deleteLines([1])
            endEvent()
            list.expandedRecord(ofLine: 4)!.text = "{\"typed\":true}"
            await saved(document)
            #expect(try savedLine(document, 4) == "{\"typed\":true}")
            document.undoManager?.undo()   // Delete Record: only line 1 comes back
            endEvent()
            #expect(list.expandedRecord(ofLine: 5)?.text == "{\"typed\":true}")
            #expect(document.lineEdits.text(ofLine: 5, in: document.lines!) == "{\"typed\":true}")
            #expect(list.rowTextForTesting(1) == Self.record(1))
            await saved(document)
            #expect(try savedLine(document, 1) == Self.record(1))
            #expect(try savedLine(document, 5) == "{\"typed\":true}")
        }

        /// Empties the last line of a file without a final line break once a record added below it has made it not the
        /// last, then deletes that record: the emptied line is last again. Returns the line count before.
        func emptyALastLineWithoutABreakBehindAnAddedRecord(_ window: DocumentWindowController,
                                                            _ list: RecordListView) -> Int {
            let count = list.lineCount
            list.select(line: count - 1)
            window.addRecordBelow(nil)
            endEvent()
            window.collapseRecord(line: count)
            endEvent()
            window.expandRecord(line: count - 1)
            endEvent()
            list.expandedRecord(ofLine: count - 1)!.text = ""
            window.collapseRecord(line: count - 1)
            endEvent()
            window.deleteLines([count])
            endEvent()
            return count
        }

        @Test func anEmptiedLastLineWithoutABreakIsSavedAsAnEmptyLineAndUndoes() async throws {
            var text = Self.contents(clean: true)
            text.removeLast()   // no final line break
            let (document, window) = try open(text)
            let list = try await list(window)
            let count = emptyALastLineWithoutABreakBehindAnAddedRecord(window, list)
            #expect(document.lineEdits.replacement(ofLine: count - 1) == "")
            #expect(list.lineCount == count)
            await saved(document)
            // The empty line is written with the file's line ending, so the file has the document's lines.
            #expect(list.lineCount == count)
            #expect(document.lines?.count == count)
            let written = try String(contentsOf: try #require(document.fileURL), encoding: .utf8)
            #expect(written == String(text.dropLast(Self.record(count - 1).utf8.count)) + "\n")
            #expect(document.undoManager?.undoActionName == "Delete Record")
            document.undoManager?.undo()
            endEvent()
            #expect(list.lineCount == count + 1)
            #expect(list.rowTextForTesting(count - 1) == "")
            document.undoManager?.redo()
            endEvent()
            #expect(list.lineCount == count)
            await saved(document)
            #expect(try String(contentsOf: try #require(document.fileURL), encoding: .utf8) == written)
        }

        @Test func undoingACollapseOverAnEmptiedLastLineWithoutABreakEmptiesItAgain() async throws {
            var text = Self.contents(clean: true)
            text.removeLast()   // no final line break
            let (document, window) = try open(text)
            let list = try await list(window)
            let last = emptyALastLineWithoutABreakBehindAnAddedRecord(window, list) - 1
            window.expandRecord(line: last)
            endEvent()
            list.expandedRecord(ofLine: last)!.text = "{\"x\":1}"
            window.collapseRecord(line: last)
            endEvent()
            #expect(document.lineEdits.replacement(ofLine: last) == "{\"x\":1}")
            document.undoManager?.undo()   // Collapse: the line is empty again, its record open with what was typed
            endEvent()
            #expect(document.lineEdits.replacement(ofLine: last) == "")
            #expect(list.expandedRecord(ofLine: last)?.text == "{\"x\":1}")
        }

        @Test func undoingADeleteAfterTheLinesChangedBehindItClearsUndoAndSaysWhy() async throws {
            let (document, window) = try open(Self.contents(clean: true))
            let list = try await list(window)
            window.expandRecord(line: 0)
            endEvent()
            window.deleteLines([3])
            endEvent()
            let lines = try #require(document.lines)
            // As when another program writes the file while a save reads it back: the document has a line fewer
            // than the step left, which no undo step did.
            var edits = document.lineEdits
            edits.delete(0..<1)
            document.setLineEdits(edits)
            list.replaceLines(lines, edits: document.lineEdits)
            let count = list.lineCount
            #expect(document.undoManager?.undoActionName == "Delete Record")
            document.undoManager?.undo()
            #expect(await waitUntil { document.undoManager?.canUndo == false })
            #expect(document.undoManager?.canRedo == false)
            #expect(document.problem == .notice("Undo isn't available because the file changed."))
            #expect(list.lineCount == count)
        }

        @Test func redoingADeleteKeepsTypingSavedSinceInARecordThatMoved() async throws {
            let (document, window) = try open(Self.contents(clean: true))
            let list = try await list(window)
            window.deleteLines([1])
            endEvent()
            document.undoManager?.undo()   // Delete Record
            endEvent()
            // A new undo step would drop the redo: expand it as the list does without the window.
            list.expand(line: 5)
            list.expandedRecord(ofLine: 5)!.text = "{\"typed\":true}"
            await saved(document)
            #expect(try savedLine(document, 5) == "{\"typed\":true}")
            #expect(document.undoManager?.canRedo == true)
            document.undoManager?.redo()   // Delete Record: only line 1 goes
            endEvent()
            #expect(list.expandedRecord(ofLine: 4)?.text == "{\"typed\":true}")
            #expect(document.lineEdits.text(ofLine: 4, in: document.lines!) == "{\"typed\":true}")
            await saved(document)
            #expect(try savedLine(document, 1) == Self.record(2))
            #expect(try savedLine(document, 4) == "{\"typed\":true}")
        }

        @Test func undoingADeleteKeepsWhatAnUndoneExpandLeftInALine() async throws {
            let (document, window) = try open(Self.contents(clean: true))
            let list = try await list(window)
            window.deleteLines([1])
            endEvent()
            window.expandRecord(line: 4)
            endEvent()
            list.expandedRecord(ofLine: 4)!.text = "{\"typed\":true}"
            document.undoManager?.undo()   // Expand Record: the typing becomes the line
            #expect(document.lineEdits.text(ofLine: 4, in: document.lines!) == "{\"typed\":true}")
            document.undoManager?.undo()   // Delete Record
            #expect(document.lineEdits.text(ofLine: 5, in: document.lines!) == "{\"typed\":true}")
            #expect(document.lineEdits.text(ofLine: 1, in: document.lines!) == Self.record(1))
            #expect(document.hasUnautosavedChanges)
        }

        @Test func undoingADeleteAfterASaveKeepsTheLinesEndings() async throws {
            // CRLF for over a megabyte, so the file opens as a list, then LF: deleting the CRLF lines makes the saved
            // file's first line, whose ending new text gets, an LF one.
            let long = String(repeating: "x", count: 1000)
            let crlf = (0..<1100).map { "{\"crlf\":\($0),\"pad\":\"\(long)\"}\r\n" }.joined()
            let lf = (0..<5000).map { "{\"lf\":\($0),\"pad\":\"\(long)\"}\n" }.joined()
            let (document, window) = try open(crlf + lf)
            let list = try await list(window)
            window.deleteLines(IndexSet(integersIn: 0..<1100))
            endEvent()
            await saved(document)
            let url = try #require(document.fileURL)
            #expect(try Data(contentsOf: url) == Data(lf.utf8))
            document.undoManager?.undo()
            #expect(list.lineCount == 6100)
            await saved(document)
            #expect(try Data(contentsOf: url) == Data((crlf + lf).utf8))
        }

        @Test func theScanAndASaveKnowTheLineEndings() async throws {
            let (document, window) = try open(Self.contents(clean: true))
            _ = try await list(window)
            #expect(document.lines?.endings == [.lf])
            window.deleteLines([0])
            endEvent()
            await saved(document)
            #expect(document.lines?.endings == [.lf])   // from the writer, without a scan
        }

        @Test func undoingADeleteSelectsTheLinesThatCameBack() async throws {
            let (document, window) = try open(Self.contents(clean: true))
            let list = try await list(window)
            window.deleteLines([2, 3, 7])
            endEvent()
            #expect(list.selectedLines == IndexSet(integer: 2))
            document.undoManager?.undo()
            #expect(list.selectedLines == IndexSet([2, 3, 7]))
            document.undoManager?.redo()
            #expect(list.selectedLines == IndexSet(integer: 2))
        }

        @Test func aRecordBetweenTwoDeletedRangesMovesAndComesBack() async throws {
            let (document, window) = try open(Self.contents(clean: true))
            let list = try await list(window)
            window.expandRecord(line: 4)
            endEvent()
            list.expandedRecord(ofLine: 4)!.text = "{\"four\":4}"
            window.deleteLines(IndexSet([1, 2, 6, 7]))
            endEvent()
            #expect(list.expandedLines == [2])
            #expect(list.expandedRecord(ofLine: 2)?.text == "{\"four\":4}")
            #expect(list.rowTextForTesting(3) == Self.record(5))
            #expect(list.rowTextForTesting(4) == Self.record(8))
            document.undoManager?.undo()
            #expect(list.expandedLines == [4])
            #expect(list.expandedRecord(ofLine: 4)?.text == "{\"four\":4}")
            #expect((0..<9).filter { $0 != 4 }.allSatisfy { list.rowTextForTesting($0) == Self.record($0) })
            document.undoManager?.redo()
            #expect(list.expandedLines == [2])
        }

        @Test func undoingADeleteOfManyLinesChecksEverythingAgain() async throws {
            let (document, window) = try open(Self.contents())
            let list = try await list(window)
            #expect(await waitUntil { !window.status.isChecking && window.status.totalProblems == 2 })
            window.deleteLines(IndexSet(integersIn: 0..<2000))
            endEvent()
            #expect(window.status.totalProblems == 0)
            #expect(!window.status.isChecking)
            document.undoManager?.undo()   // 2,000 lines come back: more than are checked one by one
            #expect(window.status.isChecking)
            #expect(await waitUntil { !window.status.isChecking })
            #expect(window.status.totalProblems == 2)
            #expect(list.problems[2]?.severity == .warning)
            #expect(list.problems[4]?.severity == .error)
        }

        @Test func undoingAnAddedInvalidRecordIsOneStepWithoutAProblem() async throws {
            let (document, window) = try open(Self.contents(clean: true))
            let list = try await list(window)
            list.select(line: 2)
            window.addRecordBelow(nil)
            endEvent()
            list.expandedRecord(ofLine: 3)!.text = "{bad"
            document.undoManager?.undo()   // Add Record
            endEvent()
            #expect(list.expandedLines.isEmpty)
            #expect(list.rowTextForTesting(3) == Self.record(3))
            #expect(document.problem == nil)
            #expect(document.undoManager?.canUndo == false)
            document.undoManager?.redo()
            #expect(list.expandedRecord(ofLine: 3)?.text == "{bad")
            #expect(list.expandedRecord(ofLine: 3)?.isChanged == true)
            #expect(document.undoManager?.canRedo == false)
        }

        @Test func reloadingClearsDeleteFromUndo() async throws {
            let (document, window) = try open(Self.contents(clean: true))
            _ = try await list(window)
            window.deleteLines([0])
            endEvent()
            #expect(document.undoManager?.canUndo == true)
            try document.read(from: try #require(document.fileURL), ofType: "public.data")
            #expect(document.undoManager?.canUndo == false)
        }

        @Test func choosingPlainTextAfterADeleteClearsUndo() async throws {
            let (document, window) = try open(Self.contents(clean: true))
            _ = try await list(window)
            window.deleteLines([0])
            endEvent()
            document.chooseType(Document.plainTextID)
            #expect(await waitUntil { !(window.surface is RecordListView) })
            #expect(document.undoManager?.canUndo == false)
            let text = try String(contentsOf: try #require(document.fileURL), encoding: .utf8)
            #expect(text.hasPrefix(Self.record(1) + "\n"))
        }

        @Test func deleteAndAddRecordBelowAreOffBehindASheet() async throws {
            let (document, window) = try open(Self.contents(clean: true))
            let list = try await list(window)
            window.showWindow(nil)
            defer { document.close() }
            let parent = try #require(window.window)
            list.select(line: 1)
            let delete = #selector(DocumentWindowController.delete(_:))
            let add = #selector(DocumentWindowController.addRecordBelow(_:))
            #expect(window.isAvailable(delete) && window.isAvailable(add))
            let sheet = GoToLineSheet()
            sheet.begin(for: parent) { _ in }
            #expect(parent.attachedSheet != nil)
            #expect(!window.isAvailable(delete) && !window.isAvailable(add))
            let count = list.lineCount
            window.delete(nil)
            window.addRecordBelow(nil)
            #expect(list.lineCount == count)
            parent.endSheet(try #require(parent.attachedSheet))
        }

        @Test func expandRecordIsOnForABlankLine() async throws {
            let (_, window) = try open()   // line 3 is blank
            let list = try await list(window)
            let expand = NSMenuItem(title: "", action: #selector(DocumentWindowController.expandRecord(_:)), keyEquivalent: "")
            list.select(line: 2)
            #expect(window.validateMenuItem(expand))
            window.expandRecord(expand)
            #expect(list.expandedRecord(ofLine: 2)?.text == "")
        }

        @Test func theMenusHaveDeleteAndAddRecordBelow() throws {
            _ = NSApplication.shared   // the menu's language menu asks NSApp
            let menu = MainMenu(controller: testController).menu
            let edit = try #require(menu.items.first { $0.title == "Edit" }?.submenu)
            let delete = try #require(edit.items.first { $0.title == "Delete" })
            #expect(delete.action == #selector(DocumentWindowController.delete(_:)))
            let view = try #require(menu.items.first { $0.title == "View" }?.submenu)
            let add = try #require(view.items.first { $0.title == "Add Record Below" })
            #expect(add.action == #selector(DocumentWindowController.addRecordBelow(_:)))
            #expect(add.keyEquivalent == "\r")
            #expect(add.keyEquivalentModifierMask == .command)
            #expect(PaletteEntry.shortcut(of: add) == "⌘↩")
            func all(_ menu: NSMenu) -> [NSMenuItem] { menu.items.flatMap { [$0] + ($0.submenu.map(all) ?? []) } }
            #expect(all(menu).count { $0.keyEquivalent == "\r" && $0.keyEquivalentModifierMask == .command } == 1)
        }

        @Test func addRecordBelowIsOffInTheEditor() throws {
            let (_, window) = try open("{\"a\":1}\n", name: "small.jsonl")
            #expect(!window.isAvailable(#selector(DocumentWindowController.addRecordBelow(_:))))
        }

        // MARK: Format and Sort Keys

        static func spaced(_ n: Int) -> String {
            "{ \"name\": \"row \(n)\", \"id\": \(n), \"pad\": \"" + String(repeating: "x", count: 60) + "\" }"
        }

        static func formatted(_ n: Int) -> String {
            "{\"name\":\"row \(n)\",\"id\":\(n),\"pad\":\"" + String(repeating: "x", count: 60) + "\"}"
        }

        static func spacedContents() -> String {
            (0..<recordCount).map(spaced).joined(separator: "\n") + "\n"
        }

        static let formatNotice = "Undoing Format also removed changes made after it. Choose Redo to bring them back."

        /// Holds a change to every line at its first line until the test opens it; later lines go through.
        final class LineGate: Sendable {
            private let state = Mutex((started: false, isOpen: false))
            private let gate = DispatchSemaphore(value: 0)

            var hasStarted: Bool { state.withLock { $0.started } }

            func open() {
                let wasOpen = state.withLock { state in
                    defer { state.isOpen = true }
                    return state.isOpen
                }
                if !wasOpen { gate.signal() }
            }

            func pass(_ line: String) -> String {
                let isOpen = state.withLock { state in
                    state.started = true
                    return state.isOpen
                }
                if !isOpen {
                    gate.wait()
                    gate.signal()   // for any other line waiting
                }
                return line
            }

            /// Format's change, held.
            var format: @Sendable (String) throws -> String {
                let expander = BundleRegistry.builtIn.bundle(id: "jsonl")!.recordExpander!
                return { [self] line in try expander.collapse(pass(line)) }
            }
        }

        /// Starts Format with its change held at the first line, and waits until it gets there.
        func startHeldFormat(_ window: DocumentWindowController, gate: LineGate) async -> Task<Void, Never> {
            let running = Task { await window.changeEveryLineForTesting(actionName: "Format", gate.format) }
            #expect(await waitUntil { gate.hasStarted })
            return running
        }

        @Test func formatRewritesEveryLineAsOneUndoStep() async throws {
            var lines = (0..<Self.recordCount).map(Self.spaced)
            lines.insert("", at: 3)
            let (document, window) = try open(lines.joined(separator: "\n") + "\n")
            let list = try await list(window)
            #expect(window.isAvailable(#selector(DocumentWindowController.formatDocument(_:))))
            await window.format()
            endEvent()
            #expect(list.lineCount == Self.recordCount)
            #expect(list.rowTextForTesting(0) == Self.formatted(0))
            #expect(await waitUntil { !window.status.isChecking })
            #expect(window.status.totalProblems == 0)
            #expect(window.status.work == nil)
            #expect(document.undoManager?.undoActionName == "Format")
            await saved(document)
            let text = try String(contentsOf: try #require(document.fileURL), encoding: .utf8)
            #expect(!text.contains(" \"id\"") && !text.contains("\n\n"))
            #expect(text.hasPrefix(Self.formatted(0) + "\n"))
            document.undoManager?.undo()
            #expect(list.rowTextForTesting(0) == Self.spaced(0))
            #expect(list.lineCount == Self.recordCount + 1)
            await window.undoNoticeCheckForTesting?.value
            #expect(document.problem == nil)   // nothing made after Format went
            await saved(document)
            #expect(try String(contentsOf: try #require(document.fileURL), encoding: .utf8) == lines.joined(separator: "\n") + "\n")
            document.undoManager?.redo()
            #expect(list.rowTextForTesting(0) == Self.formatted(0))
            #expect(list.lineCount == Self.recordCount)
        }

        @Test func undoingFormatBeforeASaveReadsTheFileAgain() async throws {
            let (document, window) = try open(Self.spacedContents())
            let list = try await list(window)
            await window.format()
            endEvent()
            #expect(!document.lineEdits.isEmpty)
            #expect(document.hasUnautosavedChanges)
            document.undoManager?.undo()
            #expect(document.lineEdits.isEmpty)
            #expect(!document.hasUnautosavedChanges)
            #expect(list.rowTextForTesting(5) == Self.spaced(5))
        }

        @Test func formatChangesNothingWhileALineIsInvalid() async throws {
            let (document, window) = try open(Self.contents())   // "{bad}" on line 5
            let list = try await list(window)
            await window.format()
            #expect(document.lineEdits.isEmpty)
            #expect(list.selectedLine == 4)
            #expect(document.undoManager?.canUndo == false)
            #expect(!list.isReadOnly)
            #expect(window.status.work == nil)
        }

        @Test func formatChangesNothingWhileALineIsNotValidUTF8() async throws {
            var data = Data(Self.contents(clean: true).utf8)
            data.append(contentsOf: [0x7B, 0x22, 0x61, 0x22, 0x3A, 0x22, 0xFF, 0x22, 0x7D, 0x0A])   // {"a":"\xFF"}
            let (document, window) = try open(data)
            let list = try await list(window)
            #expect(list.lineCount == Self.recordCount + 1)
            await window.format()
            #expect(document.lineEdits.isEmpty)
            #expect(list.selectedLine == Self.recordCount)
            #expect(document.undoManager?.canUndo == false)
            // The checker reads the line as valid, so the message shows here.
            #expect(document.problem == .notice("Line \(Self.recordCount + 1): Not valid UTF-8."))
        }

        @Test func formatRefusingAnUnchangedExpandedRecordsLineSelectsTheRecordWithoutTheLinesRange() async throws {
            var data = Data(Self.contents(clean: true).utf8)
            data.append(contentsOf: [0x7B, 0x22, 0x61, 0x22, 0x3A, 0x22, 0xFF, 0x22, 0x7D, 0x0A])   // {"a":"\xFF"}
            let (document, window) = try open(data)
            let list = try await list(window)
            let line = Self.recordCount
            window.expandRecord(line: line)
            endEvent()
            let record = try #require(list.expandedRecord(ofLine: line))
            #expect(!record.isChanged)
            await window.format()
            #expect(document.lineEdits.isEmpty)
            #expect(list.selectedLine == line)
            #expect(window.window?.firstResponder === record.editor.textView)
            #expect(record.editor.textView.selectedRange() == NSRange(location: 0, length: 0))
            #expect(document.problem == .notice("Line \(line + 1): Not valid UTF-8."))
        }

        @Test func sortKeysRunsOnTheList() async throws {
            let (document, window) = try open(Self.spacedContents())
            let list = try await list(window)
            let command = try #require(window.commands.first { $0.id == "jsonl.sortKeys" })
            await window.run(command)
            endEvent()
            #expect(list.rowTextForTesting(0).hasPrefix("{\"id\":0,\"name\":\"row 0\""))
            #expect(document.undoManager?.undoActionName == "Sort Keys")
        }

        @Test func theListOffersOnlyCommandsThatWorkALineAtATime() async throws {
            let (_, window) = try open(Self.contents(clean: true))
            _ = try await list(window)
            #expect(window.commands.map(\.id) == ["jsonl.sortKeys"])
            let (_, small) = try open("{\"a\":1}\n", name: "small.json")
            #expect(small.commands.count == small.bundle?.commands.count)
            #expect(small.commands.count > 1)
        }

        @Test func formatIncludesWhatWasTypedInExpandedRecords() async throws {
            let (document, window) = try open(Self.contents(clean: true))
            let list = try await list(window)
            window.expandRecord(line: 0)
            endEvent()
            let record = try #require(list.expandedRecord(ofLine: 0))
            record.editor.textView.string = "{ \"typed\" : 1 }"
            record.editor.textView.didChangeText()
            await window.format()
            endEvent()
            #expect(list.expandedLines.isEmpty)
            #expect(list.rowTextForTesting(0) == "{\"typed\":1}")
            // Undo brings the record back as it was, with what was typed in it.
            document.undoManager?.undo()
            let back = try #require(list.expandedRecord(ofLine: 0))
            #expect(back.text == "{ \"typed\" : 1 }")
            #expect(list.rowTextForTesting(1) == Self.record(1))
            #expect(document.problem == nil)
            // Still to save, or saved already if an autosave came during Format.
            await saved(document)
            #expect(try savedLine(document, 0) == "{\"typed\":1}")
        }

        @Test func anInvalidExpandedRecordStopsFormat() async throws {
            let (document, window) = try open(Self.contents(clean: true))
            let list = try await list(window)
            window.expandRecord(line: 2)
            endEvent()
            let record = try #require(list.expandedRecord(ofLine: 2))
            record.editor.textView.string = "{\"typed\": }"
            record.editor.textView.didChangeText()
            await window.format()
            #expect(list.expandedRecord(ofLine: 2) != nil)
            #expect(list.selectedLine == 2)
            #expect(window.window?.firstResponder === record.editor.textView)
            #expect(document.lineEdits.isEmpty)
            #expect(document.undoManager?.undoActionName == "Expand Record")
        }

        @Test func theListIsReadOnlyWhileFormatRuns() async throws {
            let (document, window) = try open(Self.spacedContents())
            let list = try await list(window)
            window.expandRecord(line: 1)
            endEvent()
            list.select(line: 1)
            let gate = LineGate()
            let running = await startHeldFormat(window, gate: gate)
            #expect(window.isFormattingForTesting)
            #expect(list.isReadOnly)
            #expect(window.status.work?.hasPrefix("Format…") == true)
            for action in [#selector(DocumentWindowController.delete(_:)),
                           #selector(DocumentWindowController.addRecordBelow(_:)),
                           #selector(DocumentWindowController.formatDocument(_:)),
                           #selector(DocumentWindowController.expandRecord(_:)),
                           #selector(DocumentWindowController.collapseRecord(_:)),
                           #selector(DocumentWindowController.collapseAll(_:))] {
                #expect(!window.isAvailable(action), "\(action)")
            }
            // Undo is off, so no step changes the lines under the work.
            #expect(document.undoManager?.canUndo == false)
            document.undoManager?.undo()
            #expect(list.expandedRecord(ofLine: 1) != nil)
            window.collapseRecord(line: 1)
            #expect(list.expandedRecord(ofLine: 1) != nil)
            gate.open()
            await running.value
            endEvent()
            #expect(!window.isFormattingForTesting)
            #expect(!list.isReadOnly)
            #expect(window.status.work == nil)
            #expect(list.rowTextForTesting(1) == Self.formatted(1))
            #expect(document.undoManager?.canUndo == true)
            #expect(window.isAvailable(#selector(DocumentWindowController.formatDocument(_:))))
        }

        @Test func reloadingWhileFormatRunsDropsIt() async throws {
            let (document, window) = try open(Self.spacedContents())
            _ = try await list(window)
            let gate = LineGate()
            let running = await startHeldFormat(window, gate: gate)
            try document.read(from: try #require(document.fileURL), ofType: "public.data")
            #expect(!window.isFormattingForTesting)
            #expect(window.status.work == nil)
            gate.open()
            await running.value
            let list = try await list(window)
            #expect(document.lineEdits.isEmpty)
            #expect(list.rowTextForTesting(0) == Self.spaced(0))
            #expect(!list.isReadOnly)
            #expect(document.undoManager?.canUndo == false)
            #expect(document.undoManager?.canRedo == false)
        }

        @Test func closingWhileFormatRunsDropsItAndItsFile() async throws {
            let before = try formatFiles()
            let (document, window) = try open(Self.spacedContents())
            _ = try await list(window)
            let gate = LineGate()
            let running = await startHeldFormat(window, gate: gate)
            #expect(try formatFiles().count == before.count + 1)
            document.close()
            gate.open()
            await running.value
            #expect(document.lineEdits.isEmpty)
            #expect(try formatFiles() == before)
        }

        /// The files Format is writing.
        func formatFiles() throws -> Set<String> {
            let folder = DocumentWindowController.formatFolder
            guard FileManager.default.fileExists(atPath: folder.path) else { return [] }
            return Set(try FileManager.default.contentsOfDirectory(atPath: folder.path))
        }

        @Test func formatWritesInItsOwnFolderWhoseOldFilesAreSwept() throws {
            let folder = DocumentWindowController.formatFolder
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let old = folder.appending(path: "plainview-old-\(UUID().uuidString).jsonl")
            let new = folder.appending(path: "plainview-new-\(UUID().uuidString).jsonl")
            try Data("{}".utf8).write(to: old)
            try Data("{}".utf8).write(to: new)
            defer { try? FileManager.default.removeItem(at: new) }
            try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-2 * 86_400)],
                                                  ofItemAtPath: old.path)
            DocumentWindowController.sweepFormatFolder()
            #expect(!FileManager.default.fileExists(atPath: old.path))
            #expect(FileManager.default.fileExists(atPath: new.path))
        }

        static func stoppedNotice(_ action: String) -> String {
            "\(action) stopped because the document changed while it ran. Choose \(action) again."
        }

        @Test func aChangeDuringFormatStopsItWithANotice() async throws {
            let (document, window) = try open(Self.spacedContents())
            _ = try await list(window)
            let gate = LineGate()
            let running = await startHeldFormat(window, gate: gate)
            document.replaceLine(0, with: "{\"x\":1}")
            gate.open()
            await running.value
            endEvent()
            // Read from whichever file is mapped now: an autosave may have come.
            let lines = try #require(document.lines)
            #expect(document.lineEdits.text(ofLine: 0, in: lines) == "{\"x\":1}")
            #expect(document.lineEdits.text(ofLine: 1, in: lines) == Self.spaced(1))
            #expect(document.undoManager?.undoActionName != "Format")
            #expect(document.problem == .notice(Self.stoppedNotice("Format")))
            #expect(!window.isFormattingForTesting && window.status.work == nil)
        }

        @Test func tryingASaveAgainDuringFormatLeavesItToApply() async throws {
            let (document, window) = try open(Self.spacedContents())
            let list = try await list(window)
            window.deleteLines([0])
            endEvent()
            let gate = LineGate()
            let running = await startHeldFormat(window, gate: gate)
            // Counted as an edit, so it saves, but the text is as it was.
            document.retrySave()
            #expect(await waitUntil { document.lineEdits.isEmpty && !document.hasUnautosavedChanges })
            gate.open()
            await running.value
            endEvent()
            #expect(list.rowTextForTesting(0) == Self.formatted(1))
            #expect(document.undoManager?.undoActionName == "Format")
            #expect(document.problem == nil)
        }

        @Test func theStopButtonStopsFormat() async throws {
            let before = try formatFiles()
            let (document, window) = try open(Self.spacedContents())
            let list = try await list(window)
            window.expandRecord(line: 1)
            endEvent()
            let gate = LineGate()
            let running = await startHeldFormat(window, gate: gate)
            #expect(window.status.workAction == "Format")
            window.pressStopButtonForTesting()
            #expect(!window.isFormattingForTesting)
            #expect(!list.isReadOnly)
            #expect(window.status.work == nil)
            #expect(document.undoManager?.canUndo == true)
            gate.open()
            await running.value
            #expect(document.lineEdits.isEmpty)
            #expect(list.rowTextForTesting(0) == Self.spaced(0))
            #expect(document.problem == nil)
            #expect(document.undoManager?.undoActionName == "Expand Record")
            #expect(await waitUntil { (try? self.formatFiles()) == before })
        }

        @Test func commandPeriodStopsFormat() async throws {
            _ = NSApplication.shared
            let menu = MainMenu(controller: testController).menu
            let view = try #require(menu.items.first { $0.title == "View" }?.submenu)
            let stop = try #require(view.items.first { $0.action == #selector(DocumentWindowController.stopLineWork(_:)) })
            #expect(stop.keyEquivalent == "." && stop.keyEquivalentModifierMask == .command)
            let (document, window) = try open(Self.spacedContents())
            _ = try await list(window)
            #expect(!window.validateMenuItem(stop))
            let gate = LineGate()
            let running = await startHeldFormat(window, gate: gate)
            #expect(window.validateMenuItem(stop))
            #expect(stop.title == "Stop Format")
            window.stopLineWork(stop)
            #expect(!window.isFormattingForTesting)
            #expect(!window.validateMenuItem(stop))
            gate.open()
            await running.value
            #expect(document.lineEdits.isEmpty)
            #expect(document.problem == nil)
        }

        @Test func escapeInTheTableStopsFormat() async throws {
            let (document, window) = try open(Self.spacedContents())
            let list = try await list(window)
            #expect(!list.tableView.handle(key: .escape))
            let gate = LineGate()
            let running = await startHeldFormat(window, gate: gate)
            #expect(list.tableView.handle(key: .escape))
            #expect(!window.isFormattingForTesting)
            gate.open()
            await running.value
            #expect(document.lineEdits.isEmpty)
            #expect(document.problem == nil)
        }

        @Test func undoAndRedoOfFormatKeepTheSelectedLine() async throws {
            let (document, window) = try open(Self.spacedContents())
            let list = try await list(window)
            list.select(line: 5)
            await window.format()
            endEvent()
            #expect(list.selectedLine == 5)
            document.undoManager?.undo()
            #expect(list.selectedLine == 5)
            document.undoManager?.redo()
            #expect(list.selectedLine == 5)
        }

        @Test func formatStillAppliesAfterASaveDuringIt() async throws {
            let (document, window) = try open(Self.spacedContents())
            let list = try await list(window)
            window.deleteLines([0])
            endEvent()
            let gate = LineGate()
            let running = await startHeldFormat(window, gate: gate)
            await saved(document)
            #expect(try savedLine(document, 0) == Self.spaced(1))
            #expect(document.lineEdits.isEmpty)
            gate.open()
            await running.value
            endEvent()
            #expect(list.rowTextForTesting(0) == Self.formatted(1))
            #expect(document.undoManager?.undoActionName == "Format")
            document.undoManager?.undo()
            #expect(list.rowTextForTesting(0) == Self.spaced(1))
            document.undoManager?.undo()
            #expect(list.rowTextForTesting(0) == Self.spaced(0))
        }

        @Test func formatsProgressIsDroppedOnceItEnds() async throws {
            let (_, window) = try open(Self.spacedContents())
            _ = try await list(window)
            await window.format()
            // Every progress report was queued on the main queue before the result: none is left to show.
            await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }
            #expect(window.status.work == nil)
            #expect(window.status.workProgress == nil)
        }

        @Test func theStatusNamesTheWorkAndHowFarItHasGot() {
            let status = WindowStatus()
            #expect(status.work == nil && status.stopTitle == "Stop" && status.workAccessibilityValue == nil)
            status.workAction = "Format"
            #expect(status.work == "Format…")
            #expect(status.stopTitle == "Stop Format")
            status.workProgress = 0.456
            #expect(status.work == "Format… 45%")
            #expect(status.workAccessibilityValue == "45 percent")
        }

        @Test func theStopItemIsPlainStopWhenNoWindowNamesIt() throws {
            _ = NSApplication.shared
            let main = MainMenu(controller: testController)
            let view = try #require(main.menu.items.first { $0.title == "View" }?.submenu)
            let stop = try #require(view.items.first { $0.action == #selector(DocumentWindowController.stopLineWork(_:)) })
            stop.title = "Stop Format"
            main.menuNeedsUpdate(view)
            #expect(stop.title == "Stop")
            #expect(view.items.contains { $0.title == "Add Record Below" })
        }

        @Test func undoKeepsOnlyADigestOfWhatFormatWrote() async throws {
            let (document, window) = try open(Self.spacedContents())
            _ = try await list(window)
            await window.format()
            endEvent()
            let lines = try #require(document.lines)
            let digest = try #require(window.lastChangeDigest)
            #expect(digest.count == Self.recordCount)
            #expect(LineDocument(lines: lines, edits: document.lineEdits).digest() == digest)
            // After a save the document reads the file it wrote, and the digest still says nothing changed.
            await saved(document)
            #expect(document.lineEdits.isEmpty)
            #expect(LineDocument(lines: try #require(document.lines)).digest() == digest)
            document.undoManager?.undo()
            await window.undoNoticeCheckForTesting?.value
            #expect(document.problem == nil)
        }

        @Test func changingTheTypeDuringFormatStopsIt() async throws {
            let (document, window) = try open(Self.spacedContents())
            _ = try await list(window)
            window.deleteLines([0])   // unsaved, so leaving the list saves first
            endEvent()
            let gate = LineGate()
            let running = await startHeldFormat(window, gate: gate)
            document.chooseType(Document.plainTextID)
            #expect(!window.isFormattingForTesting)
            gate.open()
            await running.value
            #expect(await waitUntil { window.surface is LargeTextView })
            #expect(document.undoManager?.canUndo == false)
            let text = try String(contentsOf: try #require(document.fileURL), encoding: .utf8)
            #expect(text.hasPrefix(Self.spaced(1) + "\n"))
            #expect(document.problem == nil)
        }

        @Test func savingAsAnotherTypeDuringFormatStopsIt() async throws {
            let (document, window) = try open(Self.spacedContents())
            _ = try await list(window)
            let gate = LineGate()
            let running = await startHeldFormat(window, gate: gate)
            let url = folder.appending(path: "copy.txt")
            let error: (any Error)? = await withCheckedContinuation { done in
                document.save(to: url, ofType: "public.data", for: .saveAsOperation) { done.resume(returning: $0) }
            }
            #expect(error == nil)
            #expect(await waitUntil { window.surface is LargeTextView })
            #expect(!window.isFormattingForTesting)
            gate.open()
            await running.value
            #expect(window.surface is LargeTextView)
            #expect(try String(contentsOf: url, encoding: .utf8) == Self.spacedContents())
        }

        @Test func aChangeOnDiskDuringFormatStopsItWithANotice() async throws {
            let (document, window) = try open(Self.spacedContents())
            _ = try await list(window)
            let gate = LineGate()
            let running = await startHeldFormat(window, gate: gate)
            let url = try #require(document.fileURL)
            try Data((Self.spaced(7) + "\n" + Self.spacedContents()).utf8).write(to: url)
            try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(60)], ofItemAtPath: url.path)
            document.checkDisk()
            #expect(!window.isFormattingForTesting)
            #expect(document.problem == .notice("Format stopped because the file changed on disk."))
            gate.open()
            await running.value
            let list = try await list(window)
            #expect(list.rowTextForTesting(0) == Self.spaced(7))
            #expect(document.lineEdits.isEmpty)
        }

        @Test func formatAppliedWhileASaveWritesIsSavedAgainAndUndoes() async throws {
            let (document, window) = try open(Self.spacedContents())
            let list = try await list(window)
            window.deleteLines([0])
            endEvent()
            let gate = LineGate()
            let running = await startHeldFormat(window, gate: gate)
            // The save takes its snapshot, then waits while Format's result comes in.
            let writing = DispatchSemaphore(value: 0)
            let release = DispatchSemaphore(value: 0)
            document.beforeNextLineWriteForTesting {
                writing.signal()
                _ = release.wait(timeout: .now() + 10)
            }
            let saving = Task { await saved(document) }
            #expect(await waitUntil { writing.wait(timeout: .now()) == .success })
            gate.open()
            await running.value
            endEvent()
            #expect(list.rowTextForTesting(0) == Self.formatted(1))
            release.signal()
            await saving.value
            // Lines moved during that save, so it saves again.
            #expect(await waitUntil { !document.hasUnautosavedChanges })
            #expect(try savedLine(document, 0) == Self.formatted(1))
            document.undoManager?.undo()
            #expect(list.rowTextForTesting(0) == Self.spaced(1))
            await saved(document)
            #expect(try savedLine(document, 0) == Self.spaced(1))
            #expect(try savedLine(document, 1) == Self.spaced(2))
        }

        @Test func twoWindowsFormatAtOnce() async throws {
            let before = try formatFiles()
            let (first, one) = try open(Self.spacedContents(), name: "one.jsonl")
            let (second, two) = try open(Self.spacedContents(), name: "two.jsonl")
            let lists = (try await list(one), try await list(two))
            let a = Task { await one.format() }
            let b = Task { await two.format() }
            _ = await (a.value, b.value)
            endEvent()
            #expect(lists.0.rowTextForTesting(3) == Self.formatted(3))
            #expect(lists.1.rowTextForTesting(3) == Self.formatted(3))
            #expect(first.undoManager?.undoActionName == "Format")
            #expect(second.undoManager?.undoActionName == "Format")
            #expect(try formatFiles() == before)
        }

        @Test func quittingDeletesTheFilesFormatIsWriting() async throws {
            let before = try formatFiles()
            let (document, window) = try open(Self.spacedContents())
            _ = try await list(window)
            let gate = LineGate()
            let running = await startHeldFormat(window, gate: gate)
            #expect(try formatFiles().count == before.count + 1)
            DocumentWindowController.removeFormatFilesInFlight()
            #expect(try formatFiles() == before)
            document.close()
            gate.open()
            await running.value
        }

        @Test func undoingFormatSaysWhenItRemovesChangesMadeAfterIt() async throws {
            let (document, window) = try open(Self.spacedContents())
            let list = try await list(window)
            await window.format()
            endEvent()
            window.expandRecord(line: 0)
            endEvent()
            list.expandedRecord(ofLine: 0)!.text = "{\"typed\":1}"
            endEvent()
            document.undoManager?.undo()   // the expand: what was typed stays in the line
            endEvent()
            #expect(list.rowTextForTesting(0) == "{\"typed\":1}")
            #expect(document.undoManager?.undoActionName == "Format")
            document.undoManager?.undo()
            #expect(list.rowTextForTesting(0) == Self.spaced(0))
            // Worked out in the background, as it may read the whole file.
            #expect(await waitUntil { document.problem == .notice(Self.formatNotice) })
            document.undoManager?.redo()
            #expect(list.rowTextForTesting(0) == "{\"typed\":1}")
        }

        @Test func undoingFormatSaysWhenItRemovesAnOpenRecordsChanges() async throws {
            let (document, window) = try open(Self.spacedContents())
            let list = try await list(window)
            await window.format()
            endEvent()
            window.expandRecord(line: 0)
            endEvent()
            list.expandedRecord(ofLine: 0)!.text = "{bad"
            endEvent()
            document.undoManager?.undo()   // the expand, which can't collapse an invalid record
            endEvent()
            #expect(list.expandedRecord(ofLine: 0) != nil)
            document.dismissNotice()
            #expect(document.undoManager?.undoActionName == "Format")
            document.undoManager?.undo()
            #expect(list.rowTextForTesting(1) == Self.spaced(1))
            // Known at once, without reading the lines.
            #expect(document.problem == .notice(Self.formatNotice))
        }

        @Test func undoingFormatAfterUndoingADeleteSaysNothing() async throws {
            let (document, window) = try open(Self.spacedContents())
            let list = try await list(window)
            await window.format()
            endEvent()
            window.deleteLines([1, 2])
            endEvent()
            document.undoManager?.undo()
            endEvent()
            document.undoManager?.undo()
            #expect(list.rowTextForTesting(1) == Self.spaced(1))
            await window.undoNoticeCheckForTesting?.value
            #expect(document.problem == nil)
        }

        /// A whole-file step whose change adds `suffix` to every line, then a save.
        func step(_ window: DocumentWindowController, _ document: Document, _ name: String, adding suffix: String) async {
            await window.changeEveryLineForTesting(actionName: name) { $0 + suffix }
            endEvent()
            await saved(document)
        }

        @Test func onlyTheLastThreeWholeFileStepsCanBeUndone() async throws {
            let (document, window) = try open(Self.contents(clean: true))
            let list = try await list(window)
            for (n, suffix) in [" ", "  ", "   ", "    "].enumerated() {
                await step(window, document, "Step \(n + 1)", adding: suffix)
            }
            #expect(window.heldFileStepsForTesting == 3)
            #expect(window.releasedFileStepsForTesting == 1)
            // Each step added to what the one before left.
            let last = list.rowTextForTesting(0)   // 1 + 2 + 3 + 4 spaces added
            for spaces in [6, 3, 1] {
                document.undoManager?.undo()
                endEvent()
                #expect(list.rowTextForTesting(0) == String(last.dropLast(10 - spaces)))
            }
            let before = list.rowTextForTesting(0)
            #expect(document.undoManager?.undoActionName == "Step 1")
            document.undoManager?.undo()
            endEvent()
            #expect(list.rowTextForTesting(0) == before)
            #expect(document.problem == .notice("Can't undo Step 1: Plainview keeps only the last 3 large changes, to save disk space."))
            #expect(await waitUntil { document.undoManager?.canUndo == false && document.undoManager?.canRedo == false })
        }

        @Test func smallStepsDontCountTowardTheLimit() async throws {
            let (document, window) = try open(Self.contents(clean: true))
            let list = try await list(window)
            await step(window, document, "Step 1", adding: " ")
            window.deleteLines([1, 2])
            endEvent()
            await step(window, document, "Step 2", adding: " ")
            window.deleteLines([1])
            endEvent()
            await step(window, document, "Step 3", adding: " ")
            #expect(window.heldFileStepsForTesting == 3)
            #expect(window.releasedFileStepsForTesting == 0)
            for _ in 0..<5 {
                document.undoManager?.undo()
                endEvent()
            }
            #expect(list.rowTextForTesting(1) == Self.record(1))
            #expect(list.lineCount == Self.recordCount)
            #expect(document.problem == nil)
        }

        @Test func undoingAndRedoingNeverHoldsMoreThanThreeSteps() async throws {
            let (document, window) = try open(Self.contents(clean: true))
            let list = try await list(window)
            for n in 1...5 { await step(window, document, "Step \(n)", adding: " ") }
            #expect(window.releasedFileStepsForTesting == 2)
            let last = list.rowTextForTesting(0)
            for _ in 0..<3 {
                document.undoManager?.undo()
                endEvent()
                #expect(window.heldFileStepsForTesting <= 3)
            }
            for _ in 0..<3 {
                document.undoManager?.redo()
                endEvent()
                #expect(window.heldFileStepsForTesting <= 3)
            }
            #expect(list.rowTextForTesting(0) == last)
            #expect(window.releasedFileStepsForTesting == 2)
            #expect(document.problem == nil)
        }

        @Test func redoingAReleasedStepSaysSo() async throws {
            let (document, window) = try open(Self.contents(clean: true))
            let list = try await list(window)
            await step(window, document, "Step 1", adding: " ")
            document.undoManager?.undo()
            endEvent()
            let undone = list.rowTextForTesting(0)
            // Three other steps can't be made without clearing redo, so release it as the limit would.
            window.releaseFileStepsForTesting()
            document.undoManager?.redo()
            endEvent()
            #expect(list.rowTextForTesting(0) == undone)
            #expect(document.problem == .notice("Can't redo Step 1: Plainview keeps only the last 3 large changes, to save disk space."))
            #expect(await waitUntil { document.undoManager?.canUndo == false && document.undoManager?.canRedo == false })
        }

        @Test func aNoticeKeepsTheSelectedRowInView() async throws {
            let (document, window) = try open(Self.contents(clean: true))
            let list = try await list(window)
            let table = try #require(list.scrollView.documentView as? NSTableView)
            window.window?.contentView?.layoutSubtreeIfNeeded()
            list.select(line: list.lineCount - 1)
            let row = table.selectedRow
            /// Up and down: a long row is wider than the window.
            func isInView(_ row: Int) -> Bool {
                let (rect, visible) = (table.rect(ofRow: row), table.visibleRect)
                return rect.minY >= visible.minY && rect.maxY <= visible.maxY
            }
            #expect(isInView(row))
            document.show(notice: "Line \(list.lineCount): Expected a key in double quotes.")
            window.window?.contentView?.layoutSubtreeIfNeeded()
            #expect(isInView(row))
        }

        @Test func formatAndCommandsAreInTheListsMenus() async throws {
            _ = NSApplication.shared
            let (_, window) = try open(Self.contents(clean: true))
            _ = try await list(window)
            let menu = MainMenu(controller: testController)
            menu.updateLanguageMenu(for: window)
            #expect(menu.languageMenu.items.map(\.title) == ["Format", "", "Sort Keys"])
        }
    }
}

/// Hears whether a document can close.
private final class CloseDelegate: NSObject {
    let done: (Bool) -> Void

    init(_ done: @escaping (Bool) -> Void) { self.done = done }

    @objc func document(_ document: NSDocument, shouldClose: Bool, contextInfo: UnsafeMutableRawPointer?) { done(shouldClose) }
}
