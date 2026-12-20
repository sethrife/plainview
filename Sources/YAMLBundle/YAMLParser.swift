import CYaml
import Foundation

struct YAMLToken {
    enum Kind {
        case other, documentMark, sequenceStart, mappingStart, blockEnd, flowOpen, flowClose, entry, key, value
        /// An alias, anchor or tag.
        case property
        case text, blockText, end
    }
    let kind: Kind
    let start: Int
    let end: Int
}

/// A parsed value, with its place in the text. Aliases are kept, not followed.
struct YAMLNode {
    enum Content {
        case scalar(String, isPlain: Bool)
        /// `target` is where the node with the anchor starts, because a name can be used again.
        case alias(String, target: Int)
        case sequence([YAMLNode])
        case mapping([(key: YAMLNode, value: YAMLNode)])
    }
    var content: Content
    var tag: String?
    var anchor: String?
    /// Starts at the anchor or tag, if there is one.
    let start: Int
    /// The end of the last value inside. A block string includes the blank lines after it.
    var end: Int
    var isFlow = false
}

/// Wraps libyaml, which needs a fixed address.
private final class LibYAML {
    let parser = UnsafeMutablePointer<yaml_parser_t>.allocate(capacity: 1)
    private let input: UnsafeMutableBufferPointer<UInt8>

    init(_ source: YAMLSource) {
        let bytes = Array(String(source.scalars).utf8)
        input = .allocate(capacity: max(1, bytes.count))
        _ = input.initialize(from: bytes)
        yaml_parser_initialize(parser)
        yaml_parser_set_encoding(parser, YAML_UTF8_ENCODING)
        yaml_parser_set_input_string(parser, input.baseAddress, bytes.count)
    }

    deinit {
        yaml_parser_delete(parser)
        parser.deallocate()
        input.deallocate()
    }
}

private func string(_ pointer: UnsafePointer<UInt8>?) -> String? { pointer.map { String(cString: $0) } }

/// A YAML file: its text, values, comments and tokens.
struct YAMLFile {
    static let maximumDepth = 500

    let source: YAMLSource
    private(set) var documents: [YAMLNode] = []
    private(set) var duplicateKeys: [YAMLProblem] = []

    /// Throws a `YAMLProblem` at the first error. Duplicate keys do not throw.
    init(reading text: String) throws {
        source = YAMLSource(text)
        let yaml = LibYAML(source)
        var anchors: [String: Int] = [:]
        while true {
            let event = try next(yaml)
            switch event.type {
            case YAML_STREAM_END_EVENT: return
            case YAML_DOCUMENT_START_EVENT:
                anchors = [:]
                documents.append(try node(from: next(yaml), yaml, depth: 0, anchors: &anchors))
            default: break
            }
        }
    }

    // MARK: Values

    /// What the tree needs from a libyaml event, copied so the event can be freed at once.
    private struct Event {
        let type: yaml_event_type_t
        let start: Int
        let end: Int
        var text = ""
        var anchor: String?
        var tag: String?
        var isPlain = false
        var isFlow = false
    }

    private func next(_ yaml: LibYAML) throws -> Event {
        var raw = yaml_event_t()
        guard yaml_parser_parse(yaml.parser, &raw) == 1 else { throw problem(yaml.parser.pointee) }
        defer { yaml_event_delete(&raw) }
        var event = Event(type: raw.type, start: Int(raw.start_mark.index), end: Int(raw.end_mark.index))
        switch raw.type {
        case YAML_SCALAR_EVENT:
            let scalar = raw.data.scalar
            event.text = String(decoding: UnsafeBufferPointer(start: scalar.value, count: Int(scalar.length)), as: UTF8.self)
            event.isPlain = scalar.style == YAML_PLAIN_SCALAR_STYLE
            (event.anchor, event.tag) = (string(scalar.anchor), string(scalar.tag))
        case YAML_ALIAS_EVENT: event.anchor = string(raw.data.alias.anchor)
        case YAML_SEQUENCE_START_EVENT:
            let sequence = raw.data.sequence_start
            (event.anchor, event.tag) = (string(sequence.anchor), string(sequence.tag))
            event.isFlow = sequence.style == YAML_FLOW_SEQUENCE_STYLE
        case YAML_MAPPING_START_EVENT:
            let mapping = raw.data.mapping_start
            (event.anchor, event.tag) = (string(mapping.anchor), string(mapping.tag))
            event.isFlow = mapping.style == YAML_FLOW_MAPPING_STYLE
        default: break
        }
        return event
    }

