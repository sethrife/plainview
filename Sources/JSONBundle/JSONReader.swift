import Foundation
import PlainviewKit

/// A JSON value that remembers the exact source text of strings and numbers.
indirect enum JSONValue {
    case literal(String)
    case string(JSONString)
    case array([JSONValue])
    case object([(key: JSONString, value: JSONValue)])
}

struct JSONString {
    /// Source text, including the quotes.
    let raw: String
    let range: NSRange
    /// The text it stands for. Nil when it holds half of a surrogate pair, which no Swift string can.
    let decoded: String?
}

/// Reads strict JSON. Throws a `Diagnostic` at the first error.
struct JSONReader {
    static let maximumDepth = 500

    private let units: [UInt16]
    private var position = 0
    private var depth = 0
    private(set) var warnings: [Diagnostic] = []

    init(_ text: String) { units = Array(text.utf16) }

    static func read(_ text: String) throws -> (value: JSONValue, warnings: [Diagnostic]) {
        var reader = JSONReader(text)
        let value = try reader.readDocument()
        return (value, reader.warnings)
    }

    private mutating func readDocument() throws -> JSONValue {
        skipSpace()
        guard position < units.count else { throw problem("The document is empty.") }
        let value = try readValue()
        skipSpace()
        if position < units.count { throw problem("Unexpected text after the end of the JSON.") }
        return value
    }

    private mutating func readValue() throws -> JSONValue {
        guard let unit = current else { throw problem("Expected a value.") }
        switch unit {
        case UInt16(ascii: "{"): return try nested { try $0.readObject() }
        case UInt16(ascii: "["): return try nested { try $0.readArray() }
        case UInt16(ascii: "\""): return .string(try readString())
        case UInt16(ascii: "-"), UInt16(ascii: "0")...UInt16(ascii: "9"): return .literal(try readNumber())
        default: return .literal(try readWord())
        }
    }

    private mutating func nested(_ read: (inout JSONReader) throws -> JSONValue) throws -> JSONValue {
        guard depth < Self.maximumDepth else { throw problem("Nested more than \(Self.maximumDepth) levels deep.") }
        depth += 1
        defer { depth -= 1 }
        return try read(&self)
    }

    private mutating func readObject() throws -> JSONValue {
        position += 1
        var members: [(key: JSONString, value: JSONValue)] = []
        var seen: Set<[UInt8]> = []
        skipSpace()
        if take("}") { return .object([]) }
        while true {
            guard current == UInt16(ascii: "\"") else {
                throw problem(current == UInt16(ascii: "}") ? "Remove the comma before this bracket." : "Expected a key in double quotes.")
            }
            let key = try readString()
            // Bytes, because Swift treats differently composed accents as equal and JSON does not.
            if !seen.insert(Array((key.decoded ?? key.raw).utf8)).inserted {
                warnings.append(Diagnostic(range: key.range, severity: .warning, message: "Duplicate key \(key.raw)."))
            }
            skipSpace()
            guard take(":") else { throw problem("Expected a colon after the key.") }
            skipSpace()
            members.append((key, try readValue()))
            skipSpace()
            if take("}") { return .object(members) }
            guard take(",") else { throw problem("Expected a comma or a closing }.") }
            skipSpace()
        }
    }

    private mutating func readArray() throws -> JSONValue {
        position += 1
        var items: [JSONValue] = []
        skipSpace()
        if take("]") { return .array([]) }
        while true {
            if current == UInt16(ascii: "]") { throw problem("Remove the comma before this bracket.") }
            items.append(try readValue())
            skipSpace()
            if take("]") { return .array(items) }
            guard take(",") else { throw problem("Expected a comma or a closing ].") }
            skipSpace()
        }
    }

