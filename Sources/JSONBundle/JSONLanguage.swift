import Foundation
import PlainviewKit
import SwiftTreeSitter
import TreeSitterJSON

/// JSON support.
public struct JSONLanguage: LanguageBundle {
    public let info = BundleInfo(id: "json", name: "JSON", fileExtensions: ["json"])
    public let grammar: Grammar?
    public let formatter: (any TextFormatter)? = JSONFormatter()
    public let validator: (any TextValidator)? = JSONValidator()

    public init() { grammar = Self.sharedGrammar }

    /// The grammar, built once.
    static let sharedGrammar: Grammar? = try? Grammar(
            language: Language(language: tree_sitter_json()),
            highlights: """
                (string) @string
                (pair key: (string) @key)
                (number) @number
                [(true) (false) (null)] @literal
                (comment) @comment
                (escape_sequence) @escape
                """,
            foldTypes: ["object", "array"])

    public let commands = [
        BundleCommand(id: "json.minify", title: "Minify") { text, _ in
            try withLargeStack { .replace(JSONWriter.minified(try JSONReader.read(text).value)) }
        },
        BundleCommand(id: "json.sortKeys", title: "Sort Keys") { text, options in
            try withLargeStack {
                let sorted = JSONWriter.sorted(try JSONReader.read(text).value)
                return .replace(JSONWriter.pretty(sorted, indent: options.tabWidth) + finalNewline(of: text))
            }
        },
        BundleCommand(id: "json.toYAML", title: "Convert to YAML") { text, _ in
            try withLargeStack {
                .newDraft(text: try YAMLWriter.write(JSONReader.read(text).value), bundleID: "yaml", notice: nil)
            }
        },
    ]
}

struct JSONFormatter: TextFormatter {
    func format(_ text: String, options: FormatOptions) throws -> String {
        try withLargeStack {
            JSONWriter.pretty(try JSONReader.read(text).value, indent: options.tabWidth) + finalNewline(of: text)
        }
    }
}

struct JSONValidator: TextValidator {
    func validate(_ text: String) -> [Diagnostic] {
        // A new, empty document is not an error.
        if text.allSatisfy(\.isWhitespace) { return [] }
        do { return try withLargeStack { try JSONReader.read(text).warnings } } catch let problem as Diagnostic { return [problem] } catch { return [] }
    }
}

private func finalNewline(of text: String) -> String { text.last?.isNewline == true ? "\n" : "" }