    private mutating func node(from event: Event, _ yaml: LibYAML, depth: Int, anchors: inout [String: Int]) throws -> YAMLNode {
        guard depth < Self.maximumDepth else {
            throw YAMLProblem(range: event.start..<event.start + 1, message: "Nested more than \(Self.maximumDepth) levels deep.")
        }
        var node = YAMLNode(content: .sequence([]), tag: event.tag, anchor: event.anchor,
                            start: event.start, end: event.end, isFlow: event.isFlow)
        if event.type == YAML_ALIAS_EVENT {
            let name = event.anchor ?? ""
            guard let target = anchors[name] else {
                throw YAMLProblem(range: event.start..<event.end, message: "No anchor named \(name) comes before this alias.",
                                  kind: .unknownAlias(name))
            }
            node.content = .alias(name, target: target)
            node.anchor = nil
            return node
        }
        if let anchor = event.anchor { anchors[anchor] = event.start }

        switch event.type {
        case YAML_SEQUENCE_START_EVENT:
            var items: [YAMLNode] = []
            while true {
                let event = try next(yaml)
                if event.type == YAML_SEQUENCE_END_EVENT {
                    node.end = node.isFlow ? event.end : items.last?.end ?? node.end
                    break
                }
                items.append(try self.node(from: event, yaml, depth: depth + 1, anchors: &anchors))
            }
            node.content = .sequence(items)
        case YAML_MAPPING_START_EVENT:
            var members: [(key: YAMLNode, value: YAMLNode)] = []
            var seen: Set<[UInt8]> = []
            while true {
                let event = try next(yaml)
                if event.type == YAML_MAPPING_END_EVENT {
                    node.end = node.isFlow ? event.end : members.last.map { max($0.key.end, $0.value.end) } ?? node.end
                    break
                }
                let key = try self.node(from: event, yaml, depth: depth + 1, anchors: &anchors)
                let value = try self.node(from: next(yaml), yaml, depth: depth + 1, anchors: &anchors)
                if !key.isMerge, !seen.insert(Array(key.signature(forKey: true).utf8)).inserted {
                    let name = source.string(key.start..<key.end)
                    duplicateKeys.append(YAMLProblem(range: key.start..<key.end, message: "Duplicate key \(name)."))
                }
                members.append((key, value))
            }
            node.content = .mapping(members)
        default:
            node.content = .scalar(event.text, isPlain: event.isPlain)
        }
        return node
    }

    // MARK: Tokens and comments

    func tokens() throws -> [YAMLToken] {
        let yaml = LibYAML(source)
        var tokens: [YAMLToken] = []
        while true {
            var raw = yaml_token_t()
            guard yaml_parser_scan(yaml.parser, &raw) == 1 else { throw problem(yaml.parser.pointee) }
            defer { yaml_token_delete(&raw) }
            let kind: YAMLToken.Kind = switch raw.type {
            case YAML_VERSION_DIRECTIVE_TOKEN, YAML_TAG_DIRECTIVE_TOKEN, YAML_DOCUMENT_START_TOKEN, YAML_DOCUMENT_END_TOKEN: .documentMark
            case YAML_BLOCK_SEQUENCE_START_TOKEN: .sequenceStart
            case YAML_BLOCK_MAPPING_START_TOKEN: .mappingStart
            case YAML_BLOCK_END_TOKEN: .blockEnd
            case YAML_FLOW_SEQUENCE_START_TOKEN, YAML_FLOW_MAPPING_START_TOKEN: .flowOpen
            case YAML_FLOW_SEQUENCE_END_TOKEN, YAML_FLOW_MAPPING_END_TOKEN: .flowClose
            case YAML_BLOCK_ENTRY_TOKEN: .entry
            case YAML_KEY_TOKEN: .key
            case YAML_VALUE_TOKEN: .value
            case YAML_ALIAS_TOKEN, YAML_ANCHOR_TOKEN, YAML_TAG_TOKEN: .property
            case YAML_SCALAR_TOKEN:
                [YAML_LITERAL_SCALAR_STYLE, YAML_FOLDED_SCALAR_STYLE].contains(raw.data.scalar.style) ? .blockText : .text
            case YAML_STREAM_END_TOKEN: .end
            default: .other
            }
            tokens.append(YAMLToken(kind: kind, start: Int(raw.start_mark.index), end: Int(raw.end_mark.index)))
            if kind == .end { return tokens }
        }
    }

    /// Every comment without trailing spaces, in order. libyaml skips comments, so they are what lies between tokens.
    func comments(_ tokens: [YAMLToken]) -> [Range<Int>] {
        var found: [Range<Int>] = []
        func add(at start: Int) -> Int {
            let lineEnd = source.lineEnd(from: start)
            var end = lineEnd
            while YAMLSource.isBlank(source.scalars[end - 1]) { end -= 1 }
            found.append(start..<end)
            return lineEnd
        }
        var position = 0
        for token in tokens {
            while position < token.start {
                position = source.scalars[position] == "#" ? add(at: position) : position + 1
            }
            if token.kind == .blockText {
                let header = token.start..<source.lineEnd(from: token.start)
                if let start = source.scalars[header].firstIndex(of: "#") { _ = add(at: start) }
            }
            position = max(position, token.end)
        }
        return found
    }

