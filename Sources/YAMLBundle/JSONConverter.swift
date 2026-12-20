import Foundation

/// Writes a YAML document as JSON, following aliases and `<<` merges. Refuses what JSON cannot hold.
struct JSONConverter {
    /// Aliases inside aliases can grow a small file enormously.
    static let maximumCopies = 1_000_000

    private indirect enum Value {
        case literal(String)
        case array([Value])
        case object([(key: String, value: Value)])
    }

    private let source: YAMLSource
    /// Nodes with an anchor, by where they start.
    private var anchors: [Int: YAMLNode] = [:]
    /// Aliases being followed, to notice one that contains itself.
    private var open: Set<Int> = []
    private var copies = 0

    static func convert(_ file: YAMLFile, indent: Int) throws -> String {
        guard let document = file.documents.first else {
            throw YAMLProblem(range: 0..<1, message: "The document is empty.")
        }
        if file.documents.count > 1 {
            let second = file.documents[1].start
            throw YAMLProblem(range: second..<second + 1, message: "JSON can't hold more than one document.")
        }
        var converter = JSONConverter(source: file.source)
        converter.collectAnchors(document)
        var output = ""
        write(try converter.value(document), margin: "\n", indent: String(repeating: " ", count: indent), into: &output)
        return output + "\n"
    }

    private init(source: YAMLSource) { self.source = source }

    private mutating func collectAnchors(_ node: YAMLNode) {
        if node.anchor != nil { anchors[node.start] = node }
        switch node.content {
        case .scalar, .alias: break
        case .sequence(let items): for item in items { collectAnchors(item) }
        case .mapping(let members): for member in members { collectAnchors(member.key); collectAnchors(member.value) }
        }
    }

    private func problem(_ node: YAMLNode, _ message: String) -> YAMLProblem {
        YAMLProblem(range: node.start..<max(node.end, node.start + 1), message: message)
    }

    private mutating func value(_ node: YAMLNode) throws -> Value {
        if !open.isEmpty {
            copies += 1
            if copies > Self.maximumCopies { throw problem(node, "The aliases in this file make the JSON too large.") }
        }
        switch node.content {
        case .scalar: return .literal(try scalar(node).json)
        case .alias(_, let target): return try following(target, node) { try $0.value($1) }
        case .sequence(let items):
            try checkTag(node, "seq")
            return .array(try items.map { try value($0) })
        case .mapping(let members):
            try checkTag(node, "map")
            return .object(try object(members))
        }
    }

    private mutating func following<Result>(_ start: Int, _ alias: YAMLNode, _ work: (inout JSONConverter, YAMLNode) throws -> Result) throws -> Result {
        guard let target = anchors[start] else { throw problem(alias, "This alias has no anchor.") }
        guard open.insert(start).inserted else { throw problem(alias, "This alias contains itself, which JSON can't hold.") }
        defer { open.remove(start) }
        return try work(&self, target)
    }

    private mutating func object(_ members: [(key: YAMLNode, value: YAMLNode)]) throws -> [(key: String, value: Value)] {
        var result: [(key: String, value: Value)] = []
        var seen: Set<[UInt8]> = []
        // An entry's own keys win over merged ones, wherever they are.
        for member in members where !member.key.isMerge {
            let key = try keyText(member.key)
            guard seen.insert(Array(key.utf8)).inserted else {
                throw problem(member.key, "In JSON this key would be the same as another one, \"\(key)\".")
            }
        }
        for member in members {
            if member.key.isMerge {
                for (key, value) in try merged(member.value) where seen.insert(Array(key.utf8)).inserted { result.append((key, value)) }
            } else {
                result.append((try keyText(member.key), try value(member.value)))
            }
        }
        return result
    }

    /// The entries a `<<` key brings in. With a list, earlier mappings win.
    private mutating func merged(_ node: YAMLNode) throws -> [(key: String, value: Value)] {
        switch node.content {
        case .alias(_, let target): return try following(target, node) { try $0.merged($1) }
        case .mapping(let members): return try object(members)
        case .sequence(let items): return try items.flatMap { try merged($0) }
        case .scalar: throw problem(node, "Only a mapping can be merged with <<.")
        }
    }

    private mutating func keyText(_ node: YAMLNode) throws -> String {
        switch node.content {
        case .scalar: return try scalar(node).text
        case .alias(_, let target): return try following(target, node) { try $0.keyText($1) }
        case .sequence, .mapping: throw problem(node, "JSON only allows text as a key.")
        }
    }

    private func checkTag(_ node: YAMLNode, _ allowed: String...) throws {
        guard let tag = node.tag, tag != "!", !allowed.contains(where: { tag == "tag:yaml.org,2002:" + $0 }) else { return }
        throw problem(node, "JSON can't hold the tag \(tag.replacingOccurrences(of: "tag:yaml.org,2002:", with: "!!")).")
    }

    /// `text` is the form used for keys.
    private func scalar(_ node: YAMLNode) throws -> (json: String, text: String) {
        guard case .scalar(let text, let isPlain) = node.content else { return ("null", "null") }
        try checkTag(node, "str", "int", "float", "bool", "null")
        let isText = node.tag.map { $0 == "!" || $0.hasSuffix(":str") } ?? !isPlain
        switch isText ? .string : YAMLScalar(plain: text) {
        case .string:
            if let tag = node.tag, !isText { throw problem(node, "This value doesn't fit its tag, !!\(tag.split(separator: ":").last ?? "").") }
            return (Self.quoted(text), text)
        case .null: return ("null", "null")
        case .bool(let value): return ("\(value)", "\(value)")
        case .number(let number): return (number, number)
        case .unsupportedNumber: throw problem(node, "JSON can't hold the number \(text).")
        }
    }

    // MARK: Writing

    private static func write(_ value: Value, margin: String, indent: String, into output: inout String) {
        let inner = margin + indent
        switch value {
        case .literal(let text): output += text
        case .array(let items):
            if items.isEmpty { output += "[]"; return }
            for (index, item) in items.enumerated() {
                output += (index == 0 ? "[" : ",") + inner
                write(item, margin: inner, indent: indent, into: &output)
            }
            output += margin + "]"
        case .object(let members):
            if members.isEmpty { output += "{}"; return }
            for (index, member) in members.enumerated() {
                output += (index == 0 ? "{" : ",") + inner + quoted(member.key) + ": "
                write(member.value, margin: inner, indent: indent, into: &output)
            }
            output += margin + "}"
        }
    }

    static func quoted(_ text: String) -> String {
        var output = "\""
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\"": output += "\\\""
            case "\\": output += "\\\\"
            case "\n": output += "\\n"
            case "\r": output += "\\r"
            case "\t": output += "\\t"
            case _ where scalar.value < 0x20: output += String(format: "\\u%04x", scalar.value)
            default: output.unicodeScalars.append(scalar)
            }
        }
        return output + "\""
    }
}
