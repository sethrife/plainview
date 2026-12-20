import Foundation
import PlainviewKit

/// Sorts every mapping by key by moving whole entries, with their comments.
struct YAMLSorter {
    private let source: YAMLSource
    private let comments: [Range<Int>]

    static func sort(_ original: YAMLFile) throws -> String {
        // Formatting first puts comments and entries at known columns.
        var (text, file) = try YAMLFormatter.format(original)
        // Every entry needs its own line break to be movable.
        let addsBreak = !file.source.isLineStart(file.source.scalars.count)
        if addsBreak {
            text += "\n"
            file = try YAMLFile(reading: text)
        }
        let comments = file.comments(try file.tokens())
        let sorter = YAMLSorter(source: file.source, comments: comments)
        var output: [Unicode.Scalar] = []
        var position = 0
        for document in file.documents { try sorter.render(document, from: &position, into: &output) }
        output.append(contentsOf: file.source.scalars[position...])
        if addsBreak { output.removeLast() }

        let result = String(output)
        try sorter.check(result, against: original)
        return result
    }

    /// Checks that only the order changed.
    private func check(_ result: String, against original: YAMLFile) throws {
        let unsafe = YAMLProblem(range: 0..<1, message: "These keys can't be sorted safely, so nothing was changed.")
        let file: YAMLFile
        do { file = try YAMLFile(reading: result) } catch let problem as YAMLProblem {
            guard case .unknownAlias(let name) = problem.kind else { throw unsafe }
            throw YAMLProblem(range: 0..<1, message: "Sorting would put the alias \(name) before its anchor, so nothing was changed.")
        }
        // With a repeated anchor name, an alias could silently change its meaning.
        for document in original.documents {
            if let name = document.repeatedAnchor() {
                throw YAMLProblem(range: 0..<1, message: "The anchor \(name) is defined twice, so sorting isn't safe.")
            }
        }
        func sortedComments(_ file: YAMLFile) throws -> [String] { file.comments(try file.tokens()).map(file.source.string).sorted() }
        guard file.documents.map({ $0.signature(sortsKeys: true) }) == original.documents.map({ $0.signature(sortsKeys: true) }),
              try sortedComments(file) == sortedComments(original) else { throw unsafe }
    }

    /// Copies the text from `position` to the end of `node`, with the mappings in it sorted.
    private func render(_ node: YAMLNode, from position: inout Int, into output: inout [Unicode.Scalar]) throws {
        switch node.content {
        case .scalar, .alias: break
        case .sequence(let items):
            for item in items { try render(item, from: &position, into: &output) }
        case .mapping(let members):
            if members.isEmpty { return }
            let entries = node.isFlow ? flowEntries(members) : blockEntries(members)
            let order = try sortedOrder(members, entries, isFlow: node.isFlow)
            if order == Array(members.indices) {
                for member in members { try render(member.value, from: &position, into: &output) }
                return
            }
            output.append(contentsOf: source.scalars[position..<entries[0].lowerBound])
            let column = source.column(of: members[0].key.start)
            for (slot, index) in order.enumerated() {
                if slot > 0 { output.append(contentsOf: source.scalars[entries[slot - 1].upperBound..<entries[slot].lowerBound]) }
                var start = entries[index].lowerBound
                if !node.isFlow {
                    // The first entry may follow a dash. Every other one starts its line.
                    if source.isLineStart(start) { start = source.skipBlanks(start) }
                    if source.isLineStart(entries[slot].lowerBound) { output.append(contentsOf: repeatElement(" ", count: column)) }
                }
                try render(members[index].value, from: &start, into: &output)
                output.append(contentsOf: source.scalars[start..<entries[index].upperBound])
            }
            position = entries[entries.count - 1].upperBound
        }
    }

    private func sortedOrder(_ members: [(key: YAMLNode, value: YAMLNode)], _ entries: [Range<Int>], isFlow: Bool) throws -> [Int] {
        let keys = members.map { member -> [UInt32] in
            let text = if case .scalar(let text, _) = member.key.content { text } else { source.string(member.key.start..<member.key.end) }
            return text.unicodeScalars.map(\.value)
        }
        let order = members.indices.sorted { keys[$0] == keys[$1] ? $0 < $1 : keys[$0].lexicographicallyPrecedes(keys[$1]) }
        if order == Array(members.indices) { return order }
        if isFlow, let comment = comments.first(where: { $0.lowerBound >= entries[0].lowerBound && $0.upperBound <= entries[entries.count - 1].upperBound }) {
            throw YAMLProblem(range: comment, message: "Can't sort around this comment, because it isn't clear which key it belongs to.")
        }
        if !isFlow, let complex = members.first(where: { !isFollowedByColon($0.key) }) {
            throw YAMLProblem(range: complex.key.start..<complex.key.end, message: "Can't sort keys written with a question mark.")
        }
        return order
    }