    // MARK: Errors

    private func problem(_ parser: yaml_parser_t) -> YAMLProblem {
        let problem = parser.problem.map { String(cString: $0) } ?? "This isn't valid YAML"
        let context = parser.context.map { String(cString: $0) } ?? ""
        let start = Int(parser.problem_mark.index)
        let contextStart = Int(parser.context_mark.index)
        func at(_ offset: Int, _ message: String) -> YAMLProblem { YAMLProblem(range: offset..<offset + 1, message: message) }

        if parser.error == YAML_READER_ERROR {
            // The reader counts bytes.
            var bytes = 0
            let offset = source.scalars.firstIndex { scalar in
                defer { bytes += UTF8.width(scalar) }
                return bytes >= Int(parser.problem_offset)
            }
            return at(offset ?? source.scalars.count, "YAML doesn't allow this control character.")
        }
        let character = start < source.scalars.count ? source.scalars[start] : nil
        switch problem {
        case "found character that cannot start any token":
            return at(start, character == "\t" ? "YAML doesn't allow tabs for indentation."
                : "Text can't start with \(character.map(String.init) ?? "this"). Put it in quotes.")
        case "mapping values are not allowed in this context":
            return at(start, "A colon isn't allowed here. Check the indentation, or put the text in quotes.")
        case "block sequence entries are not allowed in this context":
            return at(start, "A list item isn't allowed here. Check the indentation.")
        case "did not find expected key": return at(start, "Expected a key here. Check the indentation.")
        case "did not find expected '-' indicator": return at(start, "Expected a list item here. Check the indentation.")
        case "did not find expected <document start>": return at(start, "Expected the document to end here. Check the indentation.")
        case "could not find expected ':'": return at(contextStart, "Expected a colon after this key.")
        case "did not find expected ',' or ']'": return at(start, "Expected a comma or a closing ].")
        case "did not find expected ',' or '}'": return at(start, "Expected a comma or a closing }.")
        case "found unexpected end of stream" where context.contains("quoted"):
            return at(contextStart, "This string has no closing quote.")
        case "found unknown escape character": return at(start, "This escape isn't valid in YAML.")
        case "found undefined tag handle": return at(start, "This tag's prefix isn't defined.")
        default:
            return at(start, problem.prefix(1).uppercased() + problem.dropFirst() + ".")
        }
    }
}

extension YAMLNode {
    /// `<<`, which copies another mapping's entries. It may appear more than once.
    var isMerge: Bool {
        if case .scalar("<<", isPlain: true) = content, tag == nil { true } else { false }
    }

    /// Text that is equal exactly when two nodes mean the same. With `sortsKeys`, the order of keys does not matter.
    /// For keys, anchors do not matter either.
    func signature(sortsKeys: Bool = false, forKey: Bool = false) -> String {
        var output = ""
        write(into: &output, sortsKeys: sortsKeys, forKey: forKey)
        return output
    }

    private func write(into output: inout String, sortsKeys: Bool, forKey: Bool) {
        func add(_ kind: String, _ text: String) { output += "\(kind)\(text.utf8.count):\(text)" }
        if let anchor, !forKey { add("&", anchor) }
        if let tag { add("!", tag) }
        switch content {
        case .scalar(let text, let isPlain):
            // Plain 1 and quoted "1" differ, but plain a and quoted "a" are the same key.
            let isString = !isPlain || (forKey && YAMLScalar(plain: text) == .string)
            add(isString ? "s" : "p", text)
        case .alias(let name, _): add("*", name)
        case .sequence(let items):
            output += "["
            for item in items { item.write(into: &output, sortsKeys: sortsKeys, forKey: forKey) }
            output += "]"
        case .mapping(let members):
            output += "{"
            if sortsKeys || forKey {
                let parts = members.map { member in
                    let key = member.key.signature(sortsKeys: true, forKey: forKey)
                    return Array((key + "=" + member.value.signature(sortsKeys: true, forKey: forKey)).utf8)
                }
                for part in parts.sorted(by: { $0.lexicographicallyPrecedes($1) }) { output += String(decoding: part, as: UTF8.self) }
            } else {
                for member in members {
                    member.key.write(into: &output, sortsKeys: false, forKey: false)
                    member.value.write(into: &output, sortsKeys: false, forKey: false)
                }
            }
            output += "}"
        }
    }
}
