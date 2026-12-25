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
        let output = try LineFileWriter.write(list, edits: edits, to: url)
        let written = try Data(contentsOf: url)
        var scanned = LineList(file: try LineFile(data: written))
        scanned.scanAll()
        #expect(Array(scanned.starts) == Array(output.starts), "starts for \(changes)")
        #expect(output.size == written.count, "size for \(changes)")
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
        let output = try LineFileWriter.write(list, edits: edits, to: url)
        let elapsed = ContinuousClock.now - start
        print("Wrote \(data.count) bytes in \(elapsed)")
        #expect(output.starts.count == list.starts.count)
        #expect(output.size == data.count - list.text(ofLine: 1_000_000).utf8.count + 2)
        #expect(elapsed < .seconds(5))
    }

    @Test func emptyingALastLineWithoutABreakLeavesOneLineFewer() throws {
        let list = try lines(Array("a\nb".utf8))
        #expect(list.count == 2)
        var edits = LineEdits()
        edits.replace(line: 1, with: "", original: "b")
        let url = folder.appending(path: "empty-last.jsonl")
        let output = try LineFileWriter.write(list, edits: edits, to: url)
        let starts = output.starts
        let data = try Data(contentsOf: url)
        #expect(Array(data) == Array("a\n".utf8))
        #expect(Array(starts) == [0, 2])
        #expect(output.size == 2)
        let written = LineList(file: try LineFile(data: data), starts: starts)
        #expect(written.count == 1)
        var scanned = LineList(file: try LineFile(data: data))
        scanned.scanAll()
        #expect(Array(scanned.starts) == Array(starts))
    }

    /// A file just under 4 GB, mostly a hole, so it takes no room: a line that grows pushes the last line's start
    /// past what 4 bytes hold. The writer must throw before working out that start.
    @Test func growingAFileToFourGigabytesThrows() throws {
        let size = Int(UInt32.max) - 2
        let source = folder.appending(path: "huge.jsonl")
        FileManager.default.createFile(atPath: source.path, contents: Data("a\n".utf8))
        let handle = try FileHandle(forWritingTo: source)
        try handle.seek(toOffset: UInt64(size - 2))
        try handle.write(contentsOf: Data("\nb".utf8))
        try handle.close()
        let list = LineList(file: try LineFile(data: Data(contentsOf: source, options: .alwaysMapped)), starts: [0, 2, UInt32(size - 1)])
        #expect(list.count == 3)
        var edits = LineEdits()
        edits.replace(line: 0, with: "aaaaaaaa", original: "a")
        #expect(throws: LineFile.Failure.tooLarge) {
            try LineFileWriter.write(list, edits: edits, to: self.folder.appending(path: "out.jsonl"))
        }
    }

    /// Small random files and edits, checked against a simple writer: split the body into lines with their endings,
    /// put each line or its replacement back, then the ending.
    @Test func randomFilesMatchASimpleWriter() throws {
        for seed in [1, 2, 3, 4] as [UInt64] {
            var random = SplitMix(state: seed)
            for _ in 0..<50 {
                let bytes = randomFile(&random)
                let list = try lines(bytes)
                var edits = LineEdits()
                switch Int.random(in: 0..<6, using: &random) {
                case 0: break
                case 1:   // every line
                    for line in 0..<list.count {
                        edits.replace(line: line, with: randomText(&random), original: list.text(ofLine: line))
                    }
                case 2:   // the first line, and one past the end
                    edits.replace(line: 0, with: randomText(&random), original: list.count > 0 ? list.text(ofLine: 0) : "?")
                    edits.replace(line: list.count + Int.random(in: 0..<3, using: &random), with: "past", original: "?")
                default:
                    for _ in 0..<Int.random(in: 1...4, using: &random) {
                        let line = Int.random(in: 0...(list.count + 2), using: &random)
                        edits.replace(line: line, with: randomText(&random),
                                      original: line < list.count ? list.text(ofLine: line) : "?")
                    }
                }
                let url = folder.appending(path: "random.jsonl")
                let output = try LineFileWriter.write(list, edits: edits, to: url)
                let written = Array(try Data(contentsOf: url))
                let replaced = Dictionary(uniqueKeysWithValues: edits.changedLines.map { ($0, edits.replacement(ofLine: $0)!) })
                let expected = referenceWrite(bytes, replaced)
                #expect(written == expected, "seed \(seed): \(bytes) with \(replaced)")
                #expect(output.size == expected.count, "seed \(seed): \(bytes) with \(replaced)")
                var scanned = LineList(file: try LineFile(data: Data(expected)))
                scanned.scanAll()
                #expect(Array(output.starts) == Array(scanned.starts), "seed \(seed): \(bytes) with \(replaced)")
            }
        }
    }

    func randomFile(_ random: inout SplitMix) -> [UInt8] {
        switch Int.random(in: 0..<12, using: &random) {
        case 0: return []
        case 1: return [0xEF, 0xBB, 0xBF]
        default: break
        }
        // Letters, LF, lone CR, CRLF, two-byte UTF-8, invalid bytes, a cut character, blank lines.
        let pieces: [[UInt8]] = [[0x61], [0x62], [0x0A], [0x0D], [0x0D, 0x0A], [0xC3, 0xA9], [0xFF], [0xC3],
                                 [0x7B, 0x7D], [0x0A, 0x0A]]
        var bytes: [UInt8] = Int.random(in: 0..<4, using: &random) == 0 ? [0xEF, 0xBB, 0xBF] : []
        for _ in 0..<Int.random(in: 1..<30, using: &random) { bytes += pieces.randomElement(using: &random)! }
        if Int.random(in: 0..<5, using: &random) == 0 { bytes.append(0x0D) }   // a carriage return last
        return bytes
    }

    /// No line feed and no carriage return last, as `LineEdits` asks; a carriage return inside is fine.
    func randomText(_ random: inout SplitMix) -> String {
        let pieces = ["x", "é", "\r", "{}", "", "ß", "🙂", " "]
        var text = (0..<Int.random(in: 0..<5, using: &random)).map { _ in pieces.randomElement(using: &random)! }.joined()
        while text.utf8.last == 0x0D { text.removeLast() }
        return text
    }

    func referenceWrite(_ bytes: [UInt8], _ edits: [Int: String]) -> [UInt8] {
        let bom = bytes.starts(with: [0xEF, 0xBB, 0xBF]) ? 3 : 0
        var out = Array(bytes[0..<bom])
        var lines: [(text: [UInt8], ending: [UInt8])] = []
        var line: [UInt8] = []
        for byte in bytes[bom...] {
            if byte == 0x0A {
                if line.last == 0x0D { line.removeLast(); lines.append((line, [0x0D, 0x0A])) } else { lines.append((line, [0x0A])) }
                line = []
            } else {
                line.append(byte)
            }
        }
        if !line.isEmpty { lines.append((line, [])) }
        for (index, line) in lines.enumerated() {
            out += edits[index].map { Array($0.utf8) } ?? line.text
            out += line.ending
        }
        return out
    }
}

/// A seeded random number generator, so a failure can be repeated.
struct SplitMix: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
}
