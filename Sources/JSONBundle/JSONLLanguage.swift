import Foundation
import PlainviewKit

/// JSON Lines: one JSON value per line.
public struct JSONLLanguage: LanguageBundle {
    public let info = BundleInfo(id: "jsonl", name: "JSONL", fileExtensions: ["jsonl", "ndjson"])
    public let grammar: Grammar? = JSONLanguage().grammar
    public let formatter: (any TextFormatter)? = JSONLFormatter()
    public let validator: (any TextValidator)? = JSONLValidator()
    public let recordExpander: (any RecordExpander)? = JSONRecordExpander()

    public init() {}

    public let commands = [
        BundleCommand(id: "jsonl.sortKeys", title: "Sort Keys") { text, _ in
            .replace(try JSONLines.rewrite(text) { JSONWriter.minified(JSONWriter.sorted($0)) })
        },
    ]
}

struct JSONLFormatter: TextFormatter {
    func format(_ text: String, options: FormatOptions) throws -> String {
        try JSONLines.rewrite(text) { JSONWriter.minified($0) }
    }
}

struct JSONLValidator: TextValidator {
    func validate(_ text: String) -> [Diagnostic] {
        (try? withLargeStack { JSONLines.problems(in: text) }) ?? []
    }
}

/// Turns one JSONL line into indented JSON and back.
struct JSONRecordExpander: RecordExpander {
    func expand(_ line: String, options: FormatOptions) throws -> String {
        try withLargeStack { JSONWriter.pretty(try JSONReader.read(line).value, indent: options.tabWidth) }
    }

    func collapse(_ text: String) throws -> String {
        try withLargeStack { JSONWriter.minified(try JSONReader.read(text).value) }
    }

    func validate(_ text: String) -> [Diagnostic] { JSONValidator().validate(text) }
}

/// Splits JSONL text into lines and checks or rewrites them one at a time.
enum JSONLines {
    struct Line {
        let text: String
        /// UTF-16 offset of the first character.
        let location: Int
        var isBlank: Bool { text.allSatisfy(\.isWhitespace) }
    }

    /// Every line, including an empty one after a final line break. Accepts `\n`, `\r\n` and `\r`.
    static func split(_ text: String) -> [Line] {
        let units = Array(text.utf16)
        var lines: [Line] = []
        var start = 0
        var index = 0
        while index < units.count {
            let unit = units[index]
            guard unit == 0x0A || unit == 0x0D else {
                index += 1
                continue
            }
            lines.append(Line(text: String(decoding: units[start..<index], as: UTF16.self), location: start))
            index += unit == 0x0D && index + 1 < units.count && units[index + 1] == 0x0A ? 2 : 1
            start = index
        }
        lines.append(Line(text: String(decoding: units[start...], as: UTF16.self), location: start))
        return lines
    }

    /// Errors and warnings on every line. Call on a large stack.
    static func problems(in text: String) -> [Diagnostic] {
        let lines = split(text)
        let lastRecord = lines.lastIndex { !$0.isBlank }
        var found: [Diagnostic] = []
        for (number, line) in lines.enumerated() {
            if line.isBlank {
                if let lastRecord, number < lastRecord {
                    found.append(Diagnostic(
                        range: NSRange(location: line.location, length: max(1, line.text.utf16.count)),
                        severity: .warning, message: "Line \(number + 1): JSONL doesn't allow blank lines."))
                }
                continue
            }
            do {
                found += try JSONReader.read(line.text).warnings.map { $0.on(line, number: number) }
            } catch let problem as Diagnostic {
                found.append(problem.on(line, number: number))
            } catch {}
        }
        return found
    }

    /// Writes every record with `write`, one per line, without blank lines. Throws the first problem.
    static func rewrite(_ text: String, _ write: @escaping @Sendable (JSONValue) -> String) throws -> String {
        try withLargeStack {
            var output: [String] = []
            for (number, line) in split(text).enumerated() where !line.isBlank {
                do {
                    output.append(write(try JSONReader.read(line.text).value))
                } catch let problem as Diagnostic {
                    throw problem.on(line, number: number)
                }
            }
            let ending = text.last?.isNewline == true && !output.isEmpty ? "\n" : ""
            return output.joined(separator: "\n") + ending
        }
    }
}

private extension Diagnostic {
    /// Moves a problem found in one line to its place in the file, and names the line.
    func on(_ line: JSONLines.Line, number: Int) -> Diagnostic {
        Diagnostic(range: NSRange(location: range.location + line.location, length: range.length),
                   severity: severity, message: "Line \(number + 1): \(message)")
    }
}
