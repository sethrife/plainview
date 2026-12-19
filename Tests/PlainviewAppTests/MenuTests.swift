import AppKit
import Testing
@testable import PlainviewApp

extension AppTests {
    @MainActor @Suite(.serialized) struct MenuTests {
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
