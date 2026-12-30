import Foundation
import Testing
import PlainviewApp

@Test func draftNamesComeFromTheFirstLineWithText() {
    #expect(DraftStore.name(for: "\n  Title \nbody") == "Title")
    #expect(DraftStore.name(for: " \n\t\n") == "Untitled")
    #expect(DraftStore.name(for: String(repeating: "a", count: 90)).count == 40)
}

@Test func aDraftKeepsTheNameItIsGiven() throws {
    let folder = URL.temporaryDirectory.appending(path: "plainview-store-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: folder) }
    let store = DraftStore(directory: folder)
    let url = try store.create()
    try Data("first line".utf8).write(to: url)
    try store.setType("json", of: url)
    #expect(store.name(of: url) == "first line")
    try store.setCustomName("Mine", of: url)
    #expect(DraftStore(directory: folder).name(of: url) == "Mine")
    #expect(store.type(of: url) == "json")
    #expect(store.all().count == 1)
    try store.setCustomName(nil, of: url)
    #expect(store.name(of: url) == "first line")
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
