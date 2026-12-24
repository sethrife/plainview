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
    }
}
