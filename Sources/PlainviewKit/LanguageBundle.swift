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
    /// Finds where records start when a record can span lines, such as a CSV row with a line break in a quoted field.
    /// Nil: every line is a record.
    var recordFinder: (any RecordFinder)? { get }
    /// Colors text for a type without a grammar, such as CSV, whose separator can change. Nil for none.
    var tokenizer: (any Tokenizer)? { get }
    /// Lets the user choose how fields are separated, such as CSV's comma. Nil for most file types.
    var separatorChoice: (any SeparatorChoice)? { get }
}

extension LanguageBundle {
    public var recordExpander: (any RecordExpander)? { nil }
    public var recordFinder: (any RecordFinder)? { nil }
    public var tokenizer: (any Tokenizer)? { nil }
    public var separatorChoice: (any SeparatorChoice)? { nil }

    /// Whether large files of this type open as a record list: records on one line each, or records that can span
    /// lines, such as CSV rows, found in the file's bytes by the finder's row scanner (`RecordFinder.rowScanner`).
    public var canUseRecordList: Bool {
        recordExpander != nil && (recordFinder == nil || recordFinder?.rowScanner != nil)
    }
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
    /// What records after the first need from it, such as CSV's header labels. `header` is the first record as saved.
    func context(forHeader header: String) -> RecordContext
    /// As `expand(_:options:)`, with what the record needs from the rest of the file.
    func expand(_ record: String, context: RecordContext, options: FormatOptions) throws -> String
    /// As `collapse(_:)`, with the context the record was expanded with.
    func collapse(_ text: String, context: RecordContext) throws -> String
    /// As `validate(_:)` for an expanded record, with the context it was expanded with.
    func validate(_ text: String, context: RecordContext) -> [Diagnostic]
    /// Whether an edit touching an expanded record's first or last character, such as typing right after it, changes
    /// the record. False for JSONL, where typing after the closing brace is outside the record; true for CSV, whose
    /// first and last lines are a label and a value.
    var editsAtEdgesJoin: Bool { get }
    /// How many spaces at the start of a line right after an expanded record mark it as continuing the record, such as
    /// CSV's value column. `record` is the expanded text. Nil: no line continues a record.
    func continuationIndent(context: RecordContext, record: String) -> Int?
    /// Problems in one collapsed row, as the record list checks it, with the header's context (`.none` for the header
    /// itself, or when there is no header). Ranges are in `row`.
    func checkRow(_ row: String, context: RecordContext) -> [Diagnostic]
    /// Whether a row holds no record: it isn't checked, has no ▸, and Format drops it.
    func isBlankRow(_ text: String) -> Bool
    /// The text of a row added to type a record in, such as CSV's empty fields under each label.
    func emptyRecord(context: RecordContext) -> String
    /// A row as the record list's Format writes it, such as CSV's with quotes only where needed. Throws a `Diagnostic`
    /// with a range in `row`, its message naming no line. The default collapses the row (`collapse(_:)`), which for
    /// JSONL writes it compactly.
    func formatRow(_ row: String) throws -> String
}

extension RecordExpander {
    public var blankLineWarning: String? { nil }
    public func context(forHeader header: String) -> RecordContext { .none }
    public func expand(_ record: String, context: RecordContext, options: FormatOptions) throws -> String {
        try expand(record, options: options)
    }
    public func collapse(_ text: String, context: RecordContext) throws -> String { try collapse(text) }
    public func validate(_ text: String, context: RecordContext) -> [Diagnostic] { validate(text) }
    public var editsAtEdgesJoin: Bool { false }
    public func continuationIndent(context: RecordContext, record: String) -> Int? { nil }
    public func checkRow(_ row: String, context: RecordContext) -> [Diagnostic] { validate(row) }
    public func isBlankRow(_ text: String) -> Bool { LineChecker.isBlank(text) }
    public func emptyRecord(context: RecordContext) -> String { "" }
    public func formatRow(_ row: String) throws -> String { try collapse(row) }
}

/// What a record needs from the rest of the file, kept with it while it is expanded.
public struct RecordContext: Sendable, Equatable {
    /// Labels for the record's fields, in order, such as a CSV header's names. Nil: fields are labeled by number.
    public var labels: [String]?
    /// The record as it was before expanding, so parts left unchanged can be kept as written.
    public var original: String?
    /// The line break to write inside a changed value that holds one, such as the file's own CRLF in the record list.
    /// Values left unchanged keep the breaks they had.
    public var lineBreak: String

