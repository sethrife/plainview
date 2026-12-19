import AppKit
import Observation
import PlainviewEditor
import PlainviewKit
import SwiftUI

/// Shows one document: problem banner, editing area and status bar.
public final class DocumentWindowController: NSWindowController {
    /// Larger files use `LargeTextView`. TextKit 2 becomes very slow somewhere above 6 MB.
    static let largeFileLimit = 5_000_000

    public private(set) var surface: any TextSurface
    let status = WindowStatus()
    private let source: Document
    private let settings: AppSettings
    private let stack = NSStackView()
    private var isReloading = false
    private let banner: NSView
    let statusBar: NSView

    init(document: Document, settings: AppSettings = .shared) {
        source = document
        self.settings = settings
        surface = Self.makeSurface(text: document.text)
        banner = NSHostingView(rootView: ProblemBanner(status: status, document: document))
        statusBar = NSHostingView(rootView: StatusBar(status: status))

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 760, height: 560),
            styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.tabbingMode = .preferred
        window.tabbingIdentifier = "PlainviewDocument"
        // Drafts reopen through `DocumentController`; saved files are not reopened.
        window.isRestorable = false
        window.center()
        super.init(window: window)
        shouldCascadeWindows = true

        stack.orientation = .vertical
        stack.spacing = 0
        stack.alignment = .leading
        stack.distribution = .fill
        stack.addArrangedSubview(banner)
        stack.addArrangedSubview(surface.scrollView)
        stack.addArrangedSubview(statusBar)
        for view in [banner, statusBar] { fillWidth(view) }
        banner.isHidden = true
        window.contentView = stack

        document.onStateChange = { [weak self] in self?.refreshStatus() }
        document.onReload = { [weak self] in self?.reload() }
        connectSurface()
        observeSettings()
        refreshStatus()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not supported") }

    private static func makeSurface(text: String) -> any TextSurface {
        text.utf16.count > largeFileLimit ? LargeTextView(text: text) : EditorView(text: text)
    }

    private func fillWidth(_ view: NSView) {
        view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
    }

    // MARK: Connecting the text view

    private func connectSurface() {
        let textView = surface.textView
        source.textSource = { [unowned textView] in textView.string }
        let center = NotificationCenter.default
        // The storage reports every change. The text view's own notification can miss undo.
        center.addObserver(self, selector: #selector(storageChanged(_:)),
                           name: NSTextStorage.didProcessEditingNotification, object: textView.textStorage)
        center.addObserver(self, selector: #selector(selectionChanged),
                           name: NSTextView.didChangeSelectionNotification, object: textView)
        surface.scrollView.setContentHuggingPriority(.defaultLow, for: .vertical)
        fillWidth(surface.scrollView)
        textView.setSelectedRange(NSRange(location: 0, length: 0))
        settings.apply(to: textView, in: surface.scrollView)
        window?.initialFirstResponder = textView
        window?.makeFirstResponder(textView)
    }

    /// Replaces the text after the file was reloaded, keeping the caret where possible.
    private func reload() {
        isReloading = true
        defer { isReloading = false }
        let text = source.reloadedText
        let caret = min(surface.textView.selectedRange().location, text.utf16.count)
        if (surface is LargeTextView) == (text.utf16.count > Self.largeFileLimit) {
            surface.textView.string = text
        } else {
            NotificationCenter.default.removeObserver(self, name: nil, object: surface.textView)
            NotificationCenter.default.removeObserver(self, name: nil, object: surface.textView.textStorage)
            let index = stack.arrangedSubviews.firstIndex(of: surface.scrollView) ?? 1
            surface.scrollView.removeFromSuperview()
            surface = Self.makeSurface(text: text)
            stack.insertArrangedSubview(surface.scrollView, at: index)
            connectSurface()
        }
        surface.textView.setSelectedRange(NSRange(location: caret, length: 0))
        settings.apply(to: surface.textView, in: surface.scrollView)
        source.undoManager?.removeAllActions()
        refreshStatus()
    }

    @objc private func storageChanged(_ notification: Notification) {
        guard !isReloading, let storage = notification.object as? NSTextStorage,
              storage.editedMask.contains(.editedCharacters) else { return }
        source.textDidChange()
        // The text view is still in the middle of this edit, so the interface updates afterwards.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.refreshStatus()
            if self.source.isPlainviewDraft { self.synchronizeWindowTitleWithDocumentName() }
        }
    }

    @objc private func selectionChanged() { refreshPosition() }

    // MARK: Status

    private func refreshStatus() {
        status.encoding = source.format.encodingName
        status.lineEnding = source.format.lineEnding.rawValue
        status.isLarge = surface is LargeTextView
        status.problem = source.problem
        status.canConvertToUTF8 = source.format.encoding == .windowsCP1252
        banner.isHidden = source.problem == nil
        refreshPosition()
    }

    private func refreshPosition() {
        guard let editor = surface as? EditorView else {
            status.position = nil
            return
        }
        let caret = editor.textView.selectedRange().location
        let lines = editor.controller.lines
        let line = lines.line(at: caret)
        let before = NSRange(location: lines.starts[line], length: caret - lines.starts[line])
        let column = (editor.textView.string as NSString).substring(with: before).count
        status.position = (line + 1, column + 1)
    }

    private func observeSettings() {
        withObservationTracking {
            _ = (settings.fontName, settings.fontSize, settings.tabWidth, settings.wrapsLines)
        } onChange: { [weak self] in
            DispatchQueue.main.async {
                guard let self else { return }
                self.settings.apply(to: self.surface.textView, in: self.surface.scrollView)
                self.observeSettings()
            }
        }
    }

    /// The + button in the tab bar.
    public override func newWindowForTab(_ sender: Any?) {
        NSDocumentController.shared.newDocument(sender)
    }
}
