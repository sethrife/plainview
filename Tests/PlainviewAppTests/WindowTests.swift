import AppKit
import Testing
import PlainviewEditor
import PlainviewKit
@testable import PlainviewApp

extension AppTests {
    @MainActor @Suite(.serialized) final class WindowTests {
        let folder = FileManager.default.temporaryDirectory
            .appending(path: "plainview-windows-\(UUID().uuidString)").resolvingSymlinksInPath()

        init() throws {
            _ = testController
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }

        /// Opens a document with a window that is never shown.
        func open(_ contents: String) throws -> (Document, DocumentWindowController, URL) {
            let url = folder.appending(path: "a.txt")
            try Data(contents.utf8).write(to: url)
            let document = try Document(contentsOf: url, ofType: "public.data")
            testController.addDocument(document)
            document.makeWindowControllers()
            let window = try #require(document.windowControllers.first as? DocumentWindowController)
            return (document, window, url)
        }

        func save(_ document: Document) async {
            await withCheckedContinuation { done in document.saveNow { done.resume() } }
        }

        /// AppKit marks the document when the current event ends, so this waits for the mark.
        func isMarkedChanged(_ document: Document) async -> Bool {
            for _ in 0..<200 {
                if document.hasUnautosavedChanges { return true }
                try? await Task.sleep(for: .milliseconds(5))
            }
            return false
        }

        @Test func theTabBarIsAlwaysShown() throws {
            let (document, window, _) = try open("a")
            window.showWindow(nil)
            defer { document.close() }
            let shown = try #require(window.window)
            #expect(shown.tabGroup?.isTabBarVisible == true)
            // Hidden, then key again, such as after a tab is dragged into its own window: shown again.
            shown.toggleTabBar(nil)
            #expect(shown.tabGroup?.isTabBarVisible == false)
            NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: shown)
            #expect(shown.tabGroup?.isTabBarVisible == true)
        }

        @Test func newWindowsOpenAsTabsOfTheFrontWindow() throws {
            let (first, firstWindow, _) = try open("a")
            firstWindow.showWindow(nil)
            let url = folder.appending(path: "b.txt")
            try Data("b".utf8).write(to: url)
            let second = try Document(contentsOf: url, ofType: "public.data")
            testController.addDocument(second)
            second.makeWindowControllers()
            let secondWindow = try #require(second.windowControllers.first as? DocumentWindowController)
            secondWindow.showWindow(nil)
            defer { second.close(); first.close() }
            #expect(firstWindow.window?.tabGroup === secondWindow.window?.tabGroup)
            #expect(firstWindow.window?.tabbedWindows?.count == 2)
        }

        @Test func typingMarksTheDocumentAndSaves() async throws {
            let (document, window, url) = try open("hello")
            #expect(!document.hasUnautosavedChanges)
            window.surface.textView.insertText("!", replacementRange: NSRange(location: 5, length: 0))
            #expect(window.surface.textView.undoManager === document.undoManager)
            #expect(await isMarkedChanged(document))
            await save(document)
            #expect(try Data(contentsOf: url) == Data("hello!".utf8))
            document.undoManager?.undo()
            #expect(window.surface.textView.string == "hello")
            #expect(await isMarkedChanged(document))
            await save(document)
            #expect(try Data(contentsOf: url) == Data("hello".utf8))
        }

        @Test func statusShowsPositionAndFormat() throws {
            let (_, window, _) = try open("ab\r\n😀d")
            window.surface.textView.setSelectedRange(NSRange(location: 5, length: 0))
            let position = try #require(window.status.position)
            #expect(position == (2, 2))
            #expect(window.status.encoding == "UTF-8")
            #expect(window.status.lineEnding == "CRLF")
        }

        @Test func reloadUpdatesTheTextView() async throws {
            let (document, window, url) = try open("a")
            try await Task.sleep(for: .milliseconds(50))
            try Data("outside".utf8).write(to: url)
            document.checkDisk()
            #expect(window.surface.textView.string == "outside")
            #expect(!document.hasUnautosavedChanges)
        }

