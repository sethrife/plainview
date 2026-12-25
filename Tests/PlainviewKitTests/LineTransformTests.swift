import Foundation
import Testing
@testable import PlainviewKit

struct LineTransformTests {
    func document(_ text: String, edits: LineEdits = LineEdits()) throws -> LineDocument {
        var lines = LineList(file: try LineFile(data: Data(text.utf8)))
        lines.scanAll()
        return LineDocument(lines: lines, edits: edits)
    }

    func run(_ document: LineDocument, _ change: @escaping @Sendable (String) throws -> String) throws -> String {
        let url = FileManager.default.temporaryDirectory.appending(path: "plainview-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: url) }
        let output = try LineTransform.write(document, to: url, change: change)
        let data = try Data(contentsOf: url)
        var scanned = LineList(file: try LineFile(data: data))
        scanned.scanAll()
        #expect(output.starts == scanned.starts && output.size == data.count)
        return String(decoding: data, as: UTF8.self)
    }

    @Test func everyLineIsChangedAndBlankLinesGo() throws {
        #expect(try run(document("a\n\n b\n"), { $0.uppercased() }) == "A\n B\n")
    }

    @Test func theFilesLineEndingAndByteOrderMarkStay() throws {
        #expect(try run(document("\u{FEFF}a\r\nb"), { $0 + "!" }) == "\u{FEFF}a!\r\nb!")
    }

    @Test func theDocumentIsReadThroughItsChanges() throws {
        var edits = LineEdits()
        edits.delete(0..<1)
        edits.insert(["z"], at: 1)
        #expect(try run(document("a\nb\nc\n", edits: edits), { $0 }) == "b\nz\nc\n")
    }

    @Test func aLineEndingInACarriageReturnKeepsItBeforeAnLF() throws {
        // `x\r\n` would read back as `x`: the carriage return goes before a CRLF, as `LineFileWriter` writes it.
        #expect(try run(document("a\nb\r\r\nc"), { $0 }) == "a\nb\r\r\nc")
        #expect(try run(document("a\nb\n"), { $0 + "\r" }) == "a\r\r\nb\r\r\n")
        // A last line without a break keeps its carriage return as it is.
        #expect(try run(document("a\nb\r"), { $0 }) == "a\nb\r")
        // Before a CRLF ending, it stays as it is.
        #expect(try run(document("a\r\nb\r\n"), { $0 + "\r" }) == "a\r\r\nb\r\r\n")
    }

    @Test func onlyBlankLinesLeaveAnEmptyFile() throws {
        #expect(try run(document("\u{FEFF}\n \n\t\n"), { $0 }) == "\u{FEFF}")
        #expect(try run(document(""), { $0 }) == "")
    }

    @Test func theFirstProblemStopsItNamingTheLine() throws {
        let failure = #expect(throws: LineTransform.Failure.self) {
            try run(document("ok\nbad\nbad\n"), { text in
                guard text == "ok" else { throw Diagnostic(range: NSRange(location: 0, length: 3), message: "Not ok") }
                return text
            })
        }
        #expect(failure?.line == 1)
        #expect(failure?.diagnostic.message == "Line 2: Not ok")
        #expect(failure?.diagnostic.range == NSRange(location: 0, length: 3))
    }

    @Test func itCanBeCancelled() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "plainview-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(throws: CancellationError.self) {
            try LineTransform.write(try document("a\nb\n"), to: url, isCancelled: { true }, change: { $0 })
        }
    }

    @Test func aWriteThatStopsLeavesNoFile() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "plainview-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: url) }
        let text = (0..<3000).map { "\($0)" }.joined(separator: "\n")
        var asked = 0
        #expect(throws: CancellationError.self) {
            try LineTransform.write(try document(text), to: url, isCancelled: { asked += 1; return asked > 2 }, change: { $0 })
        }
        #expect(!FileManager.default.fileExists(atPath: url.path))
        #expect(throws: LineTransform.Failure.self) {
            try LineTransform.write(try document(text), to: url, change: { text in
                guard text != "2500" else { throw Diagnostic(range: NSRange(), message: "No") }
                return text
            })
        }
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }

    @Test func progressIsTheShareDone() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "plainview-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: url) }
        var shares: [Double] = []
        _ = try LineTransform.write(try document("a\nb\nc\nd\n"), to: url, every: 2,
                                    progress: { shares.append($0) }, change: { $0 })
        #expect(shares == [0.5])
    }
}
