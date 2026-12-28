import Foundation
import Synchronization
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
        #expect(output.endings == scanned.endings)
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
            try LineTransform.write(try document(text), to: url, every: 1000, isCancelled: { asked += 1; return asked > 2 },
                                    change: { $0 })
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

    @Test func aLineFeedFromTheChangeStopsItNamingTheLine() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "plainview-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: url) }
        let failure = #expect(throws: LineTransform.Failure.self) {
            try LineTransform.write(try document("a\nbb\n"), to: url, change: { $0 == "a" ? $0 : "b\nb" })
        }
        #expect(failure?.line == 1)
        #expect(failure?.diagnostic.message.hasPrefix("Line 2: ") == true)
        #expect(failure?.diagnostic.range == NSRange(location: 0, length: 2))
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }

    struct Other: Error, Equatable {}

    @Test func anotherErrorFromTheChangeComesThroughAndLeavesNoFile() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "plainview-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(throws: Other()) {
            try LineTransform.write(try document("a\nb\n"), to: url, change: { _ in throw Other() })
        }
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }

    /// Counts calls from any thread.
    final class Counter: Sendable {
        let count = Mutex(0)
        func add() -> Int { count.withLock { $0 += 1; return $0 } }
        var value: Int { count.withLock { $0 } }
    }

    @Test func slowLinesAreCheckedForCancellationBetweenShortBlocks() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "plainview-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: url) }
        let changed = Counter()
        var asked = 0
        // Far fewer lines than `every` or 1,000, each slow, as with records of a megabyte.
        let text = (0..<10).map { "\($0)" }.joined(separator: "\n")
        #expect(throws: CancellationError.self) {
            try LineTransform.write(try document(text), to: url, isCancelled: { asked += 1; return asked == 3 },
                                    change: { line in _ = changed.add(); Thread.sleep(forTimeInterval: 0.03); return line })
        }
        #expect(asked == 3)
        #expect(changed.value < 10)
    }

    @Test func slowLinesReportProgress() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "plainview-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: url) }
        var shares: [Double] = []
        let text = (0..<10).map { "\($0)" }.joined(separator: "\n")
        _ = try LineTransform.write(try document(text), to: url, progress: { shares.append($0) },
                                    change: { line in Thread.sleep(forTimeInterval: 0.03); return line })
        #expect(!shares.isEmpty)
        #expect(zip(shares, shares.dropFirst()).allSatisfy { $0 < $1 } && shares.allSatisfy { $0 > 0 && $0 < 1 })
    }

    /// Whether the file ends with a break, as Save writes it: every line here is a record with an LF ending, so the
    /// unchanged lines come out as the writer writes them.
    @Test func theFinalBreakIsTheOneSaveWrites() throws {
        func edited(_ text: String, _ change: (inout LineEdits) -> Void) throws -> LineDocument {
            var edits = LineEdits()
            change(&edits)
            return try document(text, edits: edits)
        }
        let documents: [LineDocument] = [
            try edited("a\nb") { $0.insert(["c"], at: 2) },
            try edited("a\nb") { $0.delete(1..<2) },
            try edited("a\nb\n") { $0.delete(1..<2) },
            try edited("a\nb") { $0.replace(line: 1, with: "c", original: "b") },
            try edited("a\nb\n") { $0.replace(line: 1, with: "c", original: "b") },
            try edited("a\nb") { $0.insert(["c"], at: 1) },
            try edited("a\nb\n") { $0.insert(["c"], at: 2) },
            try edited("a\nb") { $0.delete(0..<2) },
            try document("a\nb"),
            try document("a\nb\n"),
        ]
        // An emptied last line that had no break gets the file's ending, which leaves it a line: blank, so Format
        // leaves it out, but the line before still ends with the break.
        let emptied: [LineDocument] = [
            try edited("a\nb") { $0.replace(line: 1, with: "", original: "b") },
            try edited("a\nb") { $0.replace(line: 1, with: "", original: "b"); $0.insert(["c"], at: 2); $0.delete(2..<3) },
            try edited("b") { $0.replace(line: 0, with: "", original: "b") },
        ]
        for document in documents + emptied {
            let url = FileManager.default.temporaryDirectory.appending(path: "plainview-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: url) }
            _ = try LineFileWriter.write(document.lines, edits: document.edits, to: url)
            let saved = String(decoding: try Data(contentsOf: url), as: UTF8.self)
            #expect(document.endsWithBreak == saved.hasSuffix("\n"), "\(saved.debugDescription)")
            var lines = LineList(file: try LineFile(data: Data(saved.utf8)))
            lines.scanAll()
            #expect(lines.count == document.count, "\(saved.debugDescription)")
            let formatted = try run(document, { $0 })
            if document.count > 0, document.text(ofLine: document.count - 1).isEmpty {
                #expect(formatted == String(saved.dropLast()), "\(saved.debugDescription)")
            } else {
                #expect(formatted == saved)
            }
        }
    }

    @Test func aLineLargerThanTheBufferComesOutInOrder() throws {
        let huge = String(repeating: "x", count: LineFileWriter.bufferSize + 10)
        let text = "a\n\(huge)\nb\n"
        #expect(try run(document(text), { $0 }) == text)
        #expect(try run(document(text), { $0 == "a" ? huge : $0 }) == "\(huge)\n\(huge)\nb\n")
    }
}

