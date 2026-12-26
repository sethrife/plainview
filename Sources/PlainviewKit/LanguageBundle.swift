import Foundation

/// Support for one file type. Bundles receive text and return results; they never touch views or files.
public protocol LanguageBundle: Sendable {
    var info: BundleInfo { get }
    var grammar: Grammar? { get }
    var formatter: (any TextFormatter)? { get }
    var validator: (any TextValidator)? { get }
    var commands: [BundleCommand] { get }
    /// Expands one record of a line-based format, such as JSONL. Nil for most file types.
    var recordExpander: (any RecordExpander)? { get }
}

extension LanguageBundle {
    public var recordExpander: (any RecordExpander)? { nil }
}

public struct BundleInfo: Sendable, Hashable, Identifiable {
    public let id: String
    public let name: String
    /// Lowercase, without the dot.
    public let fileExtensions: [String]
    /// How many spaces the Tab key indents by. Nil means it inserts a tab.
    public let indentWidth: Int?

    public init(id: String, name: String, fileExtensions: [String], indentWidth: Int? = nil) {
        self.id = id
        self.name = name
        self.fileExtensions = fileExtensions
        self.indentWidth = indentWidth
    }
}

public struct FormatOptions: Sendable, Equatable {
    public var tabWidth: Int
    public init(tabWidth: Int = 4) { self.tabWidth = tabWidth }
}

/// A problem in the text. Ranges are UTF-16.
public struct Diagnostic: Sendable, Equatable, Error {
    public enum Severity: Sendable { case error, warning }
    public let range: NSRange
    public let severity: Severity
    public let message: String

    public init(range: NSRange, severity: Severity = .error, message: String) {
        self.range = range
        self.severity = severity
        self.message = message
    }
}

/// Throws a `Diagnostic` when the text is invalid, and never changes what the text means.
public protocol TextFormatter: Sendable {
    func format(_ text: String, options: FormatOptions) throws -> String
}

public protocol TextValidator: Sendable {
    func validate(_ text: String) -> [Diagnostic]
}

/// Turns one record of a line-based format, such as a JSONL line, into indented text and back.
public protocol RecordExpander: Sendable {
    /// The record as indented text, without a final newline. Throws a `Diagnostic` with a range in `line`.
    func expand(_ line: String, options: FormatOptions) throws -> String
    /// The record as one line, without a newline. Throws a `Diagnostic` with a range in `text`.
    func collapse(_ text: String) throws -> String
    /// Problems in one record, expanded or not. Ranges are in `text`.
    func validate(_ text: String) -> [Diagnostic]
    /// The warning for a blank line between records, or nil when blank lines are fine.
    var blankLineWarning: String? { get }
}

extension RecordExpander {
    public var blankLineWarning: String? { nil }
}

/// An action such as Minify. `run` throws a `Diagnostic` when the text is invalid.
public struct BundleCommand: Sendable, Identifiable {
    public enum Scope: Sendable { case document, selection }
    public enum Result: Sendable, Equatable {
        case replace(String)
        /// Opens a new draft of the given file type, with an optional message for the user.
        case newDraft(text: String, bundleID: String, notice: String?)
    }

    public let id: String
    public let title: String
    public let scope: Scope
    /// The same command on one line of a line-based file, for the record list of a large file, which runs it on every
    /// line in the background. Nil when the command needs the whole text.
    public let lineChange: (@Sendable (String) throws -> String)?
    public let run: @Sendable (String, FormatOptions) throws -> Result

    public init(id: String, title: String, scope: Scope = .document,
                lineChange: (@Sendable (String) throws -> String)? = nil,
                run: @escaping @Sendable (String, FormatOptions) throws -> Result) {
        self.id = id
        self.title = title
        self.scope = scope
        self.lineChange = lineChange
        self.run = run
    }
}

/// The bundles built into the app.
public struct BundleRegistry: Sendable {
    public let bundles: [any LanguageBundle]

    public init(_ bundles: [any LanguageBundle]) { self.bundles = bundles }

    public func bundle(id: String) -> (any LanguageBundle)? { bundles.first { $0.info.id == id } }

    public func bundle(forExtension fileExtension: String) -> (any LanguageBundle)? {
        let wanted = fileExtension.lowercased()
        return bundles.first { $0.info.fileExtensions.contains(wanted) }
    }
}
