import Foundation
import Testing
@testable import PlainviewKit

/// Rows end at line breaks, except one right after a backslash, which stays in its row.
struct BackslashScanner: RowScanner {
    func scanRows(in bytes: UnsafeRawBufferPointer, from start: Int, until stop: Int) -> RowScan {
        var scan = RowScan(end: start)
        var row = 0
        var extra = 0
        var i = start
        while i < bytes.count {
            let byte = bytes[i]
            if byte == 0x0A || byte == 0x0D {
                let width = byte == 0x0D && i + 1 < bytes.count && bytes[i + 1] == 0x0A ? 2 : 1
                if i > start, bytes[i - 1] == 0x5C {   // escaped: a file line inside the row
                    extra += 1
                    i += width
                    continue
                }
                scan.endings.insert(width == 2 ? .crlf : byte == 0x0D ? .cr : .lf)
                if extra > 0 { scan.spans.append(RowSpan(row: row, extraLines: extra)) }
                i += width
                scan.starts.append(UInt32(i))
                scan.end = i
                row += 1
                extra = 0
                if i >= stop { return scan }
                continue
            }
            i += 1
        }
        // The last row, without a line break.
        if extra > 0 { scan.spans.append(RowSpan(row: row, extraLines: extra)) }
        scan.end = bytes.count
        return scan
    }
}

@Suite struct RowModeTests {
    func list(_ text: String, chunk: Int = LineFile.chunkSize) throws -> LineList {
        var list = LineList(file: try LineFile(data: Data(text.utf8)), scanner: BackslashScanner())
        while list.scan(next: chunk) {}
        return list
    }

    @Test func rowsCanHoldLineBreaks() throws {
        let list = try list("a\nb\\\nc\nd\n")
        #expect(list.count == 3)
        #expect(list.text(ofLine: 0) == "a")
        #expect(list.text(ofLine: 1) == "b\\\nc")
        #expect(list.text(ofLine: 2) == "d")
        #expect(list.endsWithBreak)
    }

    @Test func fileLinesCountTheLinesInsideRows() throws {
        let list = try list("a\nb\\\nc\\\nd\ne\nf")
        #expect((0..<4).map { list.fileLine(ofRow: $0) } == [0, 1, 4, 5])
        #expect((0..<6).map { list.row(containingFileLine: $0) } == [0, 1, 1, 1, 2, 3])
        #expect(list.spans == [RowSpan(row: 1, extraLines: 2)])
    }

    @Test func aLastRowWithoutABreakIsCountedOnceComplete() throws {
        let list = try list("a\nb\\\nc")
        #expect(list.count == 2)
        #expect(list.text(ofLine: 1) == "b\\\nc")
        #expect(!list.endsWithBreak)
        #expect(list.fileLine(ofRow: 1) == 1)
        #expect(list.row(containingFileLine: 2) == 1)
    }

    @Test func scanningInSmallChunksFindsTheSameRows() throws {
        let text = (0..<200).map { $0 % 7 == 0 ? "r\($0)\\\nmore" : "r\($0)" }.joined(separator: "\n") + "\n"
        let whole = try list(text)
        for chunk in [1, 2, 3, 5, 64] {
            let chunked = try list(text, chunk: chunk)
            #expect(chunked.starts == whole.starts)
            #expect(chunked.spans == whole.spans)
        }
    }

    @Test func rowEndingsMayBeALoneCarriageReturn() throws {
        let list = try list("a\rb\r\nc\n")
        #expect((0..<3).map { list.text(ofLine: $0) } == ["a", "b", "c"])
        #expect(list.ending(ofLine: 0) == Data("\r".utf8))
        #expect(list.ending(ofLine: 1) == Data("\r\n".utf8))
        #expect(list.endings == [.cr, .crlf, .lf])
    }

    @Test func aListMadeFromStartsKeepsItsSpans() throws {
        let scanned = try list("a\nb\\\nc\nd\n")
        let made = LineList(file: scanned.file, starts: scanned.starts, endings: scanned.endings,
                            spans: scanned.spans, scanner: BackslashScanner())
        #expect(made.isComplete)
        #expect(made.fileLine(ofRow: 2) == 3)
        #expect(made.scanner != nil)
    }

