import Foundation

/// How a text file is stored on disk, so it can be written back the same way.
public struct TextFormat: Sendable, Equatable {
    public enum LineEnding: String, Sendable { case lf = "LF", crlf = "CRLF", cr = "CR", mixed = "Mixed" }

    public var encoding: String.Encoding
    public var byteOrderMark: [UInt8]
    public var lineEnding: LineEnding

    public static let standard = TextFormat(encoding: .utf8, byteOrderMark: [], lineEnding: .lf)

    public var encodingName: String {
        switch encoding {
        case .utf8: byteOrderMark.isEmpty ? "UTF-8" : "UTF-8 with BOM"
        case .utf16LittleEndian: "UTF-16 LE"
        case .utf16BigEndian: "UTF-16 BE"
        default: "Windows Latin 1"
        }
    }
}

/// Converts between file bytes and editor text.
public enum TextFile {
    public enum Failure: LocalizedError, Equatable {
        case notText
        case cannotEncode(String)

        public var errorDescription: String? {
            switch self {
            case .notText: "This file isn't readable text."
            case .cannotEncode(let name): "The text contains characters that \(name) can't store."
            }
        }
    }

    /// Text with one consistent line ending comes back with `\n`. Mixed endings are left alone.
    /// Refuses any file that could not be written back byte for byte.
    public static func decode(_ data: Data) throws -> (text: String, format: TextFormat) {
        var format = TextFormat.standard
        let marks: [([UInt8], String.Encoding)] = [
            ([0xEF, 0xBB, 0xBF], .utf8), ([0xFF, 0xFE], .utf16LittleEndian), ([0xFE, 0xFF], .utf16BigEndian),
        ]
        if let (mark, encoding) = marks.first(where: { data.starts(with: $0.0) }) {
            format.byteOrderMark = mark
            format.encoding = encoding
        }
        let body = data.dropFirst(format.byteOrderMark.count)

        var raw = String(data: body, encoding: format.encoding)
        if raw == nil, format.byteOrderMark.isEmpty {
            format.encoding = .windowsCP1252
            raw = String(data: body, encoding: .windowsCP1252)
        }
        guard let raw, !raw.unicodeScalars.contains(where: isBinary) else { throw Failure.notText }

        format.lineEnding = lineEnding(of: raw)
        let text = switch format.lineEnding {
        case .crlf: raw.replacingOccurrences(of: "\r\n", with: "\n", options: .literal)
        case .cr: raw.replacingOccurrences(of: "\r", with: "\n", options: .literal)
        case .lf, .mixed: raw
        }
        guard try encode(text, as: format) == data else { throw Failure.notText }
        return (text, format)
    }

    public static func encode(_ text: String, as format: TextFormat) throws -> Data {
        let stored = switch format.lineEnding {
        case .crlf: text.replacingOccurrences(of: "\n", with: "\r\n", options: .literal)
        case .cr: text.replacingOccurrences(of: "\n", with: "\r", options: .literal)
        case .lf, .mixed: text
        }
        guard let body = stored.data(using: format.encoding, allowLossyConversion: false) else {
            throw Failure.cannotEncode(format.encodingName)
        }
        return Data(format.byteOrderMark) + body
    }

    /// Control characters that do not appear in text files. Tab, line breaks, form feed and escape are allowed.
    private static func isBinary(_ scalar: Unicode.Scalar) -> Bool {
        scalar.value < 0x20 && ![0x09, 0x0A, 0x0B, 0x0C, 0x0D, 0x1B].contains(scalar.value)
    }

    private static func lineEnding(of text: String) -> TextFormat.LineEnding {
        var lf = 0, crlf = 0, cr = 0
        var previousWasCR = false
        for unit in text.utf16 {
            if unit == 0x0A {
                if previousWasCR { crlf += 1; cr -= 1 } else { lf += 1 }
            } else if unit == 0x0D { cr += 1 }
            previousWasCR = unit == 0x0D
        }
        switch (lf > 0, crlf > 0, cr > 0) {
        case (_, false, false): return .lf
        case (false, true, false): return .crlf
        case (false, false, true): return .cr
        default: return .mixed
        }
    }
}
