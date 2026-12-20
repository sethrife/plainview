/// What unquoted text stands for, following YAML 1.2. So `yes`, `no` and dates are text.
enum YAMLScalar: Equatable {
    case string, null, bool(Bool)
    /// Written the way JSON writes it.
    case number(String)
    /// `.inf`, `.nan` or a number too long to convert.
    case unsupportedNumber

    init(plain text: String) {
        switch text {
        case "", "~", "null", "Null", "NULL": self = .null
        case "true", "True", "TRUE": self = .bool(true)
        case "false", "False", "FALSE": self = .bool(false)
        default: self = Self.parseNumber(text) ?? .string
        }
    }

    private static func parseNumber(_ text: String) -> YAMLScalar? {
        if [".inf", ".Inf", ".INF", "+.inf", "+.Inf", "+.INF", "-.inf", "-.Inf", "-.INF", ".nan", ".NaN", ".NAN"].contains(text) {
            return .unsupportedNumber
        }
        for (prefix, radix) in [("0x", 16), ("0o", 8)] where text.hasPrefix(prefix) {
            let digits = text.dropFirst(2)
            guard !digits.isEmpty, digits.utf8.allSatisfy({ isDigit($0, radix: radix) }) else { return nil }
            return UInt64(digits, radix: radix).map { .number(String($0)) } ?? .unsupportedNumber
        }

        var rest = text.utf8[...]
        func take(_ characters: String) -> Bool {
            guard let next = rest.first, characters.utf8.contains(next) else { return false }
            rest.removeFirst()
            return true
        }
        func digits() -> String {
            let found = rest.prefix { isDigit($0, radix: 10) }
            rest = rest.dropFirst(found.count)
            return String(decoding: found, as: UTF8.self)
        }
        let isNegative = rest.first == UInt8(ascii: "-")
        _ = take("+-")
        let whole = digits()
        let significant = whole.drop { $0 == "0" }
        var result = (isNegative ? "-" : "") + (significant.isEmpty ? "0" : significant)
        if take(".") {
            let fraction = digits()
            if whole.isEmpty, fraction.isEmpty { return nil }
            result += "." + (fraction.isEmpty ? "0" : fraction)
        } else if whole.isEmpty { return nil }
        if take("eE") {
            let sign = rest.first == UInt8(ascii: "-") ? "-" : ""
            _ = take("+-")
            let exponent = digits()
            if exponent.isEmpty { return nil }
            result += "e" + sign + exponent
        }
        return rest.isEmpty ? .number(result) : nil
    }

    private static func isDigit(_ byte: UInt8, radix: Int) -> Bool {
        Character(Unicode.Scalar(byte)).hexDigitValue.map { $0 < radix } ?? false
    }
}
