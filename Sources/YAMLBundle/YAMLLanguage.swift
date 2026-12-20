import Foundation
import PlainviewKit
import SwiftTreeSitter
import TreeSitterYAML

/// YAML support. libyaml reads the data; Tree-sitter colors and collapses, because it copes with unfinished text.
public struct YAMLLanguage: LanguageBundle {
    public let info = BundleInfo(id: "yaml", name: "YAML", fileExtensions: ["yaml", "yml"], indentWidth: YAMLFormatter.indent)
    public let grammar: Grammar?
    public let formatter: (any TextFormatter)? = YAMLFormatter()
    public let validator: (any TextValidator)? = YAMLValidator()

    public init() {
        grammar = try? Grammar(
            language: Language(language: tree_sitter_yaml()),
            highlights: """
                [(string_scalar) (double_quote_scalar) (single_quote_scalar) (block_scalar)] @string
                [(integer_scalar) (float_scalar) (timestamp_scalar)] @number
                [(boolean_scalar) (null_scalar)] @literal
                (block_mapping_pair key: (flow_node [(plain_scalar) (double_quote_scalar) (single_quote_scalar)] @key))
                (flow_mapping (flow_pair key: (flow_node [(plain_scalar) (double_quote_scalar) (single_quote_scalar)] @key)))
                (flow_sequence (flow_pair key: (flow_node [(plain_scalar) (double_quote_scalar) (single_quote_scalar)] @key)))
                (escape_sequence) @escape
                [(anchor) (alias)] @anchor
                [(tag) (yaml_directive) (tag_directive) (reserved_directive)] @tag
                (comment) @comment
                """,
            foldTypes: ["block_mapping_pair", "block_sequence_item", "flow_mapping", "flow_sequence"])
    }

    public let commands = [
        BundleCommand(id: "yaml.sortKeys", title: "Sort Keys") { text, _ in
            try withLargeStack { .replace(try YAMLFile.diagnosing(text) { try YAMLSorter.sort($0) }) }
        },
        BundleCommand(id: "yaml.toJSON", title: "Convert to JSON") { text, options in
            try withLargeStack {
                try YAMLFile.diagnosing(text) { file in
                    let json = try JSONConverter.convert(file, indent: options.tabWidth)
                    let hasComments = try !file.comments(file.tokens()).isEmpty
                    return .newDraft(text: json, bundleID: "json",
                                     notice: hasComments ? "JSON has no comments, so they were left out. The YAML file still has them." : nil)
                }
            }
        },
    ]
}

struct YAMLValidator: TextValidator {
    func validate(_ text: String) -> [Diagnostic] {
        let found = try? withLargeStack { () -> [Diagnostic] in
            do {
                let file = try YAMLFile(reading: text)
                return file.source.diagnostics(file.duplicateKeys)
            } catch let problem as YAMLProblem { return YAMLSource(text).diagnostics([problem]) }
        }
        return found ?? []
    }
}

extension YAMLFile {
    /// Reads valid text and runs `work`. Every problem is thrown as a `Diagnostic`.
    static func diagnosing<Result>(_ text: String, _ work: (YAMLFile) throws -> Result) throws -> Result {
        do {
            let file = try YAMLFile(reading: text)
            if let duplicate = file.duplicateKeys.first { throw duplicate }
            return try work(file)
        } catch let problem as YAMLProblem { throw YAMLSource(text).diagnostics([problem])[0] }
    }
}
