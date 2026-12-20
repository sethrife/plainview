import Foundation
import PlainviewKit

/// Fixes indentation and spacing with small edits, so comments, quotes and blank lines stay.
/// Nested blocks, including lists, are indented by two spaces.
struct YAMLFormatter: TextFormatter {
    /// The usual width for YAML. The tab width setting is for languages that leave the choice open.
    static let indent = 2

    func format(_ text: String, options: FormatOptions) throws -> String {
        try withLargeStack { try YAMLFile.diagnosing(text) { try Self.format($0).text } }
    }

    /// Also returns the formatted file, already read.
    static func format(_ file: YAMLFile) throws -> (text: String, file: YAMLFile) {
        let tokens = try file.tokens()
        var layout = Layout(source: file.source)
        for token in tokens { layout.add(token) }
        let text = String(layout.output)

        // Checks that neither the data nor the comments changed.
        let unsafe = YAMLProblem(range: 0..<1, message: "This file can't be formatted safely, so nothing was changed.")
        guard let result = try? YAMLFile(reading: text), let newTokens = try? result.tokens() else { throw unsafe }
        guard result.documents.map({ $0.signature() }) == file.documents.map({ $0.signature() }),
              result.comments(newTokens).map(result.source.string) == file.comments(tokens).map(file.source.string)
        else { throw unsafe }
        return (text, result)
    }
}

/// Copies tokens to the output with new spacing between them.
private struct Layout {
    private struct Block {
        let isSequence: Bool
        /// A list at the same column as its key, for which libyaml reports no start or end.
        var isImplicit = false
        let oldColumn: Int
        let column: Int
    }

    let source: YAMLSource
    var output: [Unicode.Scalar] = []
    private var blocks: [Block] = []
    /// The blocks that were open at the previous visible token.
    private var blocksBefore: [Block] = []
    private var flowDepth = 0
    private var flowBase = 0
    /// Whether a key starts at the next visible token.
    private var startsKey = false
    private var previous = YAMLToken.Kind.other
    private var position = 0

    init(source: YAMLSource) {
        self.source = source
        output.reserveCapacity(source.scalars.count)
    }

    private var childColumn: Int { (blocks.last?.column ?? -YAMLFormatter.indent) + YAMLFormatter.indent }

    mutating func add(_ token: YAMLToken) {
        trackBlocks(token)
        // Marks without text, such as the end of a block, only change the state.
        guard token.end > token.start || token.kind == .end else {
            if token.kind == .key { startsKey = true }
            return
        }
        let column = self.column(of: token)
        let isFirstOnLine = addGap(before: token, column: column)
        addText(of: token)

        switch token.kind {
        case .flowOpen:
            if flowDepth == 0 {
                let isInList = blocks.last?.isSequence == true
                flowBase = isFirstOnLine ? column : isInList ? childColumn : blocks.last?.column ?? 0
            }
            flowDepth += 1
        case .flowClose: flowDepth -= 1
        default: break
        }
        blocksBefore = blocks
        startsKey = false
        previous = token.kind
        position = token.end
    }

    private mutating func trackBlocks(_ token: YAMLToken) {
        guard flowDepth == 0 else { return }
        switch token.kind {
        case .sequenceStart, .mappingStart:
            blocks.append(Block(isSequence: token.kind == .sequenceStart, oldColumn: source.column(of: token.start), column: childColumn))
        case .entry where blocks.last?.isSequence == false:
            blocks.append(Block(isSequence: true, isImplicit: true, oldColumn: source.column(of: token.start), column: childColumn))
        case .key, .value, .blockEnd:
            if blocks.last?.isImplicit == true { blocks.removeLast() }
            if token.kind == .blockEnd { blocks.removeLast() }
        default: break
        }
    }

    /// Where the token goes if it is the first on its line.
    private func column(of token: YAMLToken) -> Int {
        if flowDepth > 0 { return flowBase + YAMLFormatter.indent * (token.kind == .flowClose ? flowDepth - 1 : flowDepth) }
        switch token.kind {
        case .documentMark, .end: return 0
        case .entry, .key, .value: return blocks.last?.column ?? 0
        default: return startsKey ? blocks.last?.column ?? 0 : childColumn
        }
    }

    // MARK: Between tokens

    /// Writes the spaces, comments and blank lines before a token. Returns whether it is the first on its line.
    private mutating func addGap(before token: YAMLToken, column: Int) -> Bool {
        var start = position
        var isLineStart = source.isLineStart(position)
        while true {
            let content = source.skipBlanks(start)
            let end = min(source.lineEnd(from: content), max(token.start, content))
            if end == token.start, content == token.start {
                if token.kind == .end { return isLineStart }
                if isLineStart { addSpaces(column) } else { addSpacing(start..<content, before: token) }
                return isLineStart
            }
            // The rest of a line, or a whole one: blank or a comment.
            if content < end {
                if isLineStart { addSpaces(commentColumn(source.column(of: content), before: token, column)) }
                var last = end
                while YAMLSource.isBlank(source.scalars[last - 1]) { last -= 1 }
                output.append(contentsOf: source.scalars[(isLineStart ? content : start)..<last])
            }
            guard end < token.start else { return isLineStart } // A comment that ends the file.
            start = addBreak(at: end)
            isLineStart = true
        }
    }

