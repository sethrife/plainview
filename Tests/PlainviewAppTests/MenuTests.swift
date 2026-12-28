import AppKit
import Testing
@testable import PlainviewApp

extension AppTests {
    @MainActor @Suite(.serialized) struct MenuTests {
        @Test func openIsAvailable() throws {
            let app = NSApplication.shared
            let menu = MainMenu(controller: testController).menu
            let file = try #require(menu.items.first { $0.title == "File" }?.submenu)
            let open = try #require(file.items.first { $0.title == "Open…" })
            let target = app.target(forAction: try #require(open.action), to: open.target, from: open)
            #expect(target as AnyObject? === testController)
            let validator = try #require(target as? NSUserInterfaceValidations)
            #expect(validator.validateUserInterfaceItem(open))
        }

        @Test func draftsMenuListsDrafts() throws {
            let url = try testController.drafts.create()
            try Data("Groceries\n".utf8).write(to: url)
            defer { try? FileManager.default.removeItem(at: url) }
            let menu = MainMenu(controller: testController)
            menu.menuNeedsUpdate(menu.draftsMenu)
            #expect(menu.draftsMenu.items.map(\.title).contains("Groceries"))
        }

        @Test func draftsOpenAreCheckedInTheMenu() throws {
            let url = try testController.drafts.create()
            try Data("Shopping\n".utf8).write(to: url)
            let document = try testController.openDraft(url, display: false)
            defer {
                document.close()
                try? FileManager.default.removeItem(at: url)
            }
            let menu = MainMenu(controller: testController)
            menu.menuNeedsUpdate(menu.draftsMenu)
            let item = try #require(menu.draftsMenu.items.first { ($0.representedObject as? URL)?.lastPathComponent == url.lastPathComponent })
            #expect(item.title == "Shopping")
            #expect(item.state == .on)
        }

        @Test func commandsThatNeedADocumentAreOffWithoutOne() throws {
            let main = MainMenu(controller: testController)
            func item(_ menu: String, _ title: String) throws -> NSMenuItem {
                try #require(main.menu.items.first { $0.title == menu }?.submenu?.items.first { $0.title == title })
            }
            #expect(try !main.validateMenuItem(item("Plain Text", "Format")))
            #expect(try !main.validateMenuItem(item("File", "Delete Draft")))
            #expect(try main.validateMenuItem(item("File", "Restore Deleted Draft")) == testController.canRestoreDraft)
            #expect(try main.validateMenuItem(item("View", "Command Palette…")))
        }
    }
}
