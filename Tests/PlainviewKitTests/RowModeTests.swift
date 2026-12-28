import Foundation
import Testing
@testable import PlainviewKit

/// Rows end at line breaks, except one right after a backslash, which stays in its row.
struct BackslashScanner: RowScanner, Equatable {
    func scanRows(in bytes: UnsafeRawBufferPointer, from start: Int, until stop: Int) -> RowScan {
        var scan = RowScan(start: start)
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

// MARK: Spans kept compactly

extension RowModeTests {
    /// The answers spans kept as `[RowSpan]` gave, before they were kept in 8 bytes each.
    struct OldSpans {
        let spans: [RowSpan]
        let spanLines: [Int]   // `spanLines[i]`: the line breaks inside `spans[0..<i]`

        init(_ spans: [RowSpan]) {
            self.spans = spans
            spanLines = spans.reduce(into: [0]) { $0.append($0[$0.count - 1] + $1.extraLines) }
        }

        func fileLine(ofRow row: Int) -> Int {
            var low = 0, high = spans.count
            while low < high {
                let mid = (low + high) / 2
                if spans[mid].row < row { low = mid + 1 } else { high = mid }
            }
            return row + spanLines[low]
        }

        func row(containingFileLine line: Int) -> Int {
            var low = 0, high = spans.count
            while low < high {
                let mid = (low + high) / 2
                if spans[mid].row + spanLines[mid] <= line { low = mid + 1 } else { high = mid }
            }
            guard low > 0 else { return line }
            let span = spans[low - 1]
            let first = span.row + spanLines[low - 1]
            if line <= first + span.extraLines { return span.row }
            return line - spanLines[low]
        }
    }

    @Test func compactSpansGiveTheAnswersSpansGaveBefore() throws {
        var random = SplitMix(state: 0x5BA2_2026_1227)
        for round in 0..<200 {
            var spans: [RowSpan] = []
            var row = Int.random(in: 0..<4, using: &random)
            for _ in 0..<Int.random(in: 0..<40, using: &random) {
                spans.append(RowSpan(row: row, extraLines: Int.random(in: 1...(round % 5 == 0 ? 1_000 : 3), using: &random)))
                row += Int.random(in: 1...4, using: &random)
            }
            let rows = row + Int.random(in: 0..<3, using: &random)
            let text = String(repeating: "a\n", count: rows)   // the bytes don't matter to spans
            let file = try LineFile(data: Data(text.utf8))
            var starts = ContiguousArray<UInt32>([0])
            for index in 0..<rows { starts.append(UInt32(2 * index + 2)) }
            let list = LineList(file: file, starts: starts, spans: RowSpans(spans), scanner: BackslashScanner())
            let old = OldSpans(spans)
            let context = Comment(rawValue: "round \(round): \(spans)")
            #expect(Array(list.spans) == spans, context)
            #expect(list.spans.count == spans.count, context)
            let lines = old.fileLine(ofRow: rows + 3)
            #expect((0...rows + 3).map(list.fileLine(ofRow:)) == (0...rows + 3).map(old.fileLine(ofRow:)), context)
            #expect((0...lines).map(list.row(containingFileLine:)) == (0...lines).map(old.row(containingFileLine:)),
                    context)
            for _ in 0..<20 {
                let lower = Int.random(in: 0...rows + 2, using: &random)
                let upper = Int.random(in: lower...rows + 2, using: &random)
                #expect(Array(list.spans(inRows: lower..<upper)) == spans.filter { (lower..<upper).contains($0.row) },
                        context)
                #expect(list.extraLines(inRows: lower..<upper)
                        == spans.filter { (lower..<upper).contains($0.row) }.reduce(0) { $0 + $1.extraLines }, context)
            }
        }
    }

    @Test func spansRefuseRowsOutOfOrder() async {
        await #expect(processExitsWith: .failure) {
            var spans: RowSpans = [RowSpan(row: 3, extraLines: 1)]
            spans.append(RowSpan(row: 3, extraLines: 1))
        }
    }
}

// MARK: Scans, endings and equality

