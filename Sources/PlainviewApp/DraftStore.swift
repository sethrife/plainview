import Foundation

/// Files for documents the user has not saved anywhere yet.
public struct DraftStore: Sendable {
    public let directory: URL

    public init(directory: URL) {
        self.directory = directory.resolvingSymlinksInPath()
    }

    public static let standard = DraftStore(directory: URL.applicationSupportDirectory
        .appending(path: "Plainview/Drafts", directoryHint: .isDirectory))

    /// Creates an empty draft file.
    public func create() throws -> URL {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appending(path: "\(UUID().uuidString).txt")
        try Data().write(to: url, options: .withoutOverwriting)
        return url
    }

    /// Every draft, oldest first.
    public func all() -> [URL] {
        let keys: Set<URLResourceKey> = [.creationDateKey]
        let urls = (try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: Array(keys), options: .skipsHiddenFiles)) ?? []
        func created(_ url: URL) -> Date { (try? url.resourceValues(forKeys: keys).creationDate) ?? .distantPast }
        return urls.filter { $0.pathExtension == "txt" }
            .sorted { (created($0), $0.lastPathComponent) < (created($1), $1.lastPathComponent) }
    }

    public func contains(_ url: URL?) -> Bool {
        url?.resolvingSymlinksInPath().deletingLastPathComponent().path == directory.path
    }

    /// The name shown for a draft: its first line with any text.
    public static func name(for text: some StringProtocol) -> String {
        let line = text.split(whereSeparator: \.isNewline).lazy
            .map { $0.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty }
        return line.map { String($0.prefix(40)) } ?? "Untitled"
    }

    /// Reads only the start of the file.
    public func name(of url: URL) -> String {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return "Untitled" }
        defer { try? handle.close() }
        let data = (try? handle.read(upToCount: 4096)) ?? Data()
        return Self.name(for: String(decoding: data, as: UTF8.self))
    }

    // MARK: File types chosen for drafts

    private var typesURL: URL { directory.appending(path: "Types.plist") }

    /// The bundle id chosen for a draft, if any.
    public func type(of url: URL) -> String? { types()[url.lastPathComponent] }

    public func setType(_ id: String?, of url: URL) throws {
        var types = types().filter { FileManager.default.fileExists(atPath: directory.appending(path: $0.key).path) }
        types[url.lastPathComponent] = id
        try PropertyListEncoder().encode(types).write(to: typesURL, options: .atomic)
    }

    private func types() -> [String: String] {
        guard let data = try? Data(contentsOf: typesURL) else { return [:] }
        return (try? PropertyListDecoder().decode([String: String].self, from: data)) ?? [:]
    }

    /// Moves a draft to the Trash and returns its new location.
    public func trash(_ url: URL) throws -> URL? {
        var result: NSURL?
        try FileManager.default.trashItem(at: url, resultingItemURL: &result)
        return result as URL?
    }

    public func restore(_ trashed: URL) throws -> URL {
        let url = directory.appending(path: "\(UUID().uuidString).txt")
        try FileManager.default.moveItem(at: trashed, to: url)
        return url
    }
}
