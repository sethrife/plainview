import AppKit
import Observation

@MainActor
public final class AppDelegate: NSObject, NSApplicationDelegate {
    private var controller: DocumentController!
    private var menu: MainMenu!
    private let renamer = DraftRenamer()
    private var settingsWindow: SettingsWindowController?

    public func applicationWillFinishLaunching(_ notification: Notification) {
        // `-DraftsFolder <path>` on the command line keeps test runs away from real drafts.
        let folder = UserDefaults.standard.string(forKey: "DraftsFolder")
        controller = DocumentController(drafts: folder.map { DraftStore(directory: URL(filePath: $0)) } ?? .standard)
        menu = MainMenu(controller: controller)
        NSApp.mainMenu = menu.menu
        NSApp.windowsMenu = menu.windowMenu
        NSApp.servicesMenu = menu.servicesMenu
        applyAppearance()
    }

    public func applicationDidFinishLaunching(_ notification: Notification) {
        let opened = controller.documents.last
        controller.openDraftsAtLaunch()
        opened?.showWindows()
        NSApp.activate()
        DispatchQueue.global(qos: .utility).async { DocumentWindowController.sweepFormatFolder() }
    }

    public func applicationWillTerminate(_ notification: Notification) {
        DocumentWindowController.removeFormatFilesInFlight()
    }

    public func applicationShouldOpenUntitledFile(_ sender: NSApplication) -> Bool { false }

    public func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if !hasVisibleWindows { controller.openDraftsAtLaunch() }
        return true
    }

    public func applicationDidResignActive(_ notification: Notification) {
        for case let document as Document in controller.documents { document.saveNow() }
    }

    public func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }

    @objc func showSettings(_ sender: Any?) {
        let window = settingsWindow ?? SettingsWindowController(settings: .shared)
        settingsWindow = window
        window.showWindow(sender)
    }

    private func applyAppearance() {
        withObservationTracking {
            NSApp.appearance = AppSettings.shared.appearance.nsAppearance
        } onChange: { [weak self] in
            DispatchQueue.main.async { self?.applyAppearance() }
        }
    }
}