extension LineTransformTests {
    @Test func aLineThatIsNotValidUTF8StopsItNamingTheLine() throws {
        var data = Data("ok\nb".utf8)
        data.append(contentsOf: [0xFF, 0xFE])
        data.append(contentsOf: Data("d\nok\n".utf8))
        var lines = LineList(file: try LineFile(data: data))
        lines.scanAll()
        let url = FileManager.default.temporaryDirectory.appending(path: "plainview-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: url) }
        let failure = #expect(throws: LineTransform.Failure.self) {
            try LineTransform.write(LineDocument(lines: lines), to: url, change: { $0 })
        }
        #expect(failure?.line == 1)
        #expect(failure?.diagnostic.message == "Line 2: Not valid UTF-8.")
        #expect(!FileManager.default.fileExists(atPath: url.path))
        // New text is always valid, and a line of another file is checked as one of the document's file.
        var edits = LineEdits()
        edits.replace(line: 1, with: "fixed", original: lines.text(ofLine: 1))
        #expect(try run(LineDocument(lines: lines, edits: edits), { $0 }) == "ok\nfixed\nok\n")
        let other = try document("x\n").lines
        #expect(throws: LineTransform.Failure.self) {
            try LineTransform.write(LineDocument(lines: other, edits: .lines(of: lines, replacing: other)), to: url,
                                    change: { $0 })
        }
    }
}

extension LineTransformTests {
    @Test func theWriteGivesTheDigestOfTheLinesItWrote() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "plainview-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: url) }
        let output = try LineTransform.write(try document("a\n\n b\r\nc\r"), to: url, change: { $0.uppercased() })
        var written = LineList(file: try LineFile(data: try Data(contentsOf: url)))
        written.scanAll()
        let digest = try #require(output.digest)
        #expect(digest.count == 3)
        #expect(LineDocument(lines: written).digest() == digest)
        // The same lines read through changes, from another file, give the same digest; other lines don't.
        var edits = LineEdits()
        edits.replace(line: 1, with: " B", original: nil)
        #expect(try document("A\nx\nC\r\r\n", edits: edits).digest() == digest)
        #expect(try document("A\n B\nC\r").digest() == digest)
        #expect(try document("A\n B\nC\r\nD\n").digest() != digest)
        #expect(try document("A\n b\nC\r").digest() != digest)
        #expect(try document("A B\nC\r").digest() != digest)
        // The writer's output for a save has none.
        let saved = url.appendingPathExtension("saved")
        defer { try? FileManager.default.removeItem(at: saved) }
        #expect(try LineFileWriter.write(written, edits: LineEdits(), to: saved).digest == nil)
    }

    @Test func aDigestCanBeCancelled() throws {
        let lines = (0..<200_000).map { "line \($0)" }.joined(separator: "\n")
        let document = try document(lines)
        let asked = Counter()
        #expect(document.digest(isCancelled: { asked.add() > 1 }) == nil)
        #expect(document.digest()?.count == 200_000)
    }

    @Test func digestsTellLongAndShortLinesApart() {
        var a = LineDigest(), b = LineDigest()
        a.add("abcdefgh12345678x")
        b.add("abcdefgh12345678y")
        #expect(a != b)
        var c = LineDigest(), d = LineDigest()
        c.add("ab"); c.add("c")
        d.add("a"); d.add("bc")
        #expect(c != d)
    }
}

extension LineTransformTests {
    /// Without a scanner, the output is what it has always been: every line that isn't blank, changed, joined by the
    /// file's ending, or CRLF after a line ending in a carriage return, the last ending as Save would end it.
    @Test func linesWithoutAScannerAreWrittenAsAlways() throws {
        var random = SplitMix(state: 0x7EA5_2026_1227)
        func pick<T>(_ items: [T]) -> T { items.randomElement(using: &random)! }
        for round in 0..<1_000 {
            var bytes = Bool.random(using: &random) && Bool.random(using: &random) ? "\u{FEFF}" : ""
            let count = Int.random(in: 0..<8, using: &random)
            for line in 0..<count {
                bytes += pick(["", " ", "a", "b\r", "\r", "x\ry", "{}", "\r\r", "é"])
                if line + 1 < count || Bool.random(using: &random) { bytes += pick(["\n", "\r\n"]) }
            }
            var edits = LineEdits()
            var lines = LineList(file: try LineFile(data: Data(bytes.utf8)))
            lines.scanAll()
            for _ in 0..<Int.random(in: 0...4, using: &random) {
                let count = edits.count(in: lines)
                switch Int.random(in: 0..<3, using: &random) {
                case 0 where count > 0: edits.set(line: Int.random(in: 0..<count, using: &random), to: pick(["", "s", "s\r", "\r"]))
                case 1: edits.insert([pick(["", "n", "n\rm"])], at: Int.random(in: 0...count, using: &random))
                case 2 where count > 0: edits.delete(Int.random(in: 0..<count, using: &random)..<count)
                default: break
                }
            }
            let document = LineDocument(lines: lines, edits: edits)
            let suffix = pick(["", "!", "\r"])
            let kept = (0..<document.count).map { document.text(ofLine: $0) }.filter { !LineChecker.isBlank($0) }
                .map { $0 + suffix }
            let ending = String(decoding: lines.defaultEnding, as: UTF8.self)
            var expected = lines.file.bodyStart == 3 ? "\u{FEFF}" : ""
            for (index, line) in kept.enumerated() {
                expected += line
                if index + 1 < kept.count || document.endsWithBreak { expected += line.hasSuffix("\r") ? "\r\n" : ending }
            }
            let url = FileManager.default.temporaryDirectory.appending(path: "plainview-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: url) }
            let output = try LineTransform.write(document, to: url) { $0 + suffix }
            let context = Comment(rawValue: "round \(round): \(bytes.debugDescription)")
            #expect(try Data(contentsOf: url) == Data(expected.utf8), context)
            #expect(output.spans == nil, context)
        }
    }
}