    /// The spaces between two tokens on the same line.
    private mutating func addSpacing(_ gap: Range<Int>, before token: YAMLToken) {
        if flowDepth == 0, [.entry, .key, .value].contains(previous) {
            addSpaces(1)
        } else if flowDepth == 0, token.kind == .value, [.text, .flowClose].contains(previous) {
            return // No space before the colon.
        } else {
            output.append(contentsOf: source.scalars[gap])
        }
    }

    /// Lines a comment up with the next entry if it was before, else with the open block it was in.
    private func commentColumn(_ old: Int, before token: YAMLToken, _ column: Int) -> Int {
        if flowDepth > 0 { return flowBase + YAMLFormatter.indent * flowDepth }
        if token.kind != .end, source.column(of: token.start) == old { return column }
        let open = blocksBefore.last { $0.oldColumn == old } ?? blocksBefore.last { $0.oldColumn <= old }
        return open?.column ?? 0
    }

    private mutating func addSpaces(_ count: Int) { output.append(contentsOf: repeatElement(" ", count: count)) }

    /// Copies the line break at `offset` and returns the offset after it.
    private mutating func addBreak(at offset: Int) -> Int {
        guard offset < source.scalars.count else { return offset }
        let isPair = source.scalars[offset] == "\r" && offset + 1 < source.scalars.count && source.scalars[offset + 1] == "\n"
        let end = offset + (isPair ? 2 : 1)
        output.append(contentsOf: source.scalars[offset..<end])
        return end
    }

    // MARK: Tokens

    private mutating func addText(of token: YAMLToken) {
        var lineEnd = min(source.lineEnd(from: token.start), token.end)
        guard lineEnd < token.end else {
            output.append(contentsOf: source.scalars[token.start..<token.end])
            return
        }
        let isBlock = token.kind == .blockText
        var last = lineEnd
        while isBlock, YAMLSource.isBlank(source.scalars[last - 1]) { last -= 1 }
        output.append(contentsOf: source.scalars[token.start..<last])

        let margins = isBlock ? blockMargins(token, firstLine: token.start..<lineEnd) : nil
        while lineEnd < token.end {
            let start = addBreak(at: lineEnd)
            lineEnd = min(source.lineEnd(from: start), token.end)
            if isBlock {
                addBlockLine(start..<lineEnd, margins)
            } else {
                addWrappedLine(start..<lineEnd)
            }
        }
    }

    /// The old and new indentation of a block string's text. Nil when the text stays where it is.
    private func blockMargins(_ token: YAMLToken, firstLine: Range<Int>) -> (old: Int, new: Int)? {
        guard let block = blocks.last else { return nil }
        let header = source.scalars[firstLine].prefix { $0 != "#" }
        if let digit = header.first(where: { ("1"..."9").contains($0) }) {
            let width = Int(digit.value) - 0x30
            return (block.oldColumn + width, block.column + width)
        }
        var line = source.line(at: token.start) + 1
        while source.start(ofLine: line) < token.end {
            let start = source.start(ofLine: line)
            var content = start
            while content < token.end, source.scalars[content] == " " { content += 1 }
            if content < token.end, !YAMLSource.isBreak(source.scalars[content]) { return (content - start, childColumn) }
            line += 1
        }
        return (Int.max, childColumn) // Only blank lines.
    }

    private mutating func addBlockLine(_ line: Range<Int>, _ margins: (old: Int, new: Int)?) {
        guard let margins else {
            output.append(contentsOf: source.scalars[line])
            return
        }
        let spaces = source.scalars[line].prefix { $0 == " " }.count
        if spaces == line.count, spaces <= margins.old { return } // Blank.
        addSpaces(margins.new)
        output.append(contentsOf: source.scalars[(line.lowerBound + min(spaces, margins.old))..<line.upperBound])
    }

    /// A later line of plain or quoted text, where YAML ignores indentation.
    private mutating func addWrappedLine(_ line: Range<Int>) {
        let content = min(source.skipBlanks(line.lowerBound), line.upperBound)
        if flowDepth == 0, blocks.isEmpty {
            output.append(contentsOf: source.scalars[line])
        } else if content < line.upperBound {
            addSpaces(flowDepth > 0 ? flowBase + YAMLFormatter.indent * flowDepth : childColumn)
            output.append(contentsOf: source.scalars[content..<line.upperBound])
        }
    }
}
