import AppKit
import SwiftUI

/// One entry in the command palette, taken from the menu bar.
struct PaletteEntry: Identifiable {
    let id: Int
    let title: String
    let shortcut: String
    let item: NSMenuItem?

    /// Every enabled command in the menus, such as "File: Open…".
    @MainActor
    static func all(in menu: NSMenu) -> [PaletteEntry] {
        var entries: [PaletteEntry] = []
        func visit(_ menu: NSMenu, _ path: [String]) {
            menu.delegate?.menuNeedsUpdate?(menu)
            menu.update()
            for item in menu.items where !item.isHidden && !item.isSeparatorItem {
                if let submenu = item.submenu {
                    visit(submenu, path + [submenu.title])
                } else if item.isEnabled, item.action != nil {
                    let title = (path + [item.title]).joined(separator: ": ")
                    entries.append(PaletteEntry(id: entries.count, title: title, shortcut: shortcut(of: item), item: item))
                }
            }
        }
        visit(menu, [])
        return entries
    }

    /// Entries containing every word of the query, in menu order.
    static func matching(_ query: String, in entries: [PaletteEntry]) -> [PaletteEntry] {
        let words = query.split(separator: " ")
        return entries.filter { entry in words.allSatisfy { entry.title.localizedCaseInsensitiveContains($0) } }
    }

    @MainActor
    static func shortcut(of item: NSMenuItem) -> String {
        guard !item.keyEquivalent.isEmpty else { return "" }
        let mask = item.keyEquivalentModifierMask
        let shifted = mask.contains(.shift) || item.keyEquivalent != item.keyEquivalent.lowercased()
        let symbols = ["\u{8}": "⌫", "\r": "↩", "\u{F702}": "←", "\u{F703}": "→"]
        let key = symbols[item.keyEquivalent] ?? item.keyEquivalent.uppercased()
        return (mask.contains(.control) ? "⌃" : "") + (mask.contains(.option) ? "⌥" : "")
            + (shifted ? "⇧" : "") + (mask.contains(.command) ? "⌘" : "") + key
    }
}

private struct PaletteView: View {
    let entries: [PaletteEntry]
    let choose: (PaletteEntry?) -> Void
    @State private var query = ""
    @State private var selected = 0
    @FocusState private var isFocused: Bool

    var body: some View {
        let matches = PaletteEntry.matching(query, in: entries)
        VStack(spacing: 0) {
            TextField("Search commands", text: $query)
                .textFieldStyle(.plain)
                .font(.title3)
                .padding(12)
                .focused($isFocused)
                .onSubmit { choose(matches.indices.contains(selected) ? matches[selected] : nil) }
                .onKeyPress(.downArrow) { selected = min(selected + 1, max(0, matches.count - 1)); return .handled }
                .onKeyPress(.upArrow) { selected = max(selected - 1, 0); return .handled }
                .onKeyPress(.escape) { choose(nil); return .handled }
                .onChange(of: query) { selected = 0 }
            Divider()
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(matches.enumerated()), id: \.element.id) { index, entry in
                            HStack {
                                Text(entry.title)
                                Spacer()
                                Text(entry.shortcut).foregroundStyle(.secondary)
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(index == selected ? Color.accentColor.opacity(0.25) : .clear)
                            .contentShape(Rectangle())
                            .onTapGesture { choose(entry) }
                            .id(index)
                        }
                    }
                }
                .onChange(of: selected) { proxy.scrollTo(selected) }
            }
            if matches.isEmpty { Text("No matching commands").foregroundStyle(.secondary).padding() }
        }
        .frame(width: 520, height: 340)
        .onAppear { isFocused = true }
    }
}

private final class PalettePanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

/// Shows the command palette over the current window.
@MainActor
final class CommandPalette: NSObject, NSWindowDelegate {
    private var panel: NSPanel?

    func show() {
        guard panel == nil, let menu = NSApp.mainMenu else { return }
        let view = PaletteView(entries: PaletteEntry.all(in: menu)) { [weak self] entry in
            self?.close()
            // After the document window is key again, so the command reaches it.
            DispatchQueue.main.async {
                if let item = entry?.item, let action = item.action { NSApp.sendAction(action, to: item.target, from: item) }
            }
        }
        let panel = PalettePanel(contentRect: NSRect(x: 0, y: 0, width: 520, height: 340),
                                 styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isReleasedWhenClosed = false
        panel.level = .floating
        panel.contentView = NSHostingView(rootView: view)
        panel.delegate = self
        if let frame = NSApp.mainWindow?.frame {
            panel.setFrameOrigin(NSPoint(x: frame.midX - 260, y: frame.maxY - 440))
        } else {
            panel.center()
        }
        self.panel = panel
        panel.makeKeyAndOrderFront(nil)
    }

    private func close() {
        let closing = panel
        panel = nil
        closing?.close()
    }

    func windowDidResignKey(_ notification: Notification) { close() }
}
