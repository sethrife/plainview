import AppKit

/// Writes a picture of a window that is never shown. Used to check the interface from the command line.
@MainActor
public func writeSnapshot(of file: URL, to output: URL, dark: Bool) throws {
    _ = DocumentController(drafts: DraftStore(directory: .temporaryDirectory.appending(path: "plainview-snapshot")))
    let document = try Document(contentsOf: file, ofType: "public.data")
    document.makeWindowControllers()
    guard let window = document.windowControllers.first?.window, let view = window.contentView else { return }
    window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
    window.layoutIfNeeded()
    guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
    view.cacheDisplay(in: view.bounds, to: bitmap)
    try bitmap.representation(using: .png, properties: [:])?.write(to: output)
}
