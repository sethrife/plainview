import AppKit
import Testing
import PlainviewEditor
@testable import PlainviewApp

@MainActor @Test func settingsApplyAndPersist() throws {
    let name = "plainview-tests-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: name))
    defer { defaults.removePersistentDomain(forName: name) }
    let settings = AppSettings(defaults: defaults)
    settings.fontSize = 20
    settings.wrapsLines = false
    settings.appearance = .dark
    let editor = EditorView(text: "a\tb")
    settings.apply(to: editor.textView, in: editor.scrollView)
    #expect(editor.textView.font?.pointSize == 20)
    #expect(editor.textView.textContainer?.widthTracksTextView == false)
    #expect(editor.textView.textLayoutManager != nil)
    let again = AppSettings(defaults: defaults)
    #expect(again.fontSize == 20 && !again.wrapsLines && again.appearance == .dark && again.tabWidth == 4)
}

@MainActor @Suite(.serialized) final class WindowSizeTests {
    let name = "plainview-tests-\(UUID().uuidString)"
    let defaults: UserDefaults
    let settings: AppSettings
    private var windows: [DocumentWindowController] = []

    init() throws {
        _ = testController
        defaults = try #require(UserDefaults(suiteName: name))
        settings = AppSettings(defaults: defaults)
    }

    isolated deinit {
        for window in windows { window.close() }
        defaults.removePersistentDomain(forName: name)
    }

    func open() -> DocumentWindowController {
        let window = DocumentWindowController(document: Document(), settings: settings)
        windows.append(window)
        return window
    }

    @Test func aNewWindowStartsAtTheDefaultSize() throws {
        #expect(settings.windowSize == nil)
        let window = try #require(open().window)
        let content = window.contentRect(forFrameRect: window.frame).size
        #expect(content.width == 760 && content.height >= 560)
    }

    @Test func resizingAWindowIsRemembered() throws {
        let window = try #require(open().window)
        window.setFrame(NSRect(x: 100, y: 100, width: 900, height: 640), display: false)
        NotificationCenter.default.post(name: NSWindow.didEndLiveResizeNotification, object: window)
        #expect(settings.windowSize == NSSize(width: 900, height: 640))
        #expect(AppSettings(defaults: defaults).windowSize == NSSize(width: 900, height: 640))
    }

    @Test func closingAWindowRemembersItsSize() throws {
        let controller = open()
        let window = try #require(controller.window)
        window.setFrame(NSRect(x: 100, y: 100, width: 820, height: 610), display: false)
        controller.close()
        #expect(settings.windowSize == NSSize(width: 820, height: 610))
    }

    @Test func aNewWindowOpensAtTheRememberedSize() throws {
        settings.windowSize = NSSize(width: 880, height: 620)
        let frame = try #require(open().window?.frame)
        #expect(frame.size == NSSize(width: 880, height: 620))
    }

    @Test func aRememberedSizeIsKeptWithinTheScreen() throws {
        let screen = try #require(NSScreen.main?.visibleFrame)
        settings.windowSize = NSSize(width: screen.width + 500, height: screen.height + 500)
        let frame = try #require(open().window?.frame)
        #expect(frame.width <= screen.width && frame.height <= screen.height)
        settings.windowSize = NSSize(width: 50, height: 40)
        let small = try #require(open().window?.frame)
        #expect(small.width >= 400 && small.height >= 300)
    }
}
