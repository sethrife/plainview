import Foundation
import Testing
@testable import PlainviewKit

struct LineFileTests {
    func list(_ bytes: [UInt8], chunk: Int = 3) throws -> LineList {
        var list = LineList(file: try LineFile(data: Data(bytes)))
        while list.scan(next: chunk) {}
        return list
    }

    func list(_ text: String, chunk: Int = 3) throws -> LineList { try list(Array(text.utf8), chunk: chunk) }

    func rows(_ list: LineList) -> [String] { (0..<list.count).map { list.text(ofLine: $0) } }

    @Test func linesEndAtLineFeedsAndDropCarriageReturns() throws {
        #expect(rows(try list("a\nbc\r\nd\n")) == ["a", "bc", "d"])
    }

    @Test func aLastLineWithoutABreakIsARow() throws {
        #expect(rows(try list("a\nb")) == ["a", "b"])
    }

    @Test func emptyFilesHaveNoRows() throws {
        #expect(try list("").count == 0)
    }

    @Test func blankLinesAreRows() throws {
        #expect(rows(try list("a\n\n\nb\n")) == ["a", "", "", "b"])
    }

    @Test func aByteOrderMarkIsSkipped() throws {
        let file = try LineFile(data: Data([0xEF, 0xBB, 0xBF] + Array("x\ny\n".utf8)))
        #expect(file.bodyStart == 3)
        var lines = LineList(file: file)
        lines.scanAll()
        #expect(rows(lines) == ["x", "y"])
    }

    @Test func linesAcrossScanChunksAreFound() throws {
        let text = (0..<50).map { "{\"n\":\($0)}" }.joined(separator: "\n") + "\n"
        for chunk in [1, 2, 7, 64, 1 << 20] {
            #expect(rows(try list(text, chunk: chunk)) == (0..<50).map { "{\"n\":\($0)}" })
        }
    }

    @Test func rowsGrowWhileScanning() throws {
        var lines = LineList(file: try LineFile(data: Data("aa\nbb\ncc".utf8)))
        #expect(lines.count == 0)
        lines.scan(next: 4)   // finds the break after "aa"
        #expect(lines.count == 1)
        #expect(!lines.isComplete)
        lines.scanAll()
        #expect(lines.isComplete)
        #expect(lines.count == 3)   // "cc" counts once scanning is done
    }

    @Test func textIsUTF8() throws {
        #expect(rows(try list("é\n日本\n")) == ["é", "日本"])
    }

    @Test func breaksCanComeFromElsewhere() throws {
        let file = try LineFile(data: Data("a\nb\nc\n".utf8))
        var lines = LineList(file: file)
        lines.add(file.lineBreaks(in: 0..<file.data.count), through: file.data.count)
        #expect(rows(lines) == ["a", "b", "c"])
    }

    @Test func mappedFilesWork() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "linefile-\(UUID().uuidString).jsonl")
        try Data("{}\n[]\n".utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        var lines = LineList(file: try LineFile(data: Data(contentsOf: url, options: .alwaysMapped)))
        lines.scanAll()
        #expect(rows(lines) == ["{}", "[]"])
    }

    /// Unlinking a mapped file leaves the mapping as it was: `LineFile(cloneOf:)` deletes its clone right after mapping it.
    @Test func aMappedFileStillReadsOnceDeleted() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "linefile-\(UUID().uuidString).jsonl")
        let bytes = Data((0..<100_000).flatMap { Array("{\"n\":\($0)}\n".utf8) })   // about 1 MB, so it is mapped
        try bytes.write(to: url)
        let file = try LineFile(data: Data(contentsOf: url, options: .alwaysMapped))
        try FileManager.default.removeItem(at: url)
        #expect(file.data == bytes)
    }

    @Test func aCloneKeepsItsBytesWhenTheFileIsRewrittenInPlace() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "linefile-\(UUID().uuidString).jsonl")
        defer { try? FileManager.default.removeItem(at: url) }
        let bytes = Data((0..<100_000).flatMap { Array("{\"n\":\($0)}\n".utf8) })
        try bytes.write(to: url)
        let file = try LineFile(cloneOf: url)
        let handle = try FileHandle(forWritingTo: url)
        try handle.truncate(atOffset: 0)
        try handle.write(contentsOf: Data("short\n".utf8))
        try handle.close()
        #expect(file.data == bytes)
        #expect(throws: (any Error).self) { try LineFile(cloneOf: url.appending(path: "missing")) }
    }

    @Test func scanningIsFast() throws {
        let line = Array(String(repeating: "x", count: 99).utf8) + [0x0A]
        let data = Data((0..<1_000_000).flatMap { _ in line })   // 100 MB
        let file = try LineFile(data: data)
        let start = ContinuousClock.now
        var lines = LineList(file: file)
        lines.scanAll()
        #expect(lines.count == 1_000_000)
        #expect(ContinuousClock.now - start < .seconds(2))
    }
}

extension LineFileTests {
    @Test func aCarriageReturnIsOnlyDroppedBeforeALineFeed() throws {
        #expect(rows(try list("a\r")) == ["a\r"])
        #expect(rows(try list("a\r\n")) == ["a"])
        #expect(rows(try list("a\r\nb\r")) == ["a", "b\r"])
    }

    @Test func aCarriageReturnIsKeptBeforeACRLFEndingOrNone() throws {
        let lines = try list("a\r\nb\nc\r\r\nd")
        #expect((0..<4).map(lines.keepsCarriageReturn(ofLine:)) == [true, false, true, true])
    }

    @Test func slicesOfDataWork() throws {
        let data = Data("xxa\nb\n".utf8)[2...]
        #expect(data.startIndex == 2)
        var lines = LineList(file: try LineFile(data: data))
        lines.scanAll()
        #expect(rows(lines) == ["a", "b"])
    }

