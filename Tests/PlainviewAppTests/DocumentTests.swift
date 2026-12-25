import AppKit
import Testing
import PlainviewKit
@testable import PlainviewApp

extension AppTests {
    @MainActor @Suite(.serialized) final class DocumentTests {
        let folder = FileManager.default.temporaryDirectory
            .appending(path: "plainview-files-\(UUID().uuidString)").resolvingSymlinksInPath()

        init() throws {
            _ = testController
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            for document in testController.documents { document.close() }
            for url in testController.drafts.all() { try FileManager.default.removeItem(at: url) }
        }

        func open(_ contents: String, name: String = "a.txt") throws -> (Document, URL) {
            let url = folder.appending(path: name)
            try Data(contents.utf8).write(to: url)
            let document = try Document(contentsOf: url, ofType: "public.data")
            testController.addDocument(document)
            return (document, url)
        }

        func edit(_ document: Document, _ text: String) {
            document.text = text
            document.updateChangeCount(.changeDone)
            document.textDidChange()
        }

        func contents(_ url: URL) -> String? { (try? Data(contentsOf: url)).map { String(decoding: $0, as: UTF8.self) } }

        func eventually(_ condition: () -> Bool) async -> Bool {
            for _ in 0..<100 {
                if condition() { return true }
                try? await Task.sleep(for: .milliseconds(50))
            }
            return false
        }

        @Test func unsavedChangesCanBeAskedFromAnyThread() async throws {
            let (document, _) = try open("a")
            edit(document, "ab")
            // AppKit asks from its own queues while saving, as when quitting.
            nonisolated(unsafe) let shared = document
            let answers = await withCheckedContinuation { done in
                DispatchQueue.global().async {
                    // Through Objective-C, as AppKit asks, which is where Swift checks the thread.
                    let names = ["hasUnautosavedChanges", "documentEdited"]
                    done.resume(returning: names.map { shared.value(forKey: $0) as? Bool })
                }
            }
            #expect(answers == [true, true])
            #expect(document.hasUnautosavedChanges)
        }

        @Test func theFileLocationCanChangeOnAnyThread() async throws {
            let (document, _) = try open("a", name: "a.txt")
            var changes = 0
            document.onTypeChange = { changes += 1 }
            let moved = folder.appending(path: "b.json")
            // AppKit sets it from a background queue while saving to a new place.
            nonisolated(unsafe) let shared = document
            await withCheckedContinuation { done in
                DispatchQueue.global().async {
                    shared.fileURL = moved
                    done.resume()
                }
            }
            #expect(await eventually { changes == 1 })
            #expect(document.fileURL == moved)
            #expect(document.bundle?.info.id == "json")
        }

        @Test func sharedControllerIsOurs() { #expect(NSDocumentController.shared === testController) }

        @Test func savesByItselfAfterAPauseKeepingLineEndings() async throws {
            let (document, url) = try open("a\r\nb")
            edit(document, "a\nbc")
            #expect(contents(url) == "a\r\nb")
            #expect(await eventually { self.contents(url) == "a\r\nbc" })
            #expect(await eventually { !document.hasUnautosavedChanges })
            #expect(document.problem == nil)
        }

        @Test func openingAndClosingNeverWrites() async throws {
            let (document, url) = try open("a")
            let before = try FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date
            document.saveNow()
            document.close()
            try await Task.sleep(for: .milliseconds(300))
            #expect(try FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date == before)
        }

        @Test func reloadsWhenAnotherProgramChangesTheFile() async throws {
            let (document, url) = try open("a")
            try await Task.sleep(for: .milliseconds(50))
            try Data("outside".utf8).write(to: url)
            document.checkDisk()
            #expect(document.text == "outside")
            #expect(document.problem == nil)
        }

        @Test func asksWhenBothSidesChangedAndKeepsMine() async throws {
            let (document, url) = try open("a")
            edit(document, "mine")
            try await Task.sleep(for: .milliseconds(50))
            try Data("outside".utf8).write(to: url)
            await withCheckedContinuation { done in document.saveNow { done.resume() } }
            #expect(document.problem == .changedOnDisk)
            #expect(contents(url) == "outside")
            #expect(document.text == "mine")
            document.keepMine()
            #expect(await eventually { self.contents(url) == "mine" })
            #expect(await eventually { document.problem == nil })
        }

        @Test func usesTheDiskVersionWhenAsked() async throws {
            let (document, url) = try open("a")
            edit(document, "mine")
            try await Task.sleep(for: .milliseconds(50))
            try Data("outside".utf8).write(to: url)
            document.checkDisk()
            #expect(document.problem == .changedOnDisk)
            document.useDiskVersion()
            #expect(document.text == "outside")
            #expect(document.problem == nil)
            #expect(contents(url) == "outside")
        }

        @Test func failedSaveKeepsTheTextAndRecovers() async throws {
            let (document, url) = try open("a")
            edit(document, "b")
            let manager = FileManager.default
            try manager.setAttributes([.posixPermissions: 0o444], ofItemAtPath: url.path)
            try manager.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path)
            await withCheckedContinuation { done in document.saveNow { done.resume() } }
            let failed = if case .saveFailed = document.problem { true } else { false }
            #expect(failed)
            #expect(document.text == "b")
            try manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)
            try manager.setAttributes([.posixPermissions: 0o644], ofItemAtPath: url.path)
            await withCheckedContinuation { done in document.saveNow { done.resume() } }
            #expect(contents(url) == "b")
            #expect(document.problem == nil)
        }

