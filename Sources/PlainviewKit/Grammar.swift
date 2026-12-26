import Foundation
import SwiftTreeSitter

/// What a piece of text is, for coloring. Raw values are the capture names used in queries.
public enum TokenKind: String, Sendable, CaseIterable {
    case key, string, number, literal, escape, comment, anchor, tag
}

public struct Token: Sendable, Equatable {
    public let range: NSRange
    public let kind: TokenKind

    public init(range: NSRange, kind: TokenKind) {
        self.range = range
        self.kind = kind
    }
}

/// A Tree-sitter parser with its coloring rules and the node types that can collapse.
public struct Grammar: Sendable {
    let language: Language
    let highlights: Query
    let foldTypes: Set<String>

    /// Capture names in `highlights` must be `TokenKind` raw values. Later patterns win where they overlap.
    public init(language: Language, highlights: String, foldTypes: Set<String>) throws {
        self.language = language
        self.highlights = try Query(language: language, data: Data(highlights.utf8))
        self.foldTypes = foldTypes
    }
}

/// A parsed document. `edit` keeps positions right until a fresh parse arrives.
public struct SyntaxTree: Sendable {
    let tree: Tree
    let grammar: Grammar

    /// Parses `text`, reusing an earlier tree that was kept up to date with `edit`.
    public static func parse(_ text: String, grammar: Grammar, reusing old: SyntaxTree? = nil) -> SyntaxTree? {
        let parser = Parser()
        guard (try? parser.setLanguage(grammar.language)) != nil,
              let data = text.data(using: .utf16LittleEndian) else { return nil }
        let result = parser.parse(tree: old?.tree) { byte, _ in
            byte < data.count ? data[byte..<min(byte + 65536, data.count)] : nil
        }
        guard let tree = result?.copy() else { return nil }
        // Tree-sitter can reuse damaged parts of an old tree, even after the text is valid again.
        if old != nil, tree.rootNode?.hasError != false { return parse(text, grammar: grammar) }
        return SyntaxTree(tree: tree, grammar: grammar)
    }

    /// Moves everything after an edit. `editedRange` is in the new text; `delta` is the change in length.
    public func edited(_ editedRange: NSRange, delta: Int) -> SyntaxTree {
        // Rows and columns are unused here, so only byte offsets need to be right.
        let edit = InputEdit(
            startByte: editedRange.location * 2, oldEndByte: (NSMaxRange(editedRange) - delta) * 2,
            newEndByte: NSMaxRange(editedRange) * 2, startPoint: .zero, oldEndPoint: .zero, newEndPoint: .zero)
        return tree.edit(edit).map { SyntaxTree(tree: $0, grammar: grammar) } ?? self
    }

    /// Tokens touching `range`, in the order they should be applied.
    public func tokens(in range: NSRange) -> [Token] {
        let cursor = grammar.highlights.execute(in: tree)
        cursor.setRange(range)
        var found: [(order: Int, token: Token)] = []
        while let match = cursor.next() {
            for capture in match.captures {
                guard let kind = capture.name.flatMap(TokenKind.init), capture.range.length > 0 else { continue }
                found.append((match.patternIndex, Token(range: capture.range, kind: kind)))
            }
        }
        return found.sorted { ($0.order, $0.token.range.location) < ($1.order, $1.token.range.location) }.map(\.token)
    }

    /// The smallest range covering everything that parsed differently. `old` must be up to date with `edited`.
    public func changedRange(from old: SyntaxTree) -> NSRange? {
        let ranges = tree.changedRanges(from: old.tree).map(\.bytes)
        guard let start = ranges.map(\.lowerBound).min(), let end = ranges.map(\.upperBound).max() else { return nil }
        return NSRange(location: Int(start) / 2, length: Int(end - start) / 2)
    }

    public func foldRanges() -> [FoldRange] {
        guard let cursor = tree.rootNode?.treeCursor else { return [] }
        var ranges: [FoldRange] = []
        while true {
            if let node = cursor.currentNode, node.childCount > 0, let type = node.nodeType,
               grammar.foldTypes.contains(type) {
                ranges.append(FoldRange(start: node.range.location, end: NSMaxRange(node.range)))
            }
            if cursor.goToFirstChild() { continue }
            while !cursor.gotoNextSibling() {
                if !cursor.gotoParent() { return ranges }
            }
        }
    }
}
