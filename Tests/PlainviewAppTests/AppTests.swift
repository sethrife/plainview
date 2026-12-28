import AppKit
import Testing
@testable import PlainviewApp

/// Parent of every app suite. They share one document controller, so they run one at a time.
@Suite(.serialized) enum AppTests {}

/// The first document controller created becomes `NSDocumentController.shared`.
@MainActor let testController = DocumentController(drafts: DraftStore(
    directory: FileManager.default.temporaryDirectory.appending(path: "plainview-tests-\(UUID().uuidString)")))

/// Whether `condition` holds within about 20 seconds, for work that ends on its own time.
@MainActor func waitUntil(_ condition: () -> Bool) async -> Bool {
    for _ in 0..<2000 {
        if condition() { return true }
        try? await Task.sleep(for: .milliseconds(10))
    }
    return false
}
