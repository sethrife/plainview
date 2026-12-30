import AppKit
import Testing
@testable import PlainviewApp

extension AppTests {
    /// Closing the only document open, a draft or a file, which macOS gives no X.
    @MainActor @Suite(.serialized) final class ClosingTests {
        init() {
            // Other suites leave documents open.
            for document in testController.documents { document.close() }
        }

        isolated deinit {
            for document in testController.documents {
                let url = document.fileURL
                document.close()
                if let url { try? FileManager.default.removeItem(at: url) }
            }
        }

        func draft(_ text: String) throws -> (Document, DocumentWindowController) {
            let url = try testController.drafts.create()
            try Data(text.utf8).write(to: url)
            let document = try testController.openDraft(url)
            return (document, try #require(document.windowControllers.first as? DocumentWindowController))
        }

        func hasX(_ window: DocumentWindowController) -> Bool { window.window?.tab.accessoryView != nil }

        @Test func theXComesAndGoesWithTheText() async throws {
            let (_, window) = try draft("")
            #expect(!hasX(window))
            window.surface.textView.insertText("a", replacementRange: NSRange(location: 0, length: 0))
            #expect(await waitUntil { hasX(window) })
            window.surface.textView.insertText("", replacementRange: NSRange(location: 0, length: 1))
            #expect(await waitUntil { !hasX(window) })
        }

        @Test func theXIsOnlyForTheOnlyTab() throws {
            let (_, first) = try draft("one")
            #expect(hasX(first))
            // With two tabs, macOS shows its own.
            let button = try #require((first.window?.tab.accessoryView as? TabCloseButton)?.button)
            #expect(button.window != nil)
            let (second, secondWindow) = try draft("two")
            #expect(!hasX(first) && !hasX(secondWindow))
            #expect(button.superview == nil)
            second.close()
            #expect(hasX(first))
        }

        @Test func closingTheOnlyDraftKeepsItAndOpensANewOne() async throws {
            let (document, window) = try draft("one")
            let url = try #require(document.fileURL)
            window.surface.textView.insertText("!", replacementRange: NSRange(location: 3, length: 0))
            let button = try #require((window.window?.tab.accessoryView as? TabCloseButton)?.button)
            // Not `performClick`, which would end the test process.
            #expect(button.target === window)
            NSApplication.shared.sendAction(try #require(button.action), to: button.target, from: button)
            #expect(await waitUntil { !testController.documents.contains(document) })
            // What was typed last is saved, and the draft can be opened again.
            #expect(try String(contentsOf: url, encoding: .utf8) == "one!")
            #expect(testController.drafts.all().map(\.lastPathComponent).contains(url.lastPathComponent))
            let new = try #require(testController.documents.first as? Document)
            #expect(testController.documents.count == 1)
            #expect(new.isPlainviewDraft && new.isEmpty)
            #expect(new.windowControllers.first?.window?.isVisible == true)
        }

        @Test func deletingTheOnlyDraftOpensANewOneAndRestoringReplacesIt() async throws {
            let (document, _) = try draft("oops")
            let url = try #require(document.fileURL)
            await withCheckedContinuation { done in testController.delete(document) { done.resume() } }
            #expect(!FileManager.default.fileExists(atPath: url.path))
            #expect(testController.documents.count == 1)
            let new = try #require(testController.documents.first as? Document)
            #expect(new !== document && new.isPlainviewDraft && new.isEmpty)
            #expect(new.windowControllers.first?.window?.isVisible == true)
            let restored = try #require(try testController.restoreDeletedDraft())
            #expect(restored.text == "oops")
            #expect(testController.documents == [restored])
        }

        @Test func deletingOneOfTwoDraftsOpensNothing() async throws {
            let (first, _) = try draft("one")
            let (second, _) = try draft("two")
            await withCheckedContinuation { done in testController.delete(second) { done.resume() } }
            #expect(testController.documents == [first])
            // Takes it back out of the Trash.
            _ = try testController.restoreDeletedDraft()
        }

        @Test func aClickOnTheXReachesIt() throws {
            let (_, window) = try draft("one")
            let shown = try #require(window.window)
            let button = try #require((shown.tab.accessoryView as? TabCloseButton)?.button)
            shown.layoutIfNeeded()
            let frame = try #require(shown.contentView?.superview)
            #expect(button.window != nil)
            let center = button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil)
            let hit = frame.hitTest(frame.superview?.convert(center, from: nil) ?? center)
            #expect(hit === button)
            // At the start of the tab, where macOS puts its own X once there are two tabs, not at the end.
            #expect(center.x < 40)
        }

        // `closeTab` closes anything else as macOS does (`performClose`), which would end the test process.

        @Test func closingAnEmptyDraftReplacesNothing() throws {
            let (_, window) = try draft("")
            #expect(!window.closesToNewDraft)
        }

        @Test(arguments: ["a", ""]) func theOnlyFileHasAnXAndClosesToANewDraft(text: String) async throws {
            let url = FileManager.default.temporaryDirectory.appending(path: "plainview-files-\(UUID().uuidString).txt")
            try Data(text.utf8).write(to: url)
            defer { try? FileManager.default.removeItem(at: url) }
            let document = try Document(contentsOf: url, ofType: "public.data")
            testController.addDocument(document)
            document.makeWindowControllers()
            document.showWindows()
            let window = try #require(document.windowControllers.first as? DocumentWindowController)
            #expect(hasX(window))
            let button = try #require((window.window?.tab.accessoryView as? TabCloseButton)?.button)
            #expect(button.toolTip == "Close this file and start a new draft (⌘W)")
            NSApplication.shared.sendAction(try #require(button.action), to: button.target, from: button)
            #expect(await waitUntil { !testController.documents.contains(document) })
            // The file stays as it was.
            #expect(try String(contentsOf: url, encoding: .utf8) == text)
            let new = try #require(testController.documents.first as? Document)
            #expect(testController.documents.count == 1)
            #expect(new.isPlainviewDraft && new.isEmpty)
            #expect(new.windowControllers.first?.window?.isVisible == true)
        }

        @Test func aFileNextToADraftHasNoXOfOurs() throws {
            let url = FileManager.default.temporaryDirectory.appending(path: "plainview-files-\(UUID().uuidString).txt")
            try Data("a".utf8).write(to: url)
            defer { try? FileManager.default.removeItem(at: url) }
            let (draft, draftWindow) = try draft("one")
            let document = try Document(contentsOf: url, ofType: "public.data")
            testController.addDocument(document)
            document.makeWindowControllers()
            document.showWindows()
            let window = try #require(document.windowControllers.first as? DocumentWindowController)
            #expect(!hasX(window) && !hasX(draftWindow))
            draft.close()
            #expect(hasX(window))
        }
    }
}
