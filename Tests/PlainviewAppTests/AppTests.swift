import AppKit
import Testing
@testable import PlainviewApp

/// Parent of every app suite. They share one document controller, so they run one at a time.
@Suite(.serialized) enum AppTests {}

/// The first document controller created becomes `NSDocumentController.shared`.
@MainActor let testController = DocumentController(drafts: DraftStore(
    directory: FileManager.default.temporaryDirectory.appending(path: "plainview-tests-\(UUID().uuidString)")))
