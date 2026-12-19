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
