import Foundation
import PlainviewKit

/// JSON Lines: one JSON value per line.
public struct JSONLLanguage: LanguageBundle {
    public let info = BundleInfo(id: "jsonl", name: "JSONL", fileExtensions: ["jsonl", "ndjson"])
    public let grammar: Grammar? = JSONLanguage.sharedGrammar
    public let formatter: (any TextFormatter)? = JSONLFormatter()
    public let validator: (any TextValidator)? = JSONLValidator()
    public let recordExpander: (any RecordExpander)? = JSONRecordExpander()

    public init() {}

    public let commands = [
        BundleCommand(id: "jsonl.sortKeys", title: "Sort Keys",
                      lineChange: { line in
                          try withLargeStack { JSONWriter.minified(JSONWriter.sorted(try JSONReader.read(line).value)) }
                      }) { text, _ in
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

/// Expands one JSON value, the record of a JSONL line, into indented JSON and collapses it back.
struct JSONRecordExpander: RecordExpander {
    static let blankLineMessage = "JSONL doesn't allow blank lines."

    var blankLineWarning: String? { Self.blankLineMessage }

    func expand(_ line: String, options: FormatOptions) throws -> String {
        try withLargeStack { JSONWriter.pretty(try JSONReader.read(line).value, indent: options.tabWidth) }
    }

    func collapse(_ text: String) throws -> String {
        try withLargeStack { JSONWriter.minified(try JSONReader.read(text).value) }
    }

    func validate(_ text: String) -> [Diagnostic] {
        do { return try withLargeStack { try JSONReader.read(text).warnings } } catch let problem as Diagnostic { return [problem] } catch { return [] }
    }
}

/// Splits JSONL text into lines and checks or rewrites them one at a time.
enum JSONLines {
    struct Line {
        let text: String
        /// UTF-16 offset of the first character.
        let location: Int
        /// JSON whitespace only: space, tab, line feed and carriage return.
        var isBlank: Bool { text.utf16.allSatisfy { $0 == 0x20 || $0 == 0x09 || $0 == 0x0A || $0 == 0x0D } }
    }

    /// Every line, including an empty one after a final line break. Accepts `\n`, `\r\n` and `\r`.
    /// Only these break records; U+2028 and friends are valid inside JSON strings.
    /// A bare `\r` ends a line to match the editor, though `TextFile` turns `\r` and `\r\n` into `\n` on load anyway.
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

    /// The most errors, and separately the most warnings, `problems(in:)` returns; the editor scans the list linearly when it draws.
    static let maxDiagnostics = 1000

    /// Errors and warnings on every line, in order, with up to `maxDiagnostics` of each,
    /// so warnings never hide a later error. Call on a large stack.
    static func problems(in text: String) -> [Diagnostic] {
        let lines = split(text)
        let lineIndex = LineIndex(text)
        let lastRecord = lines.lastIndex { !$0.isBlank }
        var found: [Diagnostic] = []
        var (errors, warnings) = (0, 0)
        func add(_ problem: Diagnostic) {
            if problem.severity == .error {
                guard errors < maxDiagnostics else { return }
                errors += 1
            } else {
                guard warnings < maxDiagnostics else { return }
                warnings += 1
            }
            found.append(problem)
        }
        for line in lines {
            if errors >= maxDiagnostics { break }
            let number = lineIndex.line(at: line.location)
            if line.isBlank {
                if warnings < maxDiagnostics, let lastRecord, line.location < lines[lastRecord].location {
                    add(Diagnostic(
                        range: NSRange(location: line.location, length: max(1, line.text.utf16.count)),
                        severity: .warning, message: "Line \(number + 1): \(JSONRecordExpander.blankLineMessage)"))
                }
                continue
            }
            do {
                try JSONReader.read(line.text).warnings.forEach { add($0.on(line, number: number)) }
            } catch let problem as Diagnostic {
                add(problem.on(line, number: number))
            } catch {}
        }
        return found
    }

    /// Writes every record with `write`, one per line, without blank lines. Throws the first problem.
    static func rewrite(_ text: String, _ write: @escaping @Sendable (JSONValue) -> String) throws -> String {
        try withLargeStack {
            let lines = split(text)
            let lineIndex = LineIndex(text)
            var output: [String] = []
            for line in lines where !line.isBlank {
                let number = lineIndex.line(at: line.location)
                do {
                    output.append(write(try JSONReader.read(line.text).value))
                } catch let problem as Diagnostic {
                    throw problem.on(line, number: number)
                }
            }
            let lastRecord = lines.lastIndex { !$0.isBlank }
            let ending = lastRecord.map { $0 < lines.count - 1 } == true ? "\n" : ""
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
