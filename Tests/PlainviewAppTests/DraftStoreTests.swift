import Foundation
import Testing
import PlainviewApp

@Test func draftNamesComeFromTheFirstLineWithText() {
    #expect(DraftStore.name(for: "\n  Title \nbody") == "Title")
    #expect(DraftStore.name(for: " \n\t\n") == "Untitled")
    #expect(DraftStore.name(for: String(repeating: "a", count: 90)).count == 40)
}

@Test func draftFilesAreCreatedListedAndRecognized() throws {
    let folder = URL.temporaryDirectory.appending(path: "plainview-store-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: folder) }
    let store = DraftStore(directory: folder)
    #expect(store.all().isEmpty)
    let url = try store.create()
    #expect(store.all().map(\.lastPathComponent) == [url.lastPathComponent])
    #expect(store.contains(url))
    #expect(!store.contains(URL(filePath: "/tmp/other.txt")))
    #expect(!store.contains(nil))
}
