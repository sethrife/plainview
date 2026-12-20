import AppKit

/// Writes a picture of a window that is never shown. Used to check the interface from the command line.
@MainActor
public func writeSnapshot(of file: URL, to output: URL, dark: Bool) throws {
    _ = DocumentController(drafts: DraftStore(directory: .temporaryDirectory.appending(path: "plainview-snapshot")))
    let document = try Document(contentsOf: file, ofType: "public.data")
    document.makeWindowControllers()
    guard let controller = document.windowControllers.first as? DocumentWindowController,
          let window = controller.window, let content = window.contentView else { return }
    // Set before waiting, because controls redraw in the new colors a moment later.
    window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
    // Let validation finish, for at most five seconds.
    let deadline = Date(timeIntervalSinceNow: 5)
    while controller.bundle?.validator != nil, controller.status.diagnostics == nil, Date() < deadline {
        RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.01))
    }
    RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.01))
    window.toolbar?.validateVisibleItems()
    window.layoutIfNeeded()
    let view = content.superview ?? content // Includes the title bar.
    guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
    view.cacheDisplay(in: view.bounds, to: bitmap)
    try bitmap.representation(using: .png, properties: [:])?.write(to: output)
}
