import AppKit
import PlainviewKit
import SwiftUI

struct SettingsView: View {
    @Bindable var settings: AppSettings

    private static let families: [String] = {
        let names = NSFontManager.shared.availableFontNames(with: .fixedPitchFontMask) ?? []
        return Set(names.compactMap { NSFont(name: $0, size: 12)?.familyName })
            .filter { !$0.hasPrefix(".") }.sorted()
    }()

    var body: some View {
        Form {
            Picker("Font", selection: $settings.fontName) {
                Text("System Monospaced").tag("")
                ForEach(Self.families, id: \.self) { Text($0).tag($0) }
            }
            Stepper("Size: \(Int(settings.fontSize))", value: $settings.fontSize, in: 9...36)
            Stepper("Tab width: \(settings.tabWidth)", value: $settings.tabWidth, in: 1...8)
            Toggle("Wrap lines", isOn: $settings.wrapsLines)
            Picker("Appearance", selection: $settings.appearance) {
                ForEach(AppSettings.Appearance.allCases) { Text($0.title).tag($0) }
            }
            Section("Language Bundles") {
                ForEach(BundleRegistry.builtIn.bundles.map(\.info)) { info in
                    Toggle(info.name, isOn: Binding(
                        get: { !settings.disabledBundles.contains(info.id) },
                        set: { isOn in
                            if isOn { settings.disabledBundles.remove(info.id) } else { settings.disabledBundles.insert(info.id) }
                        }))
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 420)
        .fixedSize()
    }
}

@MainActor
final class SettingsWindowController: NSWindowController {
    convenience init(settings: AppSettings) {
        let window = NSWindow(contentViewController: NSHostingController(rootView: SettingsView(settings: settings)))
        window.title = "Settings"
        window.styleMask = [.titled, .closable]
        window.tabbingMode = .disallowed
        window.isRestorable = false
        window.center()
        self.init(window: window)
    }
}
