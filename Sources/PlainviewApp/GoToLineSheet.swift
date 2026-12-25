import AppKit

/// The Go to Line sheet. A number it can't read beeps and leaves the sheet open, with the text selected to type over.
@MainActor
final class GoToLineSheet: NSObject {
    let alert = NSAlert()
    let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 200, height: 24))

    override init() {
        super.init()
        alert.messageText = "Go to Line"
        field.placeholderString = "Line number"
        alert.accessoryView = field
        // Go checks the number first, and ends the sheet itself only once it can read it.
        let button = alert.addButton(withTitle: "Go")
        button.target = self
        button.action = #selector(go(_:))
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
    }

    /// Shows the sheet on `window`, and calls `onGo` with the one-based line once Go is chosen with a number.
    /// The sheet keeps itself until it ends.
    func begin(for window: NSWindow, onGo: @escaping (Int) -> Void) {
        alert.beginSheetModal(for: window) { [self] response in
            guard response == .alertFirstButtonReturn, let number = Self.lineNumber(from: field.stringValue) else { return }
            onGo(number)
        }
    }

    /// Go: ends the sheet with a number it can read, or else beeps and selects the text.
    @objc func go(_ sender: Any?) {
        guard Self.lineNumber(from: field.stringValue) != nil else {
            NSSound.beep()
            field.selectText(nil)
            return
        }
        alert.window.sheetParent?.endSheet(alert.window, returnCode: .alertFirstButtonReturn)
    }

    /// A line number of 1 or more, in ASCII digits, which may be grouped with the locale's grouping separator,
    /// a comma or a space. Nil for anything else.
    static func lineNumber(from text: String, locale: Locale = .current) -> Int? {
        let separators = Set([",", " ", "\u{00A0}", "\u{202F}"] + [locale.groupingSeparator].compactMap { $0 })
        let digits = text.trimmingCharacters(in: .whitespaces).filter { !separators.contains(String($0)) }
        guard !digits.isEmpty, digits.allSatisfy({ $0.isASCII && $0.isNumber }), let number = Int(digits), number > 0 else {
            return nil
        }
        return number
    }
}