extension RowModeTests {
    @Test func aScanMustStartAtTheLastRowFound() async throws {
        await #expect(processExitsWith: .failure) {
            var list = LineList(file: try LineFile(data: Data("a\nb\nc\n".utf8)), scanner: BackslashScanner())
            list.scan(next: 1)   // finds a; scanning goes on from b, at 2
            var scan = RowScan(start: 3)
            scan.starts = [4]
            scan.end = 4
            list.add(scan)
        }
        var list = LineList(file: try LineFile(data: Data("a\nb\\\nc\n".utf8)), scanner: BackslashScanner())
        list.scan(next: 1)
        let scan = list.file.data.withUnsafeBytes { BackslashScanner().scanRows(in: $0, from: 2, until: 3) }
        #expect(scan.start == 2)
        list.add(scan)
        #expect(list.fileLine(ofRow: 2) == 3)
    }

    @Test func newRowsGetTheFirstRowsEnding() throws {
        #expect(try list("a\rb\rc").defaultEnding == Data("\r".utf8))
        #expect(try list("a\r\nb\rc").defaultEnding == Data("\r\n".utf8))
        #expect(try list("a\nb\r\n").defaultEnding == Data("\n".utf8))
        #expect(try list("a").defaultEnding == Data("\n".utf8))
        #expect(try list("").defaultEnding == Data("\n".utf8))
        var plain = LineList(file: try LineFile(data: Data("a\rb\r\nc\n".utf8)))   // JSONL: a CR alone is in its line
        plain.scanAll()
        #expect(plain.defaultEnding == Data("\r\n".utf8))
    }

    @Test func loneCarriageReturnEndingsAreOneEnding() throws {
        let scanned = try list("a\rb\\\rc\rd\r")
        #expect(scanned.endings == [.cr])
        #expect(scanned.hasOneLineEnding)
        #expect(scanned.defaultEnding == Data("\r".utf8))
        // Read from the file when the list doesn't know its endings.
        let made = LineList(file: try LineFile(data: scanned.file.data), starts: scanned.starts, spans: scanned.spans,
                            scanner: BackslashScanner())
        #expect(made.endings == nil)
        #expect(made.hasOneLineEnding)
        for mixed in ["a\rb\n", "a\rb\r\n", "a\r\nb\n"] {
            let list = try list(mixed)
            #expect(!list.hasOneLineEnding, "\(mixed.debugDescription)")
            let made = LineList(file: try LineFile(data: list.file.data), starts: list.starts, scanner: BackslashScanner())
            #expect(!made.hasOneLineEnding, "\(mixed.debugDescription)")
        }
    }

    @Test func newRowsInAFileOfLoneCarriageReturnsEndSo() throws {
        let list = try list("a\rb\\\rc")
        var edits = LineEdits()
        edits.replace(line: 0, with: "x", original: "a")
        edits.insert(["new"], at: 2)
        let url = temporaryURL()
        defer { try? FileManager.default.removeItem(at: url) }
        let output = try LineFileWriter.write(list, edits: edits, to: url)
        #expect(try Data(contentsOf: url) == Data("x\rb\\\rc\rnew\r".utf8))
        #expect(output.endings == [.cr])
        let rescanned = try rescan(url)
        #expect(rescanned.starts == output.starts)
        #expect(rescanned.spans == output.spans)
        #expect(rescanned.hasOneLineEnding)
    }

    @Test func listsAreEqualOnlyWithTheSameScanner() throws {
        let file = try LineFile(data: Data("a\nb\n".utf8))
        var rows = LineList(file: file, scanner: BackslashScanner())
        rows.scanAll()
        var plain = LineList(file: file)
        plain.scanAll()
        #expect(rows.starts == plain.starts)
        #expect(rows != plain)
        var again = LineList(file: file, scanner: BackslashScanner())
        again.scanAll()
        #expect(rows == again)
        var plainAgain = LineList(file: file)
        plainAgain.scanAll()
        #expect(plain == plainAgain)
    }
}

// MARK: Transforms in row mode

extension RowModeTests {
    @Test func transformKeepsAnEmptyRowAfterALoneCR() throws {
        // Deleting b puts the empty row right after a's lone CR: its LF would join that CR (Convert Separator keeps
        // blank rows), so it gets a CRLF, as `LineFileWriter` writes it.
        let list = try list("a\rb\n\nc\n")
        var edits = LineEdits()
        edits.delete(1..<2)
        let url = temporaryURL()
        defer { try? FileManager.default.removeItem(at: url) }
        let output = try LineTransform.write(LineDocument(lines: list, edits: edits), to: url, isBlank: { _ in false }) { $0 }
        #expect(try Data(contentsOf: url) == Data("a\r\r\nc\n".utf8))
        let rescanned = try rescan(url)
        #expect((0..<rescanned.count).map { rescanned.text(ofLine: $0) } == ["a", "", "c"])
        #expect(output.starts == rescanned.starts)
        #expect(output.endings == rescanned.endings)
    }

