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
