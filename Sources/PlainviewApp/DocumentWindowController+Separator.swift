import AppKit
import PlainviewKit

extension DocumentWindowController {
    /// The separator choice of the type in use: in the editor only, as large CSV files use the simplified view for now.
    var separatorChoice: (any SeparatorChoice)? { bundle?.separatorChoice }

    @objc func chooseSeparator(_ sender: Any?) {
        guard let value = (sender as? NSMenuItem)?.representedObject as? String, let separator = value.first else { return }
        setSeparator(separator)
    }

    @objc func chooseOtherSeparator(_ sender: Any?) {
        guard let window, window.attachedSheet == nil, separatorChoice != nil else { return }
        SeparatorSheet(title: "Other Separator", button: "Use").begin(for: window) { [weak self] in self?.setSeparator($0) }
    }

    @objc func toggleFirstRowIsHeader(_ sender: Any?) {
        guard let choice = separatorChoice else { return }
        changeSeparatorSettings(actionName: "First Row Is Header") { $0.setFirstRowIsHeader(!choice.firstRowIsHeader) }
    }

    @objc func convertSeparator(_ sender: Any?) {
        guard let window, window.attachedSheet == nil, separatorChoice != nil else { return }
        SeparatorSheet(title: "Convert Separator To", button: "Convert", offersChoices: true,
                       current: separatorChoice?.separator).begin(for: window) { [weak self] separator in
            Task { await self?.convertSeparator(to: separator) }
        }
    }

    /// Reads fields split by `separator`, after collapsing expanded rows, which were laid out with the old one.
    /// One undo step, with the collapsing.
    func setSeparator(_ separator: Character) {
        guard let choice = separatorChoice, separator != choice.separator else { return }
        changeSeparatorSettings(actionName: "Change Separator") { $0.setSeparator(separator) }
    }

    /// Rewrites every row with `separator`, then reads fields split by it, as one undo step that also puts the old
    /// separator back. Nothing changes if the separator changed while the rows were being rewritten.
    func convertSeparator(to separator: Character) async {
        guard let choice = separatorChoice, separator != choice.separator else { return }
        let before = source.separatorSettingsValue
        guard await transform(actionName: "Convert Separator", isCurrent: { [weak self] in
            self?.separatorChoice?.separator == choice.separator
        }, { text, _ in
            .replace(try choice.converting(text, to: separator))
        }) else { return }
        source.setSeparator(separator)
        registerSeparatorUndo(restoring: before, actionName: "Convert Separator")
    }

    /// Collapses every expanded row, then changes the settings, as one undo step. Nothing changes when a row is invalid:
    /// its problem is shown and selected, as for Format.
    private func changeSeparatorSettings(actionName: String, _ change: (Document) -> Void) {
        if let problem = recordEditor?.firstProblem {
            NSSound.beep()
            show([problem])
            go(to: problem)
            return
        }
        guard recordEditor?.collapseAll() != false else { return }
        let before = source.separatorSettingsValue
        change(source)
        registerSeparatorUndo(restoring: before, actionName: actionName)
    }

    /// Registers undo that puts back `settings`, and redo that puts back the settings as they are now.
    private func registerSeparatorUndo(restoring settings: Document.SeparatorSettings, actionName: String) {
        let undo = surface.textView.undoManager
        let current = source.separatorSettingsValue
        undo?.registerUndo(withTarget: self) { controller in
            MainActor.assumeIsolated {
                controller.source.restoreSeparatorSettings(settings)
                controller.registerSeparatorUndo(restoring: current, actionName: actionName)
            }
        }
        undo?.setActionName(actionName)
    }
}