        @Test func draftsSaveReopenAndTakeTheirNameFromTheText() async throws {
            let url = try testController.drafts.create()
            let draft = try testController.openDraft(url, display: false)
            #expect(draft.isPlainviewDraft)
            #expect(draft.displayName == "Untitled")
            edit(draft, "\n  Shopping list\nmilk")
            #expect(draft.displayName == "Shopping list")
            await withCheckedContinuation { done in draft.saveNow { done.resume() } }
            draft.close()
            #expect(testController.drafts.name(of: url) == "Shopping list")
            testController.openDraftsAtLaunch(display: false)
            #expect((testController.documents.first as? Document)?.text == "\n  Shopping list\nmilk")
        }

        func openFile(_ url: URL) async throws -> Document {
            try await withCheckedThrowingContinuation { done in
                testController.openDocument(withContentsOf: url, display: false) { document, _, error in
                    if let document = document as? Document { done.resume(returning: document) } else {
                        done.resume(throwing: error ?? CocoaError(.fileReadUnknown))
                    }
                }
            }
        }

        @Test func openingAFileReplacesTheEmptyLaunchDraft() async throws {
            testController.openDraftsAtLaunch(display: false)
            let launch = try #require(testController.documents.first as? Document)
            let (_, url) = try open("hello", name: "b.txt")
            testController.removeDocument(try #require(testController.document(for: url)))
            let opened = try await openFile(url)
            #expect(testController.documents.map { $0 as AnyObject }.contains { $0 === opened })
            #expect(!testController.documents.map { $0 as AnyObject }.contains { $0 === launch })
            #expect(testController.drafts.all().isEmpty)
        }

        @Test func aLaunchDraftWithTextStays() async throws {
            testController.openDraftsAtLaunch(display: false)
            let launch = try #require(testController.documents.first as? Document)
            edit(launch, "notes")
            let (_, url) = try open("hello", name: "b.txt")
            testController.removeDocument(try #require(testController.document(for: url)))
            _ = try await openFile(url)
            #expect(testController.documents.map { $0 as AnyObject }.contains { $0 === launch })
        }

        @Test func emptyTabsTheUserMadeStay() async throws {
            testController.newDocument(nil)
            let made = try #require(testController.documents.last as? Document)
            let (_, url) = try open("hello", name: "b.txt")
            testController.removeDocument(try #require(testController.document(for: url)))
            _ = try await openFile(url)
            #expect(testController.documents.map { $0 as AnyObject }.contains { $0 === made })
        }

        @Test func emptyDraftsDisappearOnClose() throws {
            let draft = try testController.openDraft(testController.drafts.create(), display: false)
            draft.close()
            #expect(testController.drafts.all().isEmpty)
        }

        @Test func emptyDraftsLeftByQuittingAreCleanedUpAtLaunch() throws {
            let left = try testController.drafts.create()
            let kept = try testController.drafts.create()
            try Data("text".utf8).write(to: kept)
            testController.openDraftsAtLaunch(display: false)
            #expect(!FileManager.default.fileExists(atPath: left.path))
            #expect(testController.documents.count == 1)
        }

        @Test func savingACopyLeavesTheDocumentUnsaved() async throws {
            let (document, url) = try open("a")
            edit(document, "b")
            let copy = folder.appending(path: "copy.txt")
            let error: (any Error)? = await withCheckedContinuation { done in
                document.save(to: copy, ofType: "public.data", for: .saveToOperation) { done.resume(returning: $0) }
            }
            #expect(error == nil)
            #expect(contents(copy) == "b")
            // The copy holds the change; the document's own file doesn't yet.
            #expect(contents(url) == "a")
            #expect(document.hasUnautosavedChanges)
            #expect(await eventually { self.contents(url) == "b" })
            #expect(await eventually { !document.hasUnautosavedChanges })
        }

        @Test func launchWithoutDraftsOpensOneEmptyDraft() {
            testController.openDraftsAtLaunch(display: false)
            #expect(testController.documents.count == 1)
        }

        @Test func savingADraftElsewhereRemovesItFromDrafts() async throws {
            let draft = try testController.openDraft(testController.drafts.create(), display: false)
            edit(draft, "hello")
            let target = folder.appending(path: "hello.md")
            let error: (any Error)? = await withCheckedContinuation { done in
                draft.save(to: target, ofType: "public.data", for: .saveAsOperation) { done.resume(returning: $0) }
            }
            #expect(error == nil)
            #expect(contents(target) == "hello")
            #expect(draft.fileURL?.lastPathComponent == "hello.md")
            #expect(!draft.isPlainviewDraft)
            #expect(testController.drafts.all().isEmpty)
            edit(draft, "hello again")
            #expect(await eventually { self.contents(target) == "hello again" })
            #expect(testController.drafts.all().isEmpty)
        }

        @Test func deletedDraftsCanBeRestored() async throws {
            let draft = try testController.openDraft(testController.drafts.create(), display: false)
            edit(draft, "keep me")
            await withCheckedContinuation { done in testController.delete(draft) { done.resume() } }
            #expect(testController.drafts.all().isEmpty)
            #expect(testController.canRestoreDraft)
            let restored = try #require(try testController.restoreDeletedDraft(display: false))
            #expect(restored.text == "keep me")
            #expect(!testController.canRestoreDraft)
        }
    }
}