    private func isFollowedByColon(_ key: YAMLNode) -> Bool {
        let next = source.skipBlanks(key.end)
        return next < source.scalars.count && source.scalars[next] == ":"
    }

    // MARK: What belongs to an entry

    private func flowEntries(_ members: [(key: YAMLNode, value: YAMLNode)]) -> [Range<Int>] {
        members.map { key, value in
            if value.end > value.start { return key.start..<value.end }
            let colon = source.skipBlanks(key.end)
            return key.start..<(colon < source.scalars.count && source.scalars[colon] == ":" ? colon + 1 : key.end)
        }
    }

    /// Whole lines: the entry, the comments above it at its own column, and deeper comments below it.
    /// Blank lines between entries belong to neither and stay where they are.
    private func blockEntries(_ members: [(key: YAMLNode, value: YAMLNode)]) -> [Range<Int>] {
        let column = source.column(of: members[0].key.start)
        var entries: [Range<Int>] = []
        for (key, value) in members {
            let keyLine = source.line(at: key.start)
            var start: Int
            if let previous = entries.last {
                var line = source.line(at: previous.upperBound)
                while line < keyLine, isBlank(line) { line += 1 }
                start = source.start(ofLine: line)
            } else if source.skipBlanks(source.start(ofLine: keyLine)) < key.start {
                start = key.start // After a dash.
            } else {
                var line = keyLine
                while line > 0, commentColumn(line - 1) == column { line -= 1 }
                start = source.start(ofLine: line)
            }
            entries.append(start..<end(of: max(key.end, value.end), value, column: column))
        }
        return entries
    }

    private func end(of contentEnd: Int, _ value: YAMLNode, column: Int) -> Int {
        var line = source.line(at: max(0, contentEnd - 1)) + 1
        // Blank lines after a block string only matter if it keeps them.
        if let last = value.lastScalar, !keepsBlankLines(last) {
            while line > 1, isBlank(line - 1) { line -= 1 }
        }
        var next = line
        while source.start(ofLine: next) < source.scalars.count {
            if let comment = commentColumn(next), comment > column { line = next + 1 } else if !isBlank(next) { break }
            next += 1
        }
        return source.start(ofLine: line)
    }

    private func keepsBlankLines(_ node: YAMLNode) -> Bool {
        guard node.end > node.start else { return true }
        // The header of a block string, such as `|+`, follows any anchor and tag.
        let header = source.scalars[node.start..<min(source.lineEnd(from: node.start), node.end)].prefix { $0 != "#" }
        return header.split(whereSeparator: YAMLSource.isBlank).last.map { ($0.first == "|" || $0.first == ">") && $0.contains("+") } ?? false
    }

    private func isBlank(_ line: Int) -> Bool {
        let start = source.start(ofLine: line)
        let content = source.skipBlanks(start)
        return start < source.scalars.count && (content == source.scalars.count || YAMLSource.isBreak(source.scalars[content]))
    }

    /// The column of a comment that has the line to itself.
    private func commentColumn(_ line: Int) -> Int? {
        let start = source.start(ofLine: line)
        let content = source.skipBlanks(start)
        return content < source.scalars.count && source.scalars[content] == "#" ? content - start : nil
    }
}

private extension YAMLNode {
    /// The scalar that ends this node's text.
    var lastScalar: YAMLNode? {
        switch content {
        case .scalar: self
        case .alias: nil
        case .sequence(let items): isFlow ? nil : items.last?.lastScalar
        case .mapping(let members): isFlow ? nil : members.last?.value.lastScalar
        }
    }

    func repeatedAnchor() -> String? {
        var seen: Set<String> = []
        func visit(_ node: YAMLNode) -> String? {
            if let anchor = node.anchor, !seen.insert(anchor).inserted { return anchor }
            switch node.content {
            case .scalar, .alias: return nil
            case .sequence(let items): return items.lazy.compactMap(visit).first
            case .mapping(let members): return members.lazy.compactMap { visit($0.key) ?? visit($0.value) }.first
            }
        }
        return visit(self)
    }
}
