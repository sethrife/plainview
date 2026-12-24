import AppKit
import PlainviewKit

/// Builds the menu bar. The Drafts and Open Recent menus are filled when opened.
@MainActor
final class MainMenu: NSObject, NSMenuDelegate, NSMenuItemValidation {
    let menu = NSMenu()
    let windowMenu = NSMenu(title: "Window")
    let servicesMenu = NSMenu(title: "Services")
    let draftsMenu = NSMenu(title: "Drafts")
    let recentMenu = NSMenu(title: "Open Recent")
    /// Named after the current file type. Holds Format and the bundle's commands.
    let languageMenu = NSMenu(title: "Plain Text")
    private let languageItem = NSMenuItem()
    private let palette = CommandPalette()
    private let controller: DocumentController

    init(controller: DocumentController) {
        self.controller = controller
        super.init()
        draftsMenu.delegate = self
        recentMenu.delegate = self
        add(appMenu()); add(fileMenu()); add(editMenu()); add(viewMenu())
        languageItem.submenu = languageMenu
        menu.addItem(languageItem)
        add(windowMenu)
        languageMenu.delegate = self
        updateLanguageMenu()
        let center = NotificationCenter.default
        for name in [NSWindow.didBecomeMainNotification, NSWindow.willCloseNotification, DocumentWindowController.typeDidChange] {
            center.addObserver(self, selector: #selector(documentChanged), name: name, object: nil)
        }

        item(windowMenu, "Minimize", #selector(NSWindow.performMiniaturize(_:)), "m")
        item(windowMenu, "Zoom", #selector(NSWindow.performZoom(_:)))
        windowMenu.addItem(.separator())
        item(windowMenu, "Bring All to Front", #selector(NSApplication.arrangeInFront(_:)))
    }

    private func add(_ submenu: NSMenu) { self.submenu(menu, submenu) }

    private func submenu(_ parent: NSMenu, _ child: NSMenu) {
        let item = parent.addItem(withTitle: child.title, action: nil, keyEquivalent: "")
        item.submenu = child
    }

    @discardableResult
    private func item(_ menu: NSMenu, _ title: String, _ action: Selector, _ key: String = "",
                      _ modifiers: NSEvent.ModifierFlags = .command, target: AnyObject? = nil, tag: Int = 0) -> NSMenuItem {
        let item = menu.addItem(withTitle: title, action: action, keyEquivalent: key)
        item.keyEquivalentModifierMask = modifiers
        item.target = target
        item.tag = tag
        return item
    }

    private func appMenu() -> NSMenu {
        let menu = NSMenu(title: "Plainview")
        item(menu, "About Plainview", #selector(NSApplication.orderFrontStandardAboutPanel(_:)))
        menu.addItem(.separator())
        item(menu, "Settings…", #selector(AppDelegate.showSettings(_:)), ",")
        menu.addItem(.separator())
        submenu(menu, servicesMenu)
        menu.addItem(.separator())
        item(menu, "Hide Plainview", #selector(NSApplication.hide(_:)), "h")
        item(menu, "Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option])
        item(menu, "Show All", #selector(NSApplication.unhideAllApplications(_:)))
        menu.addItem(.separator())
        item(menu, "Quit Plainview", #selector(NSApplication.terminate(_:)), "q")
        return menu
    }

    private func fileMenu() -> NSMenu {
        let menu = NSMenu(title: "File")
        item(menu, "New", #selector(NSDocumentController.newDocument(_:)), "n")
        item(menu, "Open…", #selector(NSDocumentController.openDocument(_:)), "o")
        submenu(menu, recentMenu)
        submenu(menu, draftsMenu)
        menu.addItem(.separator())
        item(menu, "Close", #selector(NSWindow.performClose(_:)), "w")
        item(menu, "Save…", #selector(NSDocument.save(_:)), "s")
        item(menu, "Save As…", #selector(NSDocument.saveAs(_:)), "S")
        item(menu, "Rename…", #selector(NSDocument.rename(_:)))
        item(menu, "Move To…", #selector(NSDocument.move(_:)))
        let revert = NSMenu(title: "Revert To")
        item(revert, "Last Opened or Saved", #selector(NSDocument.revertToSaved(_:)))
        item(revert, "Browse All Versions…", #selector(NSDocument.browseVersions(_:)))
        submenu(menu, revert)
        menu.addItem(.separator())
        item(menu, "Delete Draft", #selector(deleteDraft(_:)), "\u{8}", [.command, .option], target: self)
        item(menu, "Restore Deleted Draft", #selector(restoreDraft(_:)), target: self)
        return menu
    }

    private func editMenu() -> NSMenu {
        let menu = NSMenu(title: "Edit")
        item(menu, "Undo", Selector(("undo:")), "z")
        item(menu, "Redo", Selector(("redo:")), "Z")
        menu.addItem(.separator())
        item(menu, "Cut", #selector(NSText.cut(_:)), "x")
        item(menu, "Copy", #selector(NSText.copy(_:)), "c")
        item(menu, "Paste", #selector(NSText.paste(_:)), "v")
        item(menu, "Select All", #selector(NSText.selectAll(_:)), "a")
        menu.addItem(.separator())
        let find = NSMenu(title: "Find")
        let action = #selector(NSTextView.performTextFinderAction(_:))
        item(find, "Find…", action, "f", tag: NSTextFinder.Action.showFindInterface.rawValue)
        item(find, "Find and Replace…", action, "f", [.command, .option], tag: NSTextFinder.Action.showReplaceInterface.rawValue)
        item(find, "Find Next", action, "g", tag: NSTextFinder.Action.nextMatch.rawValue)
        item(find, "Find Previous", action, "G", tag: NSTextFinder.Action.previousMatch.rawValue)
        item(find, "Use Selection for Find", action, "e", tag: NSTextFinder.Action.setSearchString.rawValue)
        submenu(menu, find)
        return menu
    }

    private func viewMenu() -> NSMenu {
        let menu = NSMenu(title: "View")
        item(menu, "Command Palette…", #selector(showPalette(_:)), "P", target: self)
        menu.addItem(.separator())
        item(menu, "Collapse All", #selector(DocumentWindowController.collapseAll(_:)), "\u{F702}", [.command, .option, .shift])
        item(menu, "Expand All", #selector(DocumentWindowController.expandAll(_:)), "\u{F703}", [.command, .option, .shift])
        menu.addItem(.separator())
        item(menu, "Expand Record", #selector(DocumentWindowController.expandRecord(_:)))
        item(menu, "Collapse Record", #selector(DocumentWindowController.collapseRecord(_:)))
        return menu
    }

    // MARK: Language menu

    private var currentWindow: DocumentWindowController? {
        (NSApp.mainWindow ?? NSApp.keyWindow)?.windowController as? DocumentWindowController
    }

    @objc private func documentChanged() {
        // After a closing window has gone.
        DispatchQueue.main.async { [weak self] in self?.updateLanguageMenu() }
    }

    func updateLanguageMenu(for window: DocumentWindowController? = nil) {
        let bundle = (window ?? currentWindow)?.bundle
        languageMenu.title = bundle?.info.name ?? "Plain Text"
        languageItem.title = languageMenu.title
        languageMenu.removeAllItems()
        item(languageMenu, "Format", #selector(format(_:)), "F", target: self)
        guard let commands = bundle?.commands, !commands.isEmpty else { return }
        languageMenu.addItem(.separator())
        for command in commands {
            item(languageMenu, command.title, #selector(runCommand(_:)), target: self).representedObject = command.id
        }
    }

    @objc private func format(_ sender: Any?) {
        guard let window = currentWindow else { return }
        Task { await window.format() }
    }

    @objc private func runCommand(_ item: NSMenuItem) {
        guard let window = currentWindow, let id = item.representedObject as? String,
              let command = window.bundle?.commands.first(where: { $0.id == id }) else { return }
        Task { await window.run(command) }
    }

    @objc private func showPalette(_ sender: Any?) { palette.show() }

    // MARK: Menus filled on demand

    func menuNeedsUpdate(_ menu: NSMenu) {
        if menu === languageMenu {
            updateLanguageMenu()
            return
        }
        menu.removeAllItems()
        let urls = menu === draftsMenu ? controller.drafts.all() : controller.recentDocumentURLs
        for url in urls {
            let open = controller.document(for: url) as? Document
            let title = menu === draftsMenu ? open?.displayName ?? controller.drafts.name(of: url) : url.lastPathComponent
            let item = item(menu, title, menu === draftsMenu ? #selector(openDraft(_:)) : #selector(openRecent(_:)), target: self)
            item.representedObject = url
            if menu === draftsMenu { item.state = open == nil ? .off : .on } else { item.toolTip = url.path }
        }
        if urls.isEmpty {
            menu.addItem(withTitle: menu === draftsMenu ? "No Drafts" : "No Recent Files", action: nil, keyEquivalent: "")
        } else if menu === recentMenu {
            menu.addItem(.separator())
            item(menu, "Clear Menu", #selector(NSDocumentController.clearRecentDocuments(_:)))
        }
    }

    private var currentDraft: Document? {
        guard let document = controller.currentDocument as? Document, document.isPlainviewDraft else { return nil }
        return document
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(deleteDraft(_:)): currentDraft != nil
        case #selector(format(_:)): currentWindow?.bundle?.formatter != nil
        case #selector(restoreDraft(_:)): controller.canRestoreDraft
        default: true
        }
    }

    @objc private func openDraft(_ item: NSMenuItem) {
        guard let url = item.representedObject as? URL else { return }
        do { try controller.openDraft(url) } catch { controller.presentError(error) }
    }

    @objc private func openRecent(_ item: NSMenuItem) {
        guard let url = item.representedObject as? URL else { return }
        controller.openDocument(withContentsOf: url, display: true) { [controller] _, _, error in
            if let error { controller.presentError(error) }
        }
    }

    @objc private func deleteDraft(_ sender: Any?) {
        if let draft = currentDraft { controller.delete(draft) }
    }

    @objc private func restoreDraft(_ sender: Any?) {
        do { try controller.restoreDeletedDraft() } catch { controller.presentError(error) }
    }
}
