import AppKit
import Testing
@testable import PlainviewApp

extension AppTests {
    @MainActor @Suite(.serialized) final class RenamingTests {
        init() {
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

        /// The middle of the first view outside the content that matches, in the window.
        func place(in window: NSWindow, where matches: @escaping (NSView) -> Bool) throws -> NSPoint {
            window.layoutIfNeeded()
            func find(_ view: NSView) -> NSView? {
                if view === window.contentView { return nil }
                if matches(view) { return view }
                return view.subviews.lazy.compactMap(find).first
            }
            let frame = try #require(window.contentView?.superview)
            let view = try #require(find(frame))
            return view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
        }

        @Test func aNameStaysAsTheTextChangesAndEmptyGoesBackToTheFirstLine() throws {
            let (document, window) = try draft("first")
            let url = try #require(document.fileURL)
            document.setDraftName("  My\nnotes ")
            #expect(document.displayName == "My notes")
            #expect(window.window?.title == "My notes")
            window.surface.textView.insertText("new ", replacementRange: NSRange(location: 0, length: 0))
            #expect(document.displayName == "My notes")
            // Opened again.
            document.close()
            let again = try testController.openDraft(url)
            #expect(again.displayName == "My notes")
            again.setDraftName("")
            #expect(again.displayName == again.automaticName)
            #expect(testController.drafts.customName(of: url) == nil)
        }

        @Test func leavingTheFirstLineAsItIsKeepsFollowingIt() throws {
            let (document, _) = try draft("first")
            document.setDraftName(document.nameToEdit)
            let url = try #require(document.fileURL)
            #expect(testController.drafts.customName(of: url) == nil)
        }

        @Test func aRestoredDraftKeepsItsName() async throws {
            let (document, _) = try draft("oops")
            document.setDraftName("Mine")
            await withCheckedContinuation { done in testController.delete(document) { done.resume() } }
            let restored = try #require(try testController.restoreDeletedDraft())
            #expect(restored.displayName == "Mine")
        }

        @Test func theTabAndTheTitleRenameButNothingElseDoes() throws {
            let (_, window) = try draft("one")
            let shown = try #require(window.window)
            func isTab(_ view: NSView) -> Bool { view.accessibilityRole() == .radioButton }
            let tab = try place(in: shown, where: isTab)
            #expect(window.renamingAnchor(at: tab).map { isTab($0.view) } == true)
            let title = try place(in: shown) { ($0 as? NSTextField)?.stringValue == "one" }
            #expect(window.renamingAnchor(at: title)?.view is NSTextField)
            // Our X, the empty title bar, and the text.
            let x = try #require((shown.tab.accessoryView as? TabCloseButton)?.button)
            #expect(window.renamingAnchor(at: x.convert(NSPoint(x: 8, y: 8), to: nil)) == nil)
            #expect(window.renamingAnchor(at: NSPoint(x: title.x + 200, y: title.y)) == nil)
            #expect(window.renamingAnchor(at: NSPoint(x: 200, y: 200)) == nil)
        }

        /// As on macOS 26, whose tabs don't say what they are the way those of macOS 27 do.
        @Test func aTabThatDoesNotSayWhatItIsIsFoundByItsPlace() throws {
            tabsAreSilentForTesting = true
            defer { tabsAreSilentForTesting = false }
            let (_, window) = try draft("one")
            let shown = try #require(window.window)
            let tab = try place(in: shown) { $0.accessibilityRole() == .radioButton }
            for x in [60, tab.x, shown.frame.width - 60] { #expect(window.renamingAnchor(at: NSPoint(x: x, y: tab.y)) != nil) }
            let x = try #require((shown.tab.accessoryView as? TabCloseButton)?.button)
            #expect(window.renamingAnchor(at: x.convert(NSPoint(x: 8, y: 8), to: nil)) == nil)
            // The + button, the empty title bar, the title, and the text.
            #expect(window.renamingAnchor(at: NSPoint(x: shown.frame.width - 22, y: tab.y)) == nil)
            let title = try place(in: shown) { ($0 as? NSTextField)?.stringValue == "one" }
            #expect(window.renamingAnchor(at: NSPoint(x: title.x + 200, y: title.y)) == nil)
            #expect(window.renamingAnchor(at: title)?.view is NSTextField)
            #expect(window.renamingAnchor(at: NSPoint(x: 200, y: 200)) == nil)
            // With two tabs, either end of the strip.
            let (_, second) = try draft("two")
            let both = try #require(second.window)
            both.layoutIfNeeded()
            #expect(second.renamingAnchor(at: NSPoint(x: both.frame.width - 200, y: tab.y)) != nil)
        }

        @Test func theButtonAfterTheTitleRenames() throws {
            let (_, window) = try draft("one")
            let shown = try #require(window.window)
            let title = try place(in: shown) { ($0 as? NSTextField)?.stringValue == "one" }
            #expect(window.titleMenuButton(at: title) == nil)
            // AppKit shows it only with the pointer over the title.
            func isMenu(_ view: NSView) -> Bool {
                guard view is NSButton, let all = view.superview?.subviews,
                      let field = all.first(where: { ($0 as? NSTextField)?.stringValue == "one" }) else { return false }
                return field.frame.maxX <= view.frame.midX
            }
            let point = try place(in: shown) { view in
                guard isMenu(view) else { return false }
                view.isHidden = false
                return true
            }
            #expect(window.titleMenuButton(at: point) != nil)
        }

        @Test func onlyTheSelectedTabRenames() throws {
            _ = try draft("one")
            let (_, second) = try draft("two")
            let shown = try #require(second.window)
            let other = try place(in: shown) { $0.accessibilityRole() == .radioButton && ($0.accessibilityValue() as? NSNumber)?.boolValue == false }
            #expect(second.renamingAnchor(at: other) == nil)
            let own = try place(in: shown) { $0.accessibilityRole() == .radioButton && ($0.accessibilityValue() as? NSNumber)?.boolValue == true }
            #expect(second.renamingAnchor(at: own) != nil)
        }

        @Test func returnSetsTheNameAndEscapeDoesNot() {
            var names: [String] = []
            func popover() -> DraftNamePopover { DraftNamePopover(name: "a", automaticName: "b") { names.append($0) } }
            let kept = popover()
            kept.field.stringValue = "c"
            kept.popoverWillClose(Notification(name: NSPopover.willCloseNotification))
            kept.popoverWillClose(Notification(name: NSPopover.willCloseNotification))
            #expect(names == ["c"])
            let cancelled = popover()
            #expect(cancelled.control(cancelled.field, textView: NSTextView(), doCommandBy: #selector(NSResponder.cancelOperation(_:))))
            cancelled.popoverWillClose(Notification(name: NSPopover.willCloseNotification))
            #expect(names == ["c"])
        }

        @Test func twoClicksCloseTogetherAreADoubleClickWhateverTheirCount() {
            let renamer = DraftRenamer()
            #expect(!renamer.isDoubleClick(count: 1, time: 10, place: .zero))
            #expect(renamer.isDoubleClick(count: 1, time: 10.1, place: NSPoint(x: 1, y: 1)))
            // A third starts over.
            #expect(!renamer.isDoubleClick(count: 3, time: 10.2, place: NSPoint(x: 1, y: 1)))
            #expect(!renamer.isDoubleClick(count: 1, time: 20, place: .zero))
            #expect(!renamer.isDoubleClick(count: 1, time: 20.1, place: NSPoint(x: 90, y: 0)))
            #expect(renamer.isDoubleClick(count: 2, time: 20.2, place: NSPoint(x: 90, y: 0)))
        }
    }
}