    private mutating func readString() throws -> JSONString {
        let start = position
        position += 1
        var decoded: [UInt16] = []
        while let unit = current {
            switch unit {
            case UInt16(ascii: "\""):
                position += 1
                return JSONString(raw: text(from: start), range: NSRange(location: start, length: position - start),
                                  decoded: String(validating: decoded, as: UTF16.self))
            case UInt16(ascii: "\\"): decoded.append(try readEscape())
            case 0..<0x20:
                throw unit == 0x0A || unit == 0x0D
                    ? Diagnostic(range: NSRange(location: start, length: position - start), message: "This string has no closing quote.")
                    : problem("Control characters in strings must be escaped.")
            default:
                decoded.append(unit)
                position += 1
            }
        }
        throw Diagnostic(range: NSRange(location: start, length: position - start), message: "This string has no closing quote.")
    }

    private mutating func readEscape() throws -> UInt16 {
        let simple: [UInt16: UInt16] = [
            UInt16(ascii: "\""): 0x22, UInt16(ascii: "\\"): 0x5C, UInt16(ascii: "/"): 0x2F, UInt16(ascii: "b"): 0x08,
            UInt16(ascii: "f"): 0x0C, UInt16(ascii: "n"): 0x0A, UInt16(ascii: "r"): 0x0D, UInt16(ascii: "t"): 0x09,
        ]
        guard position + 1 < units.count else { throw problem("Unfinished escape.") }
        let unit = units[position + 1]
        if let value = simple[unit] {
            position += 2
            return value
        }
        guard unit == UInt16(ascii: "u"), position + 6 <= units.count,
              units[(position + 2)..<(position + 6)].allSatisfy({ Self.isHexDigit($0) }),
              let value = UInt16(String(decoding: units[(position + 2)..<(position + 6)], as: UTF16.self), radix: 16) else {
            throw Diagnostic(range: NSRange(location: position, length: 2), message: "This escape isn't valid in JSON.")
        }
        position += 6
        return value
    }

    private static func isHexDigit(_ unit: UInt16) -> Bool {
        (0x30...0x39).contains(unit) || (0x41...0x46).contains(unit) || (0x61...0x66).contains(unit)
    }

    private mutating func readNumber() throws -> String {
        let start = position
        _ = take("-")
        if !take("0") { try readDigits() }
        if take(".") { try readDigits() }
        if take("e") || take("E") {
            if !take("+") { _ = take("-") }
            try readDigits()
        }
        if let unit = current, Self.isWordUnit(unit) {
            throw Diagnostic(range: NSRange(location: start, length: position - start + 1), message: "This number isn't valid in JSON.")
        }
        return text(from: start)
    }

    private mutating func readDigits() throws {
        let start = position
        while let unit = current, (0x30...0x39).contains(unit) { position += 1 }
        if position == start { throw problem("Expected a digit.") }
    }

    private mutating func readWord() throws -> String {
        let start = position
        while let unit = current, Self.isWordUnit(unit) { position += 1 }
        let word = text(from: start)
        if ["true", "false", "null"].contains(word) { return word }
        if word.isEmpty {
            let isComment = current == UInt16(ascii: "/") || current == UInt16(ascii: "#")
            throw problem(isComment ? "JSON doesn't allow comments." : "Expected a value.")
        }
        throw Diagnostic(range: NSRange(location: start, length: position - start), message: "Text values need double quotes.")
    }

    private static func isWordUnit(_ unit: UInt16) -> Bool {
        (0x30...0x39).contains(unit) || (0x41...0x5A).contains(unit) || (0x61...0x7A).contains(unit) || unit == 0x5F
    }

    // MARK: Helpers

    private var current: UInt16? { position < units.count ? units[position] : nil }

    private mutating func skipSpace() {
        while let unit = current, unit == 0x20 || unit == 0x09 || unit == 0x0A || unit == 0x0D { position += 1 }
    }

    private mutating func take(_ character: Unicode.Scalar) -> Bool {
        guard current == UInt16(ascii: character) else { return false }
        position += 1
        return true
    }

    private func text(from start: Int) -> String { String(decoding: units[start..<position], as: UTF16.self) }

    private func problem(_ message: String) -> Diagnostic {
        // Point at the last character when the text ends too early.
        let location = min(position, max(0, units.count - 1))
        return Diagnostic(range: NSRange(location: location, length: units.isEmpty ? 0 : 1), message: message)
    }
}

extension UInt16 {
    init(ascii scalar: Unicode.Scalar) { self = UInt16(UInt8(ascii: scalar)) }
}
