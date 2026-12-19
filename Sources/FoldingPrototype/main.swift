import AppKit
import PlainviewEditor

let sample = """
{
  "name": "plainview",
  "window": {
    "width": 900,
    "height": 600,
    "tabs": [
      "config.json",
      "deploy.yaml"
    ]
  },
  "tabSize": 2
}
"""

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

func makeMenu() -> NSMenu {
    let main = NSMenu()
    func submenu(_ title: String) -> NSMenu {
        let item = main.addItem(withTitle: title, action: nil, keyEquivalent: "")
        let menu = NSMenu(title: title)
        item.submenu = menu
        return menu
    }
    submenu("App").addItem(withTitle: "Quit", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
    let edit = submenu("Edit")
    edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
    edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
    edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
    edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
    edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
    edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
    let find = edit.addItem(withTitle: "Find", action: #selector(NSTextView.performTextFinderAction(_:)), keyEquivalent: "f")
    find.tag = NSTextFinder.Action.showFindInterface.rawValue
    let next = edit.addItem(withTitle: "Find Next", action: #selector(NSTextView.performTextFinderAction(_:)), keyEquivalent: "g")
    next.tag = NSTextFinder.Action.nextMatch.rawValue
    return main
}

/// Builds a JSON array of small objects of roughly the given size.
func largeSample(megabytes: Int) -> String {
    var text = "[\n"
    var index = 0
    while text.utf8.count < megabytes * 1_000_000 {
        text += "  {\n    \"id\": \(index),\n    \"name\": \"item \(index)\",\n    \"enabled\": true\n  },\n"
        index += 1
    }
    return text + "  {}\n]\n"
}

@MainActor func makeWindow(_ editor: EditorView) -> NSWindow {
    let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 700, height: 500),
        styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
    window.title = "Folding Prototype"
    window.contentView = editor.scrollView
    window.center()
    return window
}

/// Prints how long common actions take, including layout of the visible area.
@MainActor func measure(megabytes: Int) {
    let text = largeSample(megabytes: megabytes)
    let clock = ContinuousClock()
    print("\(megabytes) MB")
    print("  parse brackets:    \(clock.measure { _ = BracketScanner.ranges(in: text) })")
    var editor: EditorView!
    var window: NSWindow!
    func show() {
        window.layoutIfNeeded()
        editor.textView.textLayoutManager?.textViewportLayoutController.layoutViewport()
        _ = editor.gutter.visibleLines()
    }
    print("  open:              \(clock.measure { editor = EditorView(text: text, parse: BracketScanner.ranges); window = makeWindow(editor); show() })")
    let plain = EditorView(text: text)
    let plainWindow = makeWindow(plain)
    plainWindow.layoutIfNeeded()
    for attempt in 1...3 {
        let time = clock.measure {
            plain.textView.insertText(" ", replacementRange: NSRange(location: attempt, length: 0))
            plain.textView.textLayoutManager?.textViewportLayoutController.layoutViewport()
        }
        print("  type, plain #\(attempt):    \(time)")
    }
    print("  collapse one item: \(clock.measure { editor.controller.toggle(line: 1); show() })")
    print("  expand one item:   \(clock.measure { editor.controller.toggle(line: 1); show() })")
    print("  type one letter:   \(clock.measure { editor.textView.insertText(" ", replacementRange: NSRange(location: 1, length: 0)); show() })")
    print("  collapse all:      \(clock.measure { editor.controller.toggle(line: 0); show() })")
    print("  expand all:        \(clock.measure { editor.controller.toggle(line: 0); show() })")
}

/// Writes a picture of the sample with "window" collapsed.
@MainActor func snapshot(to path: String, dark: Bool) throws {
    let editor = EditorView(text: sample, parse: BracketScanner.ranges)
    let window = makeWindow(editor)
    window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
    editor.controller.toggle(line: 2)
    window.layoutIfNeeded()
    let view = editor.scrollView
    guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
    view.cacheDisplay(in: view.bounds, to: bitmap)
    try bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
}

let arguments = CommandLine.arguments
if arguments.count == 3, arguments[1] == "--measure", let megabytes = Int(arguments[2]) {
    measure(megabytes: megabytes)
    exit(0)
}
if arguments.count >= 3, arguments[1] == "--snapshot" {
    try snapshot(to: arguments[2], dark: arguments.last == "--dark")
    exit(0)
}

// An optional argument names a file to load. The prototype never writes it back.
let text = arguments.count > 1 ? try String(contentsOfFile: arguments[1], encoding: .utf8) : sample

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.mainMenu = makeMenu()

let editor = EditorView(text: text, parse: BracketScanner.ranges)
let window = makeWindow(editor)
window.makeKeyAndOrderFront(nil)
window.makeFirstResponder(editor.textView)
app.activate()
app.run()
