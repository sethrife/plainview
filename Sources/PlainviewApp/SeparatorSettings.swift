import CSVBundle
import Foundation
import Synchronization

/// How a file of a type with a separator, such as CSV, is read. `separator` nil means the guess or the default.
/// Kept with the file in an extended attribute, so it follows the file when it moves.
struct SeparatorSettings: Codable, Hashable, Sendable {
    var separator: String?
    var firstRowIsHeader = true

    init(separator: String? = nil, firstRowIsHeader: Bool = true) {
        self.separator = separator
        self.firstRowIsHeader = firstRowIsHeader
    }

    /// Reads what it can: a missing key keeps its default, and a separator that can't split fields
    /// (`CSVParser.isUsableSeparator`) is dropped for the guess or the default.
    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let separator = try? container.decodeIfPresent(String.self, forKey: .separator)
        if let separator, separator.count == 1, let character = separator.first,
           CSVParser.isUsableSeparator(character) {
            self.separator = separator
        }
        firstRowIsHeader = (try? container.decodeIfPresent(Bool.self, forKey: .firstRowIsHeader)) ?? true
    }

    // MARK: On the file

    /// The extended attribute that keeps the settings.
    static let attribute = "app.plainview.csv"

    /// The settings kept on a file, or nil when it has none that can be read.
    static func read(from url: URL) -> SeparatorSettings? {
        let size = getxattr(url.path, attribute, nil, 0, 0, 0)
        guard size > 0 else { return nil }
        var data = Data(count: size)
        let read = data.withUnsafeMutableBytes { getxattr(url.path, attribute, $0.baseAddress, size, 0, 0) }
        guard read == size else { return nil }
        return try? JSONDecoder().decode(SeparatorSettings.self, from: data)
    }

    /// Writes the settings to the file, or removes them when they are the defaults. A file that can't keep them, such
    /// as on some network disks, keeps them only while it is open.
    func write(to url: URL) {
        guard self != SeparatorSettings() else {
            removexattr(url.path, Self.attribute, 0)
            return
        }
        guard let data = try? JSONEncoder().encode(self) else { return }
        _ = data.withUnsafeBytes { setxattr(url.path, Self.attribute, $0.baseAddress, data.count, 0, 0) }
    }
}

/// A document's separator settings, and when they are written to its file: at once, or with the text of the next save
/// for settings changed along with the text, such as by Convert Separator in the record list. So the file never holds
/// one text with another text's separator.
///
/// Behind locks: saves, which write the settings to the file, may run away from the main thread.
final class FileSeparatorSettings: Sendable {
    /// Settings changed for text not saved yet, which the next save writes to the file with that text, even the
    /// defaults, which it then writes by removing any kept there.
    private struct Awaited: Sendable {
        /// Whether settings wait for a save.
        var isAwaiting = false
        /// Meanwhile, the separator of the text on disk, which settings written at once, such as the header's, keep.
        var diskSeparator: String?
        /// Counts changes that wait, so a save can tell whether one came after it started.
        var version = 0
    }

    private let settings = Mutex(SeparatorSettings())
    private let awaited = Mutex(Awaited())

    /// The settings the document reads with.
    var value: SeparatorSettings { settings.withLock { $0 } }

    /// Changes the settings in memory only. Gives the settings before and after, for `writeNow(_:to:)` or
    /// `awaitSave(changingFrom:)`.
    @discardableResult
    func change(_ change: (inout SeparatorSettings) -> Void) -> (before: SeparatorSettings, after: SeparatorSettings) {
        settings.withLock { settings in
            let before = settings
            change(&settings)
            return (before, settings)
        }
    }

    /// Writes `settings` to the file at once, but while settings wait for a save, with the separator of the text on disk.
    func writeNow(_ settings: SeparatorSettings, to url: URL?) {
        guard let url else { return }
        var written = settings
        awaited.withLock { if $0.isAwaiting { written.separator = $0.diskSeparator } }
        written.write(to: url)
    }

    /// Leaves settings changed from `before` for the next save to write with its text.
    func awaitSave(changingFrom before: SeparatorSettings) {
        awaited.withLock { awaited in
            if !awaited.isAwaiting {
                awaited.isAwaiting = true
                awaited.diskSeparator = before.separator
            }
            awaited.version += 1
        }
    }

    /// When settings wait for a save, the count of those changes, for `linesSaved(to:readWith:awaiting:isCopy:)`.
    var awaitedVersion: Int? { awaited.withLock { $0.isAwaiting ? $0.version : nil } }

    /// A save of the document's text wrote `url`, which replaces the file and with it the settings kept on it.
    func textSaved(to url: URL, isCopy: Bool) {
        let settings = value
        let wasAwaited = !isCopy && awaited.withLock { awaited in
            defer { awaited.isAwaiting = false }
            return awaited.isAwaiting
        }
        if settings != SeparatorSettings() || wasAwaited { settings.write(to: url) }
    }

    /// A save in line mode wrote `url` with lines read with `snapshot`, taken with `version` (`awaitedVersion`) as it
    /// started. The file keeps the separator those lines were read with, whatever changed while it was written: a
    /// separator chosen since reads other text, which a later save writes. The header row reads any text: as it is
    /// now, which may have been written at once to the file this save replaced.
    func linesSaved(to url: URL, readWith snapshot: SeparatorSettings, awaiting version: Int?, isCopy: Bool) {
        let written = SeparatorSettings(separator: snapshot.separator, firstRowIsHeader: value.firstRowIsHeader)
        if written != SeparatorSettings() || written != snapshot || version != nil { written.write(to: url) }
        guard !isCopy else { return }
        awaited.withLock { awaited in
            guard awaited.isAwaiting else { return }
            if awaited.version == version {
                awaited.isAwaiting = false
            } else {
                // Changed again while it wrote: the disk now holds the snapshot's text.
                awaited.diskSeparator = snapshot.separator
            }
        }
    }
}