    /// Transforming in row mode costs little more than without a scanner: line breaks are counted in UTF-8, and a
    /// row's own ending is read in place.
    @Test func transformingInRowModeIsAboutAsFastAsWithoutAScanner() throws {
        let text = (0..<60_000).map { "row \($0) with some text, and more text after it" }.joined(separator: "\r\n") + "\r\n"
        let file = try LineFile(data: Data(text.utf8))
        var rows = LineList(file: file, scanner: BackslashScanner())
        rows.scanAll()
        var plain = LineList(file: file)
        plain.scanAll()
        let url = temporaryURL()
        defer { try? FileManager.default.removeItem(at: url) }
        let clock = ContinuousClock()
        func time(_ list: LineList) throws -> Duration {
            try (0..<3).map { _ in
                try clock.measure { _ = try LineTransform.write(LineDocument(lines: list), to: url, isBlank: { $0.isEmpty }) { $0 } }
            }.min()!
        }
        _ = try time(plain)   // warm up
        let rowTime = try time(rows), plainTime = try time(plain)
        print("transform: row mode \(rowTime), without a scanner \(plainTime)")
        #expect(rowTime / plainTime < 1.6, "row mode \(rowTime), without a scanner \(plainTime)")
    }
}

extension RowModeTests {
    @Test func withoutAScannerOrQuotesNeverClosedASaveNeedsNoScan() throws {
        var plain = LineList(file: try LineFile(data: Data("a\n\"b\n".utf8)))
        plain.scanAll()
        let url = temporaryURL()
        defer { try? FileManager.default.removeItem(at: url) }
        var edits = LineEdits()
        edits.insert(["\"x"], at: 1)
        #expect(try !LineFileWriter.write(plain, edits: edits, to: url).needsRescan)
        #expect(try !LineTransform.write(LineDocument(lines: plain), to: url) { $0 + "\"" }.needsRescan)
        let rows = try list("a\nb\\\nc\n")
        #expect(!rows.readsPastEnds)
        edits = LineEdits()
        edits.insert(["p\\\nq"], at: 1, mayHoldLineBreaks: true)
        #expect(try !LineFileWriter.write(rows, edits: edits, to: url).needsRescan)
        edits.insert(["p\nq"], at: 1, mayHoldLineBreaks: true)   // two rows, as the scanner reads it
        #expect(try LineFileWriter.write(rows, edits: edits, to: url).needsRescan)
    }
}

// MARK: File lines, looked up many times

extension RowModeTests {
    @Test func aFileLineIndexAnswersAsTheDocumentDoes() throws {
        var random = SplitMix(state: 0x1D3E_2026_1227)
        func pick<T>(_ items: [T]) -> T { items.randomElement(using: &random)! }
        func rowText() -> String {
            var text = pick(["a", "bc", "", "x y"])
            for _ in 0..<Int.random(in: 0...2, using: &random) { text += pick(["\\\n", "\\\r\n", "\\\r"]) + pick(["a", "q"]) }
            return text
        }
        for round in 0..<300 {
            let rows = Int.random(in: 0..<12, using: &random)
            let bytes = (0..<rows).map { _ in rowText() + pick(["\n", "\r\n", "\r"]) }.joined()
            let list = try list(bytes, chunk: Int.random(in: 1...16, using: &random))
            var edits = LineEdits()
            if Bool.random(using: &random) {
                // Rows of another list, as after a save that undo goes back over.
                let other = try self.list((0..<Int.random(in: 1..<6, using: &random)).map { _ in rowText() + "\n" }.joined())
                edits = LineEdits.lines(of: other, replacing: list)
            }
            for _ in 0..<Int.random(in: 0...8, using: &random) {
                let count = edits.count(in: list)
                switch Int.random(in: 0..<3, using: &random) {
                case 0 where count > 0:
                    edits.set(line: Int.random(in: 0..<count, using: &random), to: rowText(), mayHoldLineBreaks: true)
                case 1: edits.insert([rowText()], at: Int.random(in: 0...count, using: &random), mayHoldLineBreaks: true)
                case 2 where count > 0:
                    let start = Int.random(in: 0..<count, using: &random)
                    edits.delete(start..<Int.random(in: start + 1...min(count, start + 3), using: &random))
                default: break
                }
            }
            let document = LineDocument(lines: list, edits: edits)
            let index = FileLineIndex(document)
            let lines = document.fileLine(ofLine: document.count) + 3
            let context = Comment(rawValue: "round \(round): \(bytes.debugDescription)")
            #expect((0...document.count + 3).map(index.fileLine(ofLine:))
                    == (0...document.count + 3).map(document.fileLine(ofLine:)), context)
            #expect((0...lines).map(index.line(containingFileLine:)) == (0...lines).map(document.line(containingFileLine:)),
                    context)
        }
    }

    @Test func withoutAScannerAFileLineIndexGivesRows() throws {
        var plain = LineList(file: try LineFile(data: Data("a\nb\\\nc\n".utf8)))
        plain.scanAll()
        var edits = LineEdits()
        edits.insert(["x\ry"], at: 1)   // a carriage return inside a JSONL line doesn't end it
        let document = LineDocument(lines: plain, edits: edits)
        let index = FileLineIndex(document)
        #expect((0..<7).map(index.fileLine(ofLine:)) == Array(0..<7))
        #expect((0..<7).map(index.line(containingFileLine:)) == Array(0..<7))
        #expect((0..<7).map(document.fileLine(ofLine:)) == Array(0..<7))
        #expect((0..<7).map(document.line(containingFileLine:)) == Array(0..<7))
    }
}

