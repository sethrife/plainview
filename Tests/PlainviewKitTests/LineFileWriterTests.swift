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
        #expect(output.endings == scanned.endings, "endings for \(changes)")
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

    @Test func emptyingALastLineWithoutABreakKeepsItAsAnEmptyLine() throws {
        let list = try lines(Array("a\nb".utf8))
        #expect(list.count == 2)
        var edits = LineEdits()
        edits.replace(line: 1, with: "", original: "b")
        let url = folder.appending(path: "empty-last.jsonl")
        let output = try LineFileWriter.write(list, edits: edits, to: url)
        let starts = output.starts
        let data = try Data(contentsOf: url)
        // Without a line ending it would be no line at all: it gets the file's.
        #expect(Array(data) == Array("a\n\n".utf8))
        #expect(Array(starts) == [0, 2, 3])
        #expect(output.size == 3)
        let written = LineList(file: try LineFile(data: data), starts: starts)
        #expect(written.count == 2)
        #expect(written.text(ofLine: 1) == "")
        var scanned = LineList(file: try LineFile(data: data))
        scanned.scanAll()
        #expect(Array(scanned.starts) == Array(starts))
        // The file's ending, CRLF here.
        let crlf = try lines(Array("a\r\nb".utf8))
        var emptied = LineEdits()
        emptied.replace(line: 1, with: "", original: "b")
        #expect(try self.written(crlf, emptied) == "a\r\n\r\n")
        // The same for a line of another file.
        let other = try lines(Array("x\ny".utf8))
        var another = LineEdits.lines(of: other, replacing: list)
        another.replace(line: 1, with: "", original: "y")
        #expect(try self.written(list, another) == "x\n\n")
    }

    /// Writes and reads back, checking the starts returned are the ones a scan finds.
    func written(_ list: LineList, _ edits: LineEdits) throws -> String {
        let url = folder.appending(path: "\(UUID().uuidString).jsonl")
        let output = try LineFileWriter.write(list, edits: edits, to: url)
        let data = try Data(contentsOf: url)
        var scanned = LineList(file: try LineFile(data: data))
        scanned.scanAll()
        #expect(output.starts == scanned.starts)
        #expect(output.endings == scanned.endings)
        #expect(output.size == data.count)
        return String(decoding: data, as: UTF8.self)
    }

    @Test func deletedLinesAreLeftOut() throws {
        let list = try lines(Array("a\r\nb\r\nc\r\n".utf8))
        var edits = LineEdits()
        edits.delete(1..<2)
        #expect(try written(list, edits) == "a\r\nc\r\n")
    }

    @Test func addedLinesGetTheFilesLineEnding() throws {
        let list = try lines(Array("a\r\nb\r\n".utf8))
        var edits = LineEdits()
        edits.insert(["x"], at: 1)
        #expect(try written(list, edits) == "a\r\nx\r\nb\r\n")
    }

    @Test func aLineAddedAfterALastLineWithoutABreakGetsOne() throws {
        let list = try lines(Array("a\nb".utf8))
        var edits = LineEdits()
        edits.insert(["x"], at: 2)
        #expect(try written(list, edits) == "a\nb\nx\n")
    }

    @Test func movingALastLineWithoutABreakGivesItOne() throws {
        let list = try lines(Array("a\nb".utf8))
        var edits = LineEdits()
        edits.delete(0..<1)
        edits.insert(["a"], at: 1)
        #expect(try written(list, edits) == "b\na\n")
    }

    @Test func linesOfAnotherFileAreCopied() throws {
        let list = try lines(Array("\u{FEFF}a\nb\n".utf8))
        let other = try lines(Array("x\r\ny".utf8))
        #expect(try written(list, LineEdits.lines(of: other, replacing: list)) == "\u{FEFF}x\r\ny")
    }

    @Test func anOpenLastLineEndingInACarriageReturnKeepsIt() throws {
        let list = try lines(Array("a\nx\r".utf8))
        var edits = LineEdits()
        edits.insert(["y"], at: 2)
        let text = try written(list, edits)
        #expect(text == "a\nx\r\r\ny\n")
        let back = try lines(Array(text.utf8))
        #expect(back.text(ofLine: 1) == "x\r")
    }

    @Test func aReplacedLastLineEndingInACarriageReturnKeepsIt() throws {
        let list = try lines(Array("a\nb".utf8))
        var edits = LineEdits()
        edits.replace(line: 1, with: "x\r", original: "b", mayEndInCR: list.keepsCarriageReturn(ofLine: 1))
        edits.insert(["y"], at: 2)
        let text = try written(list, edits)
        #expect(text == "a\nx\r\r\ny\n")
        let back = try lines(Array(text.utf8))
        #expect(back.text(ofLine: 1) == "x\r")
    }

    @Test func aSetLineEndingInACarriageReturnKeepsItBeforeAnLF() throws {
        let list = try lines(Array("\n\n\n\n".utf8))
        var edits = LineEdits()
        edits.set(line: 0, to: "x\r")
        let text = try written(list, edits)
        #expect(text == "x\r\r\n\n\n\n")
        #expect(try lines(Array(text.utf8)).text(ofLine: 0) == "x\r")
    }

    /// About 20 MB with a long line added, lines deleted and added close together, and a line replaced: runs copied
    /// straight from the map, longer than the buffer, between small pieces gathered in it, checked byte for byte.
    @Test func aLargeFileWithLinesDeletedAndAddedIsWrittenExactly() throws {
        var data = Data(capacity: 21_000_000)
        for n in 0..<250_000 {
            data.append(contentsOf: Array("{\"id\":\(n),\"note\":\"\(String(repeating: "z", count: n % 97))\"}\n".utf8))
        }
        var list = LineList(file: try LineFile(data: data))
        list.scanAll()
        let long = String(repeating: "L", count: 1_500_000)
        func range(_ lines: Range<Int>) -> Range<Int> { Int(list.starts[lines.lowerBound])..<Int(list.starts[lines.upperBound]) }
        // Last line first, so each line number is still the file's.
        var edits = LineEdits()
        var expected = data
        edits.replace(line: 200_000, with: "{}", original: list.text(ofLine: 200_000))
        expected.replaceSubrange(range(200_000..<200_001), with: Data("{}\n".utf8))
        edits.insert([long], at: 150_000)
        expected.replaceSubrange(range(150_000..<150_000), with: Data((long + "\n").utf8))
        edits.delete(100_005..<100_010)
        expected.removeSubrange(range(100_005..<100_010))
        edits.insert(["{\"new\":1}", "{\"new\":2}"], at: 100_000)
        expected.replaceSubrange(range(100_000..<100_000), with: Data("{\"new\":1}\n{\"new\":2}\n".utf8))
        let url = folder.appending(path: "large-edited.jsonl")
        let output = try LineFileWriter.write(list, edits: edits, to: url)
        let written = try Data(contentsOf: url)
        #expect(written == expected)
        #expect(output.size == expected.count)
        var scanned = LineList(file: try LineFile(data: written))
        scanned.scanAll()
        #expect(output.starts == scanned.starts)
    }

    @Test func deletingEveryLineLeavesTheByteOrderMark() throws {
        let list = try lines(Array("\u{FEFF}a\nb\n".utf8))
        var edits = LineEdits()
        edits.delete(0..<2)
        #expect(try written(list, edits) == "\u{FEFF}")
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

    /// Small random files and edits, lines replaced, deleted and added, and every line read from another file,
    /// checked against a simple writer: split the body into lines with their endings, keep the document as a list of
    /// those lines and new text, and write each with the ending the writer's rules give it. Also checked without those
    /// rules: the file written reads back as the document's lines.
    @Test func randomFilesMatchASimpleWriter() throws {
        for seed in [1, 2, 3, 4, 5, 6] as [UInt64] {
            var random = SplitMix(state: seed)
            for _ in 0..<50 {
                let bytes = randomFile(&random)
                let list = try lines(bytes)
                let file = referenceLines(bytes)
                #expect(file.count == list.count, "seed \(seed): \(bytes)")
                /// The lines a line of the document can read: the file's, then another file's.
                var pool = file
                var edits = LineEdits()
                var document: [ReferenceLine] = file.indices.map { .file($0) }
                var done: [String] = []
                if Int.random(in: 0..<5, using: &random) == 0 {
                    let otherBytes = randomFile(&random)
                    let other = try lines(otherBytes)
                    edits = LineEdits.lines(of: other, replacing: list)
                    document = other.count == 0 ? [] : (file.count..<file.count + other.count).map { .file($0) }
                    pool += referenceLines(otherBytes)
                    done.append("lines of \(otherBytes)")
                }
                /// Replaces a line, as `Document.replaceLine` does: a carriage return last is kept where the ending of
                /// the line it replaced allows, and the line's original text puts that line back.
                func replace(_ line: Int, with text: String) {
                    var text = text
                    let keepsCR = edits.origin(ofLine: line).map { origin in
                        let (list, at) = origin.place(in: list)
                        return list.keepsCarriageReturn(ofLine: at)
                    } ?? false
                    if !keepsCR { text = withoutCR(text) }
                    edits.replace(line: line, with: text, original: edits.original(ofLine: line, in: list), mayEndInCR: keepsCR)
                    let origin: Int? = switch document[line] {
                    case .file(let index): index
                    case .text(_, let origin): origin
                    }
                    if let origin, text == String(decoding: pool[origin].text, as: UTF8.self) {
                        document[line] = .file(origin)
                    } else {
                        document[line] = .text(text, origin: origin)
                    }
                    done.append("replace \(line) with \(text.debugDescription)")
                }
                /// Sets a line's text, which may end in a carriage return, as a save sets an expanded record's line.
                func set(_ line: Int, to text: String) {
                    edits.set(line: line, to: text)
                    let origin: Int? = switch document[line] {
                    case .file(let index): index
                    case .text(_, let origin): origin
                    }
                    document[line] = .text(text, origin: origin)
                    done.append("set \(line) to \(text.debugDescription)")
                }
                switch Int.random(in: 0..<6, using: &random) {
                case 0: break
                case 1:   // every line
                    for line in 0..<document.count { replace(line, with: randomText(&random)) }
                default:
                    for _ in 0..<Int.random(in: 1...4, using: &random) {
                        switch Int.random(in: 0..<4, using: &random) {
                        case 3 where !document.isEmpty:
                            set(Int.random(in: 0..<document.count, using: &random), to: randomText(&random) + "\r")
                        case 0 where !document.isEmpty:
                            replace(Int.random(in: 0..<document.count, using: &random), with: randomText(&random))
                        case 1 where !document.isEmpty:
                            let start = Int.random(in: 0..<document.count, using: &random)
                            let end = Int.random(in: start...min(document.count, start + 3), using: &random)
                            edits.delete(start..<end)
                            document.removeSubrange(start..<end)
                            done.append("delete \(start..<end)")
                        default:
                            let at = Int.random(in: 0...document.count, using: &random)
                            let texts = (0..<Int.random(in: 1...3, using: &random)).map { _ in withoutCR(randomText(&random)) }
                            edits.insert(texts, at: at)
                            document.insert(contentsOf: texts.map { .text($0, origin: nil) }, at: at)
                            done.append("insert \(texts) at \(at)")
                        }
                    }
                }
                let context = "seed \(seed): \(bytes) with \(done)"
                #expect(edits.count(in: list) == document.count, "\(context)")
                let url = folder.appending(path: "random.jsonl")
                let output = try LineFileWriter.write(list, edits: edits, to: url)
                let written = Array(try Data(contentsOf: url))
                let expected = referenceWrite(bytes, pool, document)
                #expect(written == expected, "\(context)")
                #expect(output.size == expected.count, "\(context)")
                var scanned = LineList(file: try LineFile(data: Data(written)))
                scanned.scanAll()
                #expect(Array(output.starts) == Array(scanned.starts), "\(context)")
                #expect(output.endings == scanned.endings, "\(context)")
                // Read back, the lines are the document's.
                let texts = document.map { line in
                    switch line {
                    case .file(let index): String(decoding: pool[index].text, as: UTF8.self)
                    case .text(let text, _): text
                    }
                }
                #expect((0..<scanned.count).map { scanned.text(ofLine: $0) } == texts, "\(context)")
            }
        }
    }

    /// A line of the reference document: a line of a file, or new text and the line it replaced, if any.
    enum ReferenceLine {
        case file(Int)
        case text(String, origin: Int?)
    }

    /// The body's lines with their endings: `\n`, `\r\n`, or none for a last line without a break.
    func referenceLines(_ bytes: [UInt8]) -> [(text: [UInt8], ending: [UInt8])] {
        let bom = bytes.starts(with: [0xEF, 0xBB, 0xBF]) ? 3 : 0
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
        return lines
    }

    /// Lines of a file keep their ending and replaced lines get the ending of the line they replaced, both from
    /// `pool`. A line left without one gets the file's ending (the first line's, or LF) when a line follows it, and so
    /// do added text and empty text last, which would otherwise be no line at all; CRLF where the line ends in a
    /// carriage return, which then reads back as part of it, and the same in place of a replaced line's ending.
    func referenceWrite(_ bytes: [UInt8], _ pool: [(text: [UInt8], ending: [UInt8])], _ document: [ReferenceLine]) -> [UInt8] {
        let bom = bytes.starts(with: [0xEF, 0xBB, 0xBF]) ? 3 : 0
        let file = referenceLines(bytes)
        let ending: [UInt8] = file.first?.ending == [0x0D, 0x0A] ? [0x0D, 0x0A] : [0x0A]
        var out = Array(bytes[0..<bom])
        var isOpen = false
        var isNew = false
        var endsInCR = false
        func endLine() { out += endsInCR ? [0x0D, 0x0A] : ending }
        for line in document {
            if isOpen { endLine() }
            let text: [UInt8]
            let own: [UInt8]
            switch line {
            case .file(let index):
                (text, own) = pool[index]
                isNew = false
            case .text(let new, let origin):
                text = Array(new.utf8)
                own = origin.map { pool[$0].ending } ?? []
                isNew = origin == nil || new.isEmpty
            }
            out += text
            out += !own.isEmpty && text.last == 0x0D ? [0x0D, 0x0A] : own
            isOpen = own.isEmpty
            endsInCR = text.last == 0x0D
        }
        if isOpen, isNew { endLine() }
        return out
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

    /// No line feed; it may end in a carriage return, which only some lines keep (`withoutCR(_:)`).
    func randomText(_ random: inout SplitMix) -> String {
        let pieces = ["x", "é", "\r", "{}", "", "ß", "🙂", " "]
        return (0..<Int.random(in: 0..<5, using: &random)).map { _ in pieces.randomElement(using: &random)! }.joined()
    }

    /// Without carriage returns last, as `LineEdits` asks of an added line and most replaced ones.
    func withoutCR(_ text: String) -> String {
        var text = text
        while text.utf8.last == 0x0D { text.removeLast() }
        return text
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

extension LineFileWriterTests {
    @Test func theNewFilesLineEndingsAreKnownWithoutAScan() throws {
        // Copied lines bring theirs, only the ones copied; new and changed lines the ones written for them.
        let mixed = try lines(Array("a\r\nb\nc\n".utf8))
        var edits = LineEdits()
        edits.delete(0..<1)
        let url = folder.appending(path: "\(UUID().uuidString).jsonl")
        let output = try LineFileWriter.write(mixed, edits: edits, to: url)
        #expect(output.endings == [.lf])
        let saved = LineList(file: try LineFile(cloneOf: url), starts: output.starts, endings: output.endings)
        #expect(saved.endings == [.lf] && saved.hasOneLineEnding)
        #expect(try write("a\r\nb", [1: "y"]) == "a\r\ny")
    }
}
