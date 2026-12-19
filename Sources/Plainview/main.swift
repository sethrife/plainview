import AppKit
import PlainviewApp

let app = NSApplication.shared
let arguments = CommandLine.arguments
if arguments.count >= 4, arguments[1] == "--snapshot" {
    try writeSnapshot(of: URL(filePath: arguments[2]), to: URL(filePath: arguments[3]), dark: arguments.last == "--dark")
    exit(0)
}

let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