        @Test func typingIsMarkedAtOnce() throws {
            let (document, window, _) = try open("a")
            window.surface.textView.insertText("b", replacementRange: NSRange(location: 1, length: 0))
            #expect(document.hasUnautosavedChanges)
        }

        @Test func typingAfterAReloadIsSaved() async throws {
            let (document, window, url) = try open("a")
            try await Task.sleep(for: .milliseconds(50))
            try Data("outside".utf8).write(to: url)
            document.checkDisk()
            window.surface.textView.insertText("mine ", replacementRange: NSRange(location: 0, length: 0))
            #expect(document.hasUnautosavedChanges)
            await save(document)
            #expect(try Data(contentsOf: url) == Data("mine outside".utf8))
            #expect(!document.hasUnautosavedChanges)
        }

        @Test func undoingBackToTheSavedTextIsStillSaved() async throws {
            let (document, window, url) = try open("a")
            window.surface.textView.insertText("b", replacementRange: NSRange(location: 1, length: 0))
            await save(document)
            try await Task.sleep(for: .milliseconds(20)) // lets the undo group close with its event
            document.undoManager?.undo()
            try await Task.sleep(for: .milliseconds(20))
            #expect(document.hasUnautosavedChanges)
            await save(document)
            #expect(try Data(contentsOf: url) == Data("a".utf8))
        }

        @Test func conflictShowsTheBannerUntilResolved() async throws {
            let (document, window, url) = try open("a")
            window.surface.textView.insertText("b", replacementRange: NSRange(location: 1, length: 0))
            #expect(await isMarkedChanged(document))
            try await Task.sleep(for: .milliseconds(50))
            try Data("outside".utf8).write(to: url)
            document.checkDisk()
            #expect(window.status.problem == .changedOnDisk)
            document.useDiskVersion()
            #expect(window.status.problem == nil)
            #expect(window.surface.textView.string == "outside")
        }

        @Test func largeFilesUseTextKit1AndStillSave() async throws {
            let line = String(repeating: "x", count: 99) + "\n"
            let contents = String(repeating: line, count: DocumentWindowController.largeFileLimit / 100 + 1)
            let (document, window, url) = try open(contents)
            #expect(window.surface is LargeTextView)
            #expect(window.surface.textView.textLayoutManager == nil)
            #expect(window.status.position == nil)
            window.surface.textView.insertText("y", replacementRange: NSRange(location: 0, length: 0))
            #expect(await isMarkedChanged(document))
            await save(document)
            #expect(try Data(contentsOf: url) == Data(("y" + contents).utf8))
        }

        @Test func largeFilesOpenAtTheTop() async throws {
            let line = String(repeating: "x", count: 99) + "\n"
            let contents = String(repeating: line, count: DocumentWindowController.largeFileLimit / 100 + 1)
            let (document, window, _) = try open(contents)
            window.showWindow(nil)
            defer { document.close() }
            window.window?.layoutIfNeeded()
            window.window?.displayIfNeeded()
            try await Task.sleep(for: .milliseconds(200))
            #expect(window.surface.textView.selectedRange().location == 0)
            #expect(window.surface.scrollView.contentView.bounds.minY == 0)
        }

        @Test func statusBarFillsTheWindowAndTheCaretStartsAtTheTop() throws {
            let (_, controller, _) = try open("a\nb")
            let window = try #require(controller.window)
            window.layoutIfNeeded()
            #expect(controller.statusBar.frame.width == window.contentView?.frame.width)
            #expect(controller.surface.scrollView.frame.width == window.contentView?.frame.width)
            #expect(controller.surface.textView.selectedRange().location == 0)
        }

        @Test func ordinaryFilesStayOnTextKit2() throws {
            let (_, window, _) = try open("a")
            #expect(window.surface.textView.textLayoutManager != nil)
        }
    }
}
