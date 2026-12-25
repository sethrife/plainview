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
        var lines = LineList(file: try LineFile(contentsOf: url))
        lines.scanAll()
        #expect(rows(lines) == ["{}", "[]"])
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
