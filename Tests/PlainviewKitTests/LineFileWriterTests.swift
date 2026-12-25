import Foundation
import Testing
@testable import PlainviewKit

final class LineFileWriterTests {
    let folder = FileManager.default.temporaryDirectory.appending(path: "writer-\(UUID().uuidString)")

    init() throws { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }

    deinit { try? FileManager.default.removeItem(at: folder) }

    func lines(_ bytes: [UInt8]) throws -> LineList {
        var lines = LineList(file: try LineFile(data: Data(bytes)))
        lines.scanAll()
        return lines
    }

    /// Writes, then checks the bytes and that the returned starts match a fresh scan of the new file.
    func write(_ bytes: [UInt8], _ changes: [Int: String]) throws -> [UInt8] {
        let list = try lines(bytes)
        var edits = LineEdits()
        for (line, text) in changes { edits.replace(line: line, with: text, original: list.text(ofLine: line)) }
        let url = folder.appending(path: "\(UUID().uuidString).jsonl")
        let starts = try LineFileWriter.write(list, edits: edits, to: url)
        let written = try Data(contentsOf: url)
        var scanned = LineList(file: try LineFile(data: written))
        scanned.scanAll()
        #expect(Array(scanned.starts) == Array(starts), "starts for \(changes)")
        return Array(written)
    }

    func write(_ text: String, _ changes: [Int: String]) throws -> String {
        String(decoding: try write(Array(text.utf8), changes), as: UTF8.self)
    }

    @Test func unchangedFilesAreCopiedExactly() throws {
        #expect(try write("a\nb\r\nc", [:]) == "a\nb\r\nc")
    }

    @Test func changedLinesKeepTheirLineEnding() throws {
        #expect(try write("a\r\nb\r\nc\r\n", [1: "BB"]) == "a\r\nBB\r\nc\r\n")
        #expect(try write("a\nb\nc\n", [0: "", 2: "CCC"]) == "\nb\nCCC\n")
    }

    @Test func aLastLineWithoutABreakStaysWithoutOne() throws {
        #expect(try write("a\nb", [1: "bee"]) == "a\nbee")
    }

    @Test func theByteOrderMarkIsKept() throws {
        let bom: [UInt8] = [0xEF, 0xBB, 0xBF]
        #expect(try write(bom + Array("x\ny\n".utf8), [0: "é"]) == bom + Array("é\ny\n".utf8))
    }

    @Test func linesThatGrowOrShrinkMoveTheOthers() throws {
        let text = (0..<200).map { "{\"n\":\($0)}" }.joined(separator: "\n") + "\n"
        let out = try write(text, [3: String(repeating: "x", count: 500), 100: "", 199: "{}"])
        let rows = out.split(separator: "\n", omittingEmptySubsequences: false)
        #expect(rows[3] == Substring(String(repeating: "x", count: 500)))
        #expect(rows[100] == "")
        #expect(rows[199] == "{}")
        #expect(rows[150] == "{\"n\":150}")
    }

    @Test func invalidUTF8InUnchangedLinesIsCopied() throws {
        let bytes: [UInt8] = Array("a\n".utf8) + [0xFF, 0xFE, 0x0A] + Array("c\n".utf8)
        #expect(try write(bytes, [2: "C"]) == Array("a\n".utf8) + [0xFF, 0xFE, 0x0A] + Array("C\n".utf8))
    }

    @Test func savingOneLineOfALargeFileIsFast() throws {
        let line = Array(#"{"id":12345,"name":"Ada Lovelace","tags":["x","y"],"note":"nothing to see here"}"#.utf8) + [0x0A]
        var data = Data(capacity: line.count * 2_000_000)
        for _ in 0..<2_000_000 { data.append(contentsOf: line) }   // about 170 MB
        var list = LineList(file: try LineFile(data: data))
        list.scanAll()
        var edits = LineEdits()
        edits.replace(line: 1_000_000, with: "{}", original: list.text(ofLine: 1_000_000))
        let url = folder.appending(path: "big.jsonl")
        let start = ContinuousClock.now
        let starts = try LineFileWriter.write(list, edits: edits, to: url)
        let elapsed = ContinuousClock.now - start
        print("Wrote \(data.count) bytes in \(elapsed)")
        #expect(starts.count == list.starts.count)
        #expect(elapsed < .seconds(5))
    }
}
