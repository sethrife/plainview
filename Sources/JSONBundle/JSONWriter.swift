import Foundation

/// Writes JSON values, copying strings and numbers exactly as they were.
enum JSONWriter {
    static func pretty(_ value: JSONValue, indent: Int) -> String {
        var output = ""
        write(value, indent: String(repeating: " ", count: indent), margin: "\n", into: &output)
        return output
    }

    static func minified(_ value: JSONValue) -> String {
        var output = ""
        write(value, indent: nil, margin: "", into: &output)
        return output
    }

    /// Sorts every object by key. Duplicate keys keep their order, because the last one usually wins.
    static func sorted(_ value: JSONValue) -> JSONValue {
        switch value {
        case .literal, .string: value
        case .array(let items): .array(items.map(sorted))
        case .object(let members):
            .object(members.enumerated().sorted { left, right in
                let a = Array((left.element.key.decoded ?? left.element.key.raw).unicodeScalars.map(\.value))
                let b = Array((right.element.key.decoded ?? right.element.key.raw).unicodeScalars.map(\.value))
                return a == b ? left.offset < right.offset : a.lexicographicallyPrecedes(b)
            }.map { ($0.element.key, sorted($0.element.value)) })
        }
    }

    /// `indent` is nil for minified output.
    private static func write(_ value: JSONValue, indent: String?, margin: String, into output: inout String) {
        let inner = indent.map { margin + $0 } ?? ""
        switch value {
        case .literal(let text): output += text
        case .string(let string): output += string.raw
        case .array(let items):
            if items.isEmpty { output += "[]"; return }
            output += "["
            for (index, item) in items.enumerated() {
                if index > 0 { output += "," }
                output += inner
                write(item, indent: indent, margin: inner, into: &output)
            }
            output += margin + "]"
        case .object(let members):
            if members.isEmpty { output += "{}"; return }
            output += "{"
            for (index, member) in members.enumerated() {
                if index > 0 { output += "," }
                output += inner + member.key.raw + (indent == nil ? ":" : ": ")
                write(member.value, indent: indent, margin: inner, into: &output)
            }
            output += margin + "}"
        }
    }
}