    @Test func listsWithoutAScannerAreAsBefore() throws {
        var plain = LineList(file: try LineFile(data: Data("a\nb\\\nc\n".utf8)))
        plain.scanAll()
        #expect(plain.count == 3)
        #expect(plain.spans.isEmpty)
        #expect(plain.fileLine(ofRow: 2) == 2)
        #expect(plain.row(containingFileLine: 2) == 2)
    }

    @Test func lineBreaksAreCountedAsTheListCountsThem() {
        #expect(LineBreakCount.in("a\nb\r\nc\rd") == 3)
        #expect(LineBreakCount.in("\r\n") == 1)
        #expect(LineBreakCount.in("") == 0)
        #expect(LineBreakCount.before(4, in: "a\r\nb\nc") == 1)   // UTF-16 offset 4 is "\n" after b
    }
}

// MARK: File lines through changes, saving and Format

extension RowModeTests {
    func temporaryURL() -> URL { FileManager.default.temporaryDirectory.appending(path: UUID().uuidString) }

    /// The list a fresh scan of the file at `url` finds.
    func rescan(_ url: URL) throws -> LineList {
        var list = LineList(file: try LineFile(data: Data(contentsOf: url)), scanner: BackslashScanner())
        list.scanAll()
        return list
    }

    @Test func fileLinesFollowChanges() throws {
        let list = try list("a\nb\\\nc\nd\ne\n")   // rows: a | b\ c | d | e; file lines 0, 1, 3, 4
        var edits = LineEdits()
        edits.replace(line: 0, with: "x\\\ny\\\nz", original: "a", mayHoldLineBreaks: true)   // 2 line breaks
        edits.delete(2..<3)                                                                     // d goes
        let document = LineDocument(lines: list, edits: edits)
        #expect((0..<3).map { document.fileLine(ofLine: $0) } == [0, 3, 5])
        #expect((0..<7).map { document.line(containingFileLine: $0) } == [0, 0, 0, 1, 1, 2, 3])
    }

    @Test func withoutAScannerFileLinesAreRows() throws {
        var plain = LineList(file: try LineFile(data: Data("a\nb\\\nc\nd\n".utf8)))
        plain.scanAll()
        var edits = LineEdits()
        edits.replace(line: 0, with: "x", original: "a")
        edits.insert(["y"], at: 2)
        let document = LineDocument(lines: plain, edits: edits)
        #expect((0..<6).map { document.fileLine(ofLine: $0) } == Array(0..<6))
        #expect((0..<6).map { document.line(containingFileLine: $0) } == Array(0..<6))
    }

