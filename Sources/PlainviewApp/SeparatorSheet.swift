import AppKit
import CSVBundle

/// Asks for a separator: one of the common ones from a menu, or any single character except a quote or a line break.
@MainActor
final class SeparatorSheet: NSObject {
    let alert = NSAlert()
    let popUp = NSPopUpButton(frame: NSRect(x: 0, y: 30, width: 220, height: 26), pullsDown: false)
    let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 220, height: 24))
    private let offersChoices: Bool

    /// With `offersChoices`, the menu starts on the first choice that isn't `current`, the separator in use.
    init(title: String, button: String, offersChoices: Bool = false, current: Character? = nil) {
        self.offersChoices = offersChoices
        super.init()
        alert.messageText = title
        field.placeholderString = "One character"
        if offersChoices {
            popUp.addItems(withTitles: WindowStatus.separatorChoices.map(WindowStatus.name(of:)) + ["Other"])
            popUp.selectItem(at: WindowStatus.separatorChoices.firstIndex { $0 != current } ?? 0)
            popUp.target = self
            popUp.action = #selector(choiceChanged(_:))
            field.isEnabled = false
            let accessory = NSView(frame: NSRect(x: 0, y: 0, width: 220, height: 56))
            accessory.addSubview(popUp)
            accessory.addSubview(field)
            alert.accessoryView = accessory
        } else {
            alert.accessoryView = field
        }
        // The button checks the separator first, and ends the sheet itself only once it can use it.
        let confirm = alert.addButton(withTitle: button)
        confirm.target = self
        confirm.action = #selector(confirm(_:))
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = offersChoices ? popUp : field
    }

    /// Shows the sheet on `window`, and calls `onChoose` with the separator once one is chosen.
    /// The sheet keeps itself until it ends.
    func begin(for window: NSWindow, onChoose: @escaping (Character) -> Void) {
        alert.beginSheetModal(for: window) { [self] response in
            guard response == .alertFirstButtonReturn, let separator = chosen else { return }
            onChoose(separator)
        }
    }

    /// The separator chosen, or nil when the field doesn't hold one usable character.
    var chosen: Character? {
        if offersChoices, popUp.indexOfSelectedItem < WindowStatus.separatorChoices.count {
            return WindowStatus.separatorChoices[popUp.indexOfSelectedItem]
        }
        return Self.separator(from: field.stringValue)
    }

    /// One character that can split fields (`CSVParser.isUsableSeparator`): one UTF-16 unit that isn't a quote or a
    /// line break. Nil for anything else.
    static func separator(from text: String) -> Character? {
        guard text.count == 1, let character = text.first, CSVParser.isUsableSeparator(character) else { return nil }
        return character
    }

    @objc private func choiceChanged(_ sender: Any?) {
        field.isEnabled = popUp.indexOfSelectedItem == WindowStatus.separatorChoices.count
        if field.isEnabled { alert.window.makeFirstResponder(field) }
    }

    @objc private func confirm(_ sender: Any?) {
        guard chosen != nil else {
            NSSound.beep()
            field.selectText(nil)
            return
        }
        alert.window.sheetParent?.endSheet(alert.window, returnCode: .alertFirstButtonReturn)
    }
}
