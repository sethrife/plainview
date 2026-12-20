import Foundation
import PlainviewKit

/// Writes JSON values as block-style YAML.
enum YAMLWriter {
    static func write(_ value: JSONValue) throws -> String {
        var output = ""
        try write(value, margin: "", startsLine: true, into: &output)
        return output
    }

    /// `startsLine` is true when the output is already at the right column for a block's first entry.
    private static func write(_ value: JSONValue, margin: String, startsLine: Bool, into output: inout String) throws {
        switch value {
        case .literal(let text): output += text + "\n"
        case .string(let string): output += try scalar(string) + "\n"
        case .array(let items):
            if items.isEmpty { output += "[]\n"; return }
            for (index, item) in items.enumerated() {
                output += index == 0 && startsLine ? "- " : margin + "- "
                try write(item, margin: margin + "  ", startsLine: true, into: &output)
            }
        case .object(let members):
            if members.isEmpty { output += "{}\n"; return }
            var seen: Set<[UInt8]> = []
            for (index, member) in members.enumerated() {
                guard seen.insert(Array((member.key.decoded ?? member.key.raw).utf8)).inserted else {
                    throw Diagnostic(range: member.key.range, message: "YAML doesn't allow the duplicate key \(member.key.raw).")
                }
                output += (index == 0 && startsLine ? "" : margin) + (try scalar(member.key)) + ":"
                if isBlock(member.value) {
                    output += "\n"
                    try write(member.value, margin: margin + "  ", startsLine: false, into: &output)
                } else {
                    output += " "
                    try write(member.value, margin: margin, startsLine: true, into: &output)
                }
            }
        }
    }

    private static func isBlock(_ value: JSONValue) -> Bool {
        switch value {
        case .literal, .string: false
        case .array(let items): !items.isEmpty
        case .object(let members): !members.isEmpty
        }
    }

    /// Words YAML readers may take for something other than text.
    private static let reserved: Set<String> = ["true", "false", "null", "yes", "no", "on", "off", "y", "n"]

    private static func scalar(_ string: JSONString) throws -> String {
        guard let text = string.decoded else {
            throw Diagnostic(range: string.range, message: "This string contains half a character, which YAML can't store.")
        }
        return isPlain(text) ? text : quoted(text)
    }

    /// Deliberately strict: anything unusual is quoted.
    private static func isPlain(_ text: String) -> Bool {
        guard let first = text.utf8.first, isLetter(first), text.utf8.last != UInt8(ascii: " "), text.utf8.count <= 120,
              !reserved.contains(text.lowercased()) else { return false }
        return text.utf8.allSatisfy { isLetter($0) || (0x30...0x39).contains($0) || " _-./".utf8.contains($0) }
    }

    private static func isLetter(_ byte: UInt8) -> Bool { (0x41...0x5A).contains(byte) || (0x61...0x7A).contains(byte) }

    private static func quoted(_ text: String) -> String {
        var output = "\""
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\"": output += "\\\""
            case "\\": output += "\\\\"
            case "\n": output += "\\n"
            case "\r": output += "\\r"
            case "\t": output += "\\t"
            case _ where scalar.value < 0x20 || (0x7F...0xA0).contains(scalar.value)
                || [0x2028, 0x2029, 0xFEFF, 0xFFFE, 0xFFFF].contains(scalar.value):
                output += "\\u" + String(format: "%04x", scalar.value)
            default: output.unicodeScalars.append(scalar)
            }
        }
        return output + "\""
    }
}
