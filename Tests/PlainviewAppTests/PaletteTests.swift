import AppKit
import Testing
@testable import PlainviewApp

extension AppTests {
    /// The command palette, which offers what the menu bar does.
    @MainActor @Suite(.serialized) struct PaletteTests {
        @MainActor final class Target: NSObject, NSMenuItemValidation {
            var ran: [String] = []
            @objc func run(_ item: NSMenuItem) { ran.append(item.title) }
            func validateMenuItem(_ item: NSMenuItem) -> Bool { item.title != "Off" }
        }

        func menu(_ target: Target) -> NSMenu {
            let menu = NSMenu()
            let file = NSMenu(title: "File")
            for title in ["Open", "Off", "Hidden"] {
                file.addItem(withTitle: title, action: #selector(Target.run(_:)), keyEquivalent: title == "Open" ? "o" : "").target = target
            }
            file.items[2].isHidden = true
            file.addItem(.separator())
            let recent = NSMenu(title: "Recent")
            recent.addItem(withTitle: "Notes", action: #selector(Target.run(_:)), keyEquivalent: "").target = target
            file.addItem(withTitle: "Recent", action: nil, keyEquivalent: "").submenu = recent
            menu.addItem(withTitle: "File", action: nil, keyEquivalent: "").submenu = file
            return menu
        }

        @Test func listsOnlyWhatCanBeChosen() {
            // Kept, as menu items don't keep their target.
            let target = Target()
            let entries = PaletteEntry.all(in: menu(target))
            #expect(entries.map(\.title) == ["File: Open", "File: Recent: Notes"])
            #expect(entries.map(\.shortcut) == ["⌘O", ""])
        }

        @Test func shortcutsAreWrittenAsInMenus() {
            let item = NSMenuItem(title: "", action: nil, keyEquivalent: "G")
            #expect(PaletteEntry.shortcut(of: item) == "⇧⌘G")
            item.keyEquivalent = "\u{8}"
            item.keyEquivalentModifierMask = [.command, .option, .control]
            #expect(PaletteEntry.shortcut(of: item) == "⌃⌥⌘⌫")
        }

        @Test func opensOnceAndClosesWhenAnotherWindowIsUsed() throws {
            let app = NSApplication.shared
            let before = app.mainMenu
            defer { app.mainMenu = before }
            let target = Target()
            app.mainMenu = menu(target)
            let palette = CommandPalette()
            func panels() -> [NSWindow] { app.windows.filter { $0.delegate === palette && $0.isVisible } }
            palette.show()
            palette.show()
            #expect(panels().count == 1)
            let panel = try #require(panels().first)
            panel.contentView?.layoutSubtreeIfNeeded()
            palette.windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification, object: panel))
            #expect(panels().isEmpty)
            // It can open again.
            palette.show()
            #expect(panels().count == 1)
            palette.windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification))
        }
    }
}