    @Test func rowsCanHoldLineBreaksOnlyWhenAsked() async {
        await #expect(processExitsWith: .failure) {
            var edits = LineEdits()
            edits.insert(["a\nb"], at: 0)
        }
        var edits = LineEdits()
        edits.insert(["a\\\nb"], at: 0, mayHoldLineBreaks: true)
        edits.set(line: 0, to: "c\\\r\nd", mayHoldLineBreaks: true)
        #expect(edits.replacement(ofLine: 0) == "c\\\r\nd")
    }

    @Test func savingWritesRowsAndTheirSpans() throws {
        let list = try list("a\nb\\\nc\nd\n")
        var edits = LineEdits()
        edits.replace(line: 2, with: "p\\\nq", original: "d", mayHoldLineBreaks: true)
        edits.insert(["new"], at: 0)
        let url = temporaryURL()
        defer { try? FileManager.default.removeItem(at: url) }
        let output = try LineFileWriter.write(list, edits: edits, to: url)
        #expect(try String(contentsOf: url, encoding: .utf8) == "new\na\nb\\\nc\np\\\nq\n")
        let saved = LineList(file: try LineFile(data: Data(contentsOf: url)), starts: output.starts,
                             endings: output.endings, spans: output.spans ?? [], scanner: BackslashScanner())
        var rescanned = LineList(file: saved.file, scanner: BackslashScanner())
        rescanned.scanAll()
        #expect(saved.starts == rescanned.starts)
        #expect(saved.spans == rescanned.spans)
        #expect(output.spans == [RowSpan(row: 2, extraLines: 1), RowSpan(row: 3, extraLines: 1)])
    }

    @Test func savingWithoutAScannerGivesNoSpans() throws {
        var plain = LineList(file: try LineFile(data: Data("a\nb\n".utf8)))
        plain.scanAll()
        let url = temporaryURL()
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(try LineFileWriter.write(plain, edits: LineEdits(), to: url).spans == nil)
    }

    @Test func savingCopiesLoneCarriageReturnEndingsAndNotesThem() throws {
        let list = try list("a\rb\\\rc\rd\n")
        var edits = LineEdits()
        edits.delete(2..<3)
        let url = temporaryURL()
        defer { try? FileManager.default.removeItem(at: url) }
        let output = try LineFileWriter.write(list, edits: edits, to: url)
        #expect(try Data(contentsOf: url) == Data("a\rb\\\rc\r".utf8))
        #expect(output.endings == [.cr])
        #expect(output.spans == [RowSpan(row: 1, extraLines: 1)])
    }

    @Test func anEmptyRowAfterALoneCarriageReturnDoesNotJoinIt() throws {
        // Deleting b puts the empty row's LF right after a's CR, which would read as one CRLF: it gets a CRLF.
        let list = try list("a\rb\n\nc\n")
        for edit in [{ (edits: inout LineEdits) in edits.delete(1..<2) },
                     { (edits: inout LineEdits) in edits.delete(1..<3); edits.insert([""], at: 1) }] {
            var edits = LineEdits()
            edit(&edits)
            let url = temporaryURL()
            defer { try? FileManager.default.removeItem(at: url) }
            let output = try LineFileWriter.write(list, edits: edits, to: url)
            #expect(try Data(contentsOf: url) == Data("a\r\r\nc\n".utf8))
            let rescanned = try rescan(url)
            #expect(rescanned.starts == output.starts)
            #expect(rescanned.endings == output.endings)
            #expect((0..<rescanned.count).map { rescanned.text(ofLine: $0) } == ["a", "", "c"])
        }
    }

    @Test func formatInRowModeKeepsRowsWithLineBreaksAndTheirEndings() throws {
        let list = try list("a\r\nb\\\nc\n\nd\n")
        let url = temporaryURL()
        defer { try? FileManager.default.removeItem(at: url) }
        let output = try LineTransform.write(LineDocument(lines: list), to: url, isBlank: { $0.isEmpty }) { $0.uppercased() }
        #expect(try String(contentsOf: url, encoding: .utf8) == "A\r\nB\\\nC\nD\n")
        #expect(output.spans == [RowSpan(row: 1, extraLines: 1)])
        let rescanned = try rescan(url)
        #expect(output.starts == rescanned.starts)
        #expect(output.endings == rescanned.endings)
    }

    @Test func formatInRowModeGivesAChangedRowTheEndingOfTheRowItReplaced() throws {
        let list = try list("a\r\nb\nc")
        var edits = LineEdits()
        edits.replace(line: 1, with: "x\\\ny", original: "b", mayHoldLineBreaks: true)
        edits.insert(["new"], at: 3)
        let url = temporaryURL()
        defer { try? FileManager.default.removeItem(at: url) }
        let output = try LineTransform.write(LineDocument(lines: list, edits: edits), to: url) { $0.uppercased() }
        // c had no break and gets the file's ending, as a row follows; the added row ends as Save would end it.
        #expect(try String(contentsOf: url, encoding: .utf8) == "A\r\nX\\\nY\nC\r\nNEW\r\n")
        #expect(output.spans == [RowSpan(row: 1, extraLines: 1)])
        #expect(output.starts == (try rescan(url)).starts)
    }

    @Test func formatInRowModeNamesTheFileLineOfAProblem() throws {
        let list = try list("a\\\nb\nc\n")
        let url = temporaryURL()
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(throws: LineTransform.Failure(line: 1, diagnostic: Diagnostic(
            range: NSRange(location: 0, length: 1), message: "Line 3: No."))) {
            try LineTransform.write(LineDocument(lines: list), to: url) { text in
                if text == "c" { throw Diagnostic(range: NSRange(location: 0, length: 1), message: "No.") }
                return text
            }
        }
    }

    @Test func randomChangesKeepFileLinesAndSaveAsAScanFindsThem() throws {
        var random = SplitMix(state: 0x5EED_2026_1227)
        func pick<T>(_ items: [T]) -> T { items.randomElement(using: &random)! }
        /// A row's text: words joined by escaped line breaks. Never ends in a backslash or a carriage return.
        func rowText() -> String {
            var text = pick(["a", "bc", "déf", "x y", "", "1,2"])
            for _ in 0..<Int.random(in: 0...2, using: &random) {
                text += pick(["\\\n", "\\\r\n", "\\\r"]) + pick(["a", "q", "zz"])
            }
            return text
        }
        for round in 0..<300 {
            var bytes = ""
            let rows = Int.random(in: 0..<10, using: &random)
            for row in 0..<rows {
                bytes += rowText()
                if row + 1 < rows || Bool.random(using: &random) { bytes += pick(["\n", "\r\n", "\r"]) }
            }
            let list = try list(bytes, chunk: Int.random(in: 1...16, using: &random))
            var edits = LineEdits()
            for _ in 0..<Int.random(in: 0...6, using: &random) {
                let count = edits.count(in: list)
                switch Int.random(in: 0..<3, using: &random) {
                case 0 where count > 0:
                    let line = Int.random(in: 0..<count, using: &random)
                    edits.replace(line: line, with: rowText(), original: edits.original(ofLine: line, in: list),
                                  mayHoldLineBreaks: true)
                case 1:
                    let texts = (0..<Int.random(in: 1...3, using: &random)).map { _ in rowText() }
                    edits.insert(texts, at: Int.random(in: 0...count, using: &random), mayHoldLineBreaks: true)
                case 2 where count > 0:
                    let start = Int.random(in: 0..<count, using: &random)
                    edits.delete(start..<Int.random(in: start + 1...min(count, start + 3), using: &random))
                default: break
                }
            }
            let document = LineDocument(lines: list, edits: edits)
            let texts = (0..<document.count).map { document.text(ofLine: $0) }
            var firstLines = [0]   // the file line each row starts at, and last, the number of file lines
            for text in texts { firstLines.append(firstLines[firstLines.count - 1] + 1 + LineBreakCount.in(text)) }
            let total = firstLines[firstLines.count - 1]
            let context = Comment(rawValue: "round \(round): \(bytes.debugDescription), \(texts)")
            #expect((0...texts.count).map { document.fileLine(ofLine: $0) } == firstLines, context)
            let expectedRows = (0..<total + 3).map { line in
                line >= total ? texts.count + line - total : firstLines.lastIndex { $0 <= line }!
            }
            #expect((0..<total + 3).map { document.line(containingFileLine: $0) } == expectedRows, context)

            let url = temporaryURL()
            defer { try? FileManager.default.removeItem(at: url) }
            let output = try LineFileWriter.write(list, edits: edits, to: url)
            let rescanned = try rescan(url)
            #expect(output.starts == rescanned.starts, context)
            #expect(output.spans == rescanned.spans, context)
            #expect(output.endings == rescanned.endings, context)
            #expect((0..<rescanned.count).map { rescanned.text(ofLine: $0) } == texts, context)
            #expect((0...texts.count).map { rescanned.fileLine(ofRow: $0) } == firstLines, context)
        }
    }

    @Test func changesLeftAfterASaveMayHoldLineBreaks() throws {
        let old = try list("a\nb\nc\n")
        var written = LineEdits()
        written.replace(line: 0, with: "p\\\nq", original: "a", mayHoldLineBreaks: true)
        var now = written
        now.replace(line: 1, with: "r\\\ns", original: "b", mayHoldLineBreaks: true)   // during the save
        let url = temporaryURL()
        defer { try? FileManager.default.removeItem(at: url) }
        let output = try LineFileWriter.write(old, edits: written, to: url)
        let new = LineList(file: try LineFile(data: Data(contentsOf: url)), starts: output.starts,
                           endings: output.endings, spans: output.spans ?? [], scanner: BackslashScanner())
        let left = try #require(now.left(afterWriting: written, over: old, to: new))
        #expect(left.changedLines == [1])
        #expect(left.text(ofLine: 1, in: new) == "r\\\ns")
    }
}