    @Test func aByteOrderMarkAloneHasNoRows() throws {
        #expect(try list([0xEF, 0xBB, 0xBF]).count == 0)
        #expect(rows(try list([0xEF, 0xBB, 0xBF, 0x0A])) == [""])
    }

    @Test func lineEndingsSplitAcrossChunksAreFound() throws {
        for chunk in [1, 2, 3] {
            #expect(rows(try list("a\r\nbc\r\n\r\nd", chunk: chunk)) == ["a", "bc", "", "d"])
        }
    }

    @Test func invalidUTF8BecomesReplacementCharacters() throws {
        #expect(rows(try list([0x61, 0xFF, 0x62, 0x0A])) == ["a\u{FFFD}b"])
    }

    @Test func scanningNothingIsAMistake() async {
        await #expect(processExitsWith: .failure) {
            var lines = LineList(file: try LineFile(data: Data("a\n".utf8)))
            lines.scan(next: 0)
        }
    }
}

extension LineFileTests {
    @Test func breaksOutOfOrderAreAMistake() async {
        await #expect(processExitsWith: .failure) {
            var lines = LineList(file: try LineFile(data: Data("a\nb\n".utf8)))
            lines.add([4, 2], through: 4)
        }
    }
}

extension LineFileTests {
    @Test func listFormatsAreFoundFromTheStartOfTheFile() throws {
        #expect(try LineFile(data: Data("{}\n[]\n".utf8)).listFormat == TextFormat(encoding: .utf8, byteOrderMark: [], lineEnding: .lf))
        #expect(try LineFile(data: Data("{}\r\n".utf8)).listFormat?.lineEnding == .crlf)
        #expect(try LineFile(data: Data([0xEF, 0xBB, 0xBF] + Array("x\n".utf8))).listFormat?.byteOrderMark == [0xEF, 0xBB, 0xBF])
        #expect(try LineFile(data: Data([0xFF, 0xFE, 0x41, 0x00, 0x0A, 0x00])).listFormat == nil)   // UTF-16
        #expect(try LineFile(data: Data([0x41, 0xE9, 0x0A])).listFormat == nil)   // Latin 1
        #expect(try LineFile(data: Data("no break".utf8)).listFormat?.lineEnding == .lf)
        #expect(try LineFile(data: Data("a\rb\r".utf8)).listFormat == nil)   // CR only
    }

    /// The same calls as `TextFile.decode`, where both read the file.
    @Test func listFormatsAgreeWithDecoding() throws {
        #expect(try LineFile(data: Data()).listFormat == .standard)
        #expect(try LineFile(data: Data([0xEF, 0xBB, 0xBF])).listFormat?.byteOrderMark == [0xEF, 0xBB, 0xBF])
        #expect(try LineFile(data: Data("a\nb\r\n".utf8)).listFormat?.lineEnding == .mixed)
        #expect(try LineFile(data: Data("a\u{0}b\n".utf8)).listFormat == nil)   // binary
        #expect(try LineFile(data: Data("\t\u{1B}[0m\u{0C}\n".utf8)).listFormat == .standard)
    }

    @Test func aCharacterCutByTheSampleIsNotInvalid() throws {
        // "é" is two bytes; put its first byte last in the first megabyte.
        let bytes = Array(repeating: UInt8(0x61), count: (1 << 20) - 1) + Array("é\n".utf8)
        #expect(try LineFile(data: Data(bytes)).listFormat == .standard)
        let bad = Array(repeating: UInt8(0x61), count: (1 << 20) - 1) + [0xE9, 0x0A]
        #expect(try LineFile(data: Data(bad)).listFormat == nil)
    }

    @Test func aCarriageReturnLastInTheSampleWithALineFeedNextIsACRLF() throws {
        let mb = 1 << 20
        let bytes = Array(repeating: UInt8(0x61), count: mb - 1) + Array("\r\nb\r\n".utf8)
        #expect(bytes[mb - 1] == 0x0D && bytes[mb] == 0x0A)
        #expect(try LineFile(data: Data(bytes)).listFormat?.lineEnding == .crlf)
        let bom: [UInt8] = [0xEF, 0xBB, 0xBF]
        #expect(try LineFile(data: Data(bom + bytes)).listFormat == TextFormat(encoding: .utf8, byteOrderMark: bom, lineEnding: .crlf))
    }

    @Test func scanningNotesTheLineEndingsAcrossChunks() throws {
        // The carriage return of the first ending is in the chunk before its line feed.
        var mixed = LineList(file: try LineFile(data: Data("a\r\nb\nc".utf8)))
        #expect(mixed.endings == [])
        mixed.scan(next: 2)
        mixed.scan(next: 1)
        #expect(mixed.endings == [.crlf])
        mixed.scanAll()
        #expect(mixed.endings == [.lf, .crlf] && !mixed.hasOneLineEnding)
        var crlf = LineList(file: try LineFile(data: Data("\u{FEFF}\r\na\r\n".utf8)))
        while crlf.scan(next: 1) {}
        #expect(crlf.endings == [.crlf] && crlf.hasOneLineEnding)
        var lf = LineList(file: try LineFile(data: Data("\na\n\n".utf8)))
        lf.scanAll()
        #expect(lf.endings == [.lf])
    }

    @Test func aListMadeWithoutItsEndingsWorksThemOut() throws {
        let file = try LineFile(data: Data("a\nb\r\n".utf8))
        let known = LineList(file: file, starts: [0, 2, 5])
        #expect(known.endings == nil && !known.hasOneLineEnding)
        var added = LineList(file: try LineFile(data: Data("a\nb\n".utf8)))
        added.add([2, 4], through: 4)
        #expect(added.endings == nil && added.hasOneLineEnding)
    }
}