    public init(labels: [String]? = nil, original: String? = nil, lineBreak: String = "\n") {
        self.labels = labels
        self.original = original
        self.lineBreak = lineBreak
    }

    public static let none = RecordContext()
}

/// Finds where records start, for a format whose records can span lines, such as CSV.
public protocol RecordFinder: Sendable {
    /// UTF-16 offsets where records start within `range` of `text`, sorted, at most `limit` of them; none when `limit`
    /// is zero or less. `range` starts where a record starts, which is always the first offset; an empty range gives
    /// just its start. `range` must end where a record ends or at the end of the text: a record still open at its end,
    /// such as a quote not yet closed, is read as if the text ended there (a CSV quote is taken as never closed). A
    /// line break at the very end of `range` doesn't start another record.
    func recordStarts(in text: NSString, range: NSRange, limit: Int) -> [Int]
    /// As `recordStarts(in:range:limit:)`, and whether where some record ends depends on text after it, such as a CSV
    /// quote that's never closed, which an edit further on could close. Without that, an edit can't move a start
    /// before it, so starts can be found again from the last one before an edit.
    func scanRecordStarts(in text: NSString, range: NSRange, limit: Int) -> RecordScan
    /// Finds rows in a file's bytes for the record list, or nil when the list can't show this format.
    var rowScanner: (any RowScanner)? { get }
}

extension RecordFinder {
    /// Not knowing, says that records can depend on text after them.
    public func scanRecordStarts(in text: NSString, range: NSRange, limit: Int) -> RecordScan {
        RecordScan(starts: recordStarts(in: text, range: range, limit: limit), readsPastEnds: true)
    }

    public var rowScanner: (any RowScanner)? { nil }
}

/// Where records start, from `RecordFinder.scanRecordStarts(in:range:limit:)`.
public struct RecordScan: Sendable, Equatable {
    public var starts: [Int]
    /// Whether where some record ends depends on text after it, such as a CSV quote that's never closed.
    public var readsPastEnds: Bool

    public init(starts: [Int], readsPastEnds: Bool) {
        self.starts = starts
        self.readsPastEnds = readsPastEnds
    }
}

/// Colors text for a bundle without a Tree-sitter grammar.
public protocol Tokenizer: Sendable {
    /// Tokens for the whole of `text`, sorted by location and never overlapping. `expanded` are the ranges of
    /// expanded records, sorted, colored as expanded records.
    func tokens(in text: String, expanded: [NSRange]) -> [Token]
    /// Tokens for one row of a record list, on its own: `isFirst` when it is the document's first row, such as a CSV
    /// header, which may be colored otherwise. The default colors it as `tokens(in:expanded:)` colors a whole text.
    func tokens(inRow row: String, isFirst: Bool) -> [Token]
}

extension Tokenizer {
    public func tokens(inRow row: String, isFirst: Bool) -> [Token] { tokens(in: row, expanded: []) }
}

/// A file type whose fields are split by a separator the user can choose, such as CSV.
public protocol SeparatorChoice: Sendable {
    /// The separator this bundle reads fields with: one UTF-16 unit that isn't a quote or a line break.
    var separator: Character { get }
    /// Whether the first row gives the labels of the fields.
    var firstRowIsHeader: Bool { get }
    /// The separator for files of this type when nothing else says.
    var defaultSeparator: Character { get }
    /// The separator `text` suggests when the user hasn't chosen one, or nil for the default.
    func guessedSeparator(in text: String) -> Character?
    /// The same type reading fields split by `separator`, with or without a header row. A separator that isn't one
    /// UTF-16 unit, or is a quote or a line break, can't split fields: the default separator is used instead.
    func configured(separator: Character, firstRowIsHeader: Bool) -> any LanguageBundle
    /// `text` with every row written with `separator` instead, quoting only what needs it.
    /// Throws a `Diagnostic` for the first quote that's never closed, or for a separator that can't split fields.
    func converting(_ text: String, to separator: Character) throws -> String
    /// One row, as the record list holds it, written with `separator` instead, as `converting(_:to:)` writes it: an
    /// empty row stays empty. Throws a `Diagnostic` with a range in `row` whose message names no line.
    func convertingRow(_ row: String, to separator: Character) throws -> String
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