// MARK: Problems moving with their rows

extension RowModeTests {
    func problem(_ line: Int, _ message: String) -> LineProblem {
        LineProblem(line: line, diagnostic: Diagnostic(range: NSRange(location: 2, length: 1), severity: .warning,
                                                       message: message))
    }

    @Test func aProblemMovesWithTheFileLineItsRowStartsOn() throws {
        // Rows start on file lines 0, 1, 4 and 5.
        let list = try list("a\nb\\\nc\\\nd\ne\nf\n")
        let before = FileLineIndex(LineDocument(lines: list))
        var edits = LineEdits()
        edits.delete(1..<2)
        let after = FileLineIndex(LineDocument(lines: list, edits: edits))
        // Row 2, on file line 4, goes to row 1, on file line 1.
        let moved = problem(2, "Line 5: Bad").moved(to: 1, from: before, to: after)
        #expect(moved.line == 1)
        #expect(moved.diagnostic.message == "Line 2: Bad")
        #expect(moved.diagnostic.range == NSRange(location: 2, length: 1) && moved.diagnostic.severity == .warning)
        // A problem past a line break in its row stays on that line of the row.
        var inserted = LineEdits()
        inserted.insert(["x\\\ny"], at: 0, mayHoldLineBreaks: true)
        let pushed = FileLineIndex(LineDocument(lines: list, edits: inserted))
        #expect(problem(1, "Line 4: Bad").moved(to: 2, from: before, to: pushed).diagnostic.message == "Line 6: Bad")
        // Its row didn't move, but the rows before it gained a line.
        var changed = LineEdits()
        changed.set(line: 0, to: "a\\\nz", mayHoldLineBreaks: true)
        let longer = FileLineIndex(LineDocument(lines: list, edits: changed))
        #expect(problem(3, "Line 6: Bad").moved(to: 3, from: before, to: longer).diagnostic.message == "Line 7: Bad")
        // A message naming no line gets its row's.
        #expect(problem(2, "Bad").moved(to: 1, from: before, to: after).diagnostic.message == "Line 2: Bad")
    }

    @Test func withoutAScannerAProblemMovesAsBefore() throws {
        var plain = LineList(file: try LineFile(data: Data("a\nb\nc\n".utf8)))
        plain.scanAll()
        let index = FileLineIndex(LineDocument(lines: plain))
        let problem = problem(2, "Line 3: Bad")
        #expect(problem.moved(to: 0, from: index, to: index) == problem.moved(to: 0))
        #expect(problem.moved(to: 2, from: index, to: index) == problem)
        // A message that doesn't start with its own line, as before, keeps it after the new one.
        #expect(self.problem(2, "Line 9: Bad").moved(to: 0, from: index, to: index).diagnostic.message == "Line 1: Line 9: Bad")
    }

    @Test func movingProblemsCountsTheirRowsFileLines() throws {
        let list = try list("a\nb\\\nc\\\nd\ne\nf\n")
        let before = FileLineIndex(LineDocument(lines: list))
        var edits = LineEdits()
        edits.delete(0..<2)
        let after = FileLineIndex(LineDocument(lines: list, edits: edits))
        let moved = LineMove(removed: [0..<2]).move([problem(1, "Line 3: Bad"), problem(2, "Line 5: Odd"),
                                                     problem(3, "Line 6: Bad")], from: before, to: after)
        #expect(moved.problems.map(\.line) == [0, 1])
        #expect(moved.problems.map(\.diagnostic.message) == ["Line 1: Odd", "Line 2: Bad"])
        #expect(moved.errors == 0 && moved.warnings == 1)
    }
}
