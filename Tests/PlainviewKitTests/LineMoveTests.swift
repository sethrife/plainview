import Foundation
import Testing
@testable import PlainviewKit

struct LineMoveTests {
    @Test func removedLinesGoAndLaterOnesMoveUp() {
        let move = LineMove(removed: [2..<4, 6..<7])
        #expect([0, 1, 2, 3, 4, 5, 6, 7].map(move.line(for:)) == [0, 1, nil, nil, 2, 3, nil, 4])
    }

    @Test func addedLinesPushLaterOnesDown() {
        let move = LineMove(inserted: [1..<3, 5..<6])
        // After: 0, new, new, 1, 2, new, 3
        #expect([0, 1, 2, 3].map(move.line(for:)) == [0, 3, 4, 6])
    }

    @Test func theInverseUndoesIt() {
        let move = LineMove(removed: [1..<2], inserted: [3..<5])
        for line in 0..<8 {
            guard let moved = move.line(for: line) else { continue }
            #expect(move.inverse.line(for: moved) == line)
        }
    }

    @Test func problemsMoveAndThoseOnRemovedLinesAreCounted() {
        func problem(_ line: Int, _ severity: Diagnostic.Severity) -> LineProblem {
            LineProblem(line: line, diagnostic: Diagnostic(range: NSRange(), severity: severity, message: "Line \(line + 1): x"))
        }
        let moved = LineMove(removed: [1..<3]).move([problem(0, .error), problem(1, .error), problem(2, .warning), problem(5, .warning)])
        #expect(moved.problems.map(\.line) == [0, 3])
        #expect(moved.problems[1].diagnostic.message == "Line 4: x")
        #expect(moved.errors == 1 && moved.warnings == 1)
    }

    @Test func rangesThatTouchMoveLinesAsOneRange() {
        let apart = LineMove(removed: [1..<2, 2..<4], inserted: [1..<3, 3..<4])
        let joined = LineMove(removed: [1..<4], inserted: [1..<4])
        #expect((0..<10).map(apart.line(for:)) == (0..<10).map(joined.line(for:)))
        #expect((0..<10).map(apart.inverse.line(for:)) == (0..<10).map(joined.inverse.line(for:)))
        #expect([0, 1, 4, 5].map(apart.line(for:)) == [0, nil, 4, 5])
    }

    /// Lines removed and added at random, against a list of lines changed the same way.
    @Test func manyRangesMoveLinesAsTheListDoes() {
        var generator = SystemRandomNumberGenerator()
        for _ in 0..<200 {
            let count = Int.random(in: 0..<60, using: &generator)
            var removed: [Range<Int>] = []
            var line = 0
            while line < count {
                line += Int.random(in: 0...4, using: &generator)
                let end = min(count, line + Int.random(in: 0...3, using: &generator))
                if line < end { removed.append(line..<end) }
                line = end + Int.random(in: 0...1, using: &generator)   // sometimes touching
            }
            // Each line is its old number; added lines are nil.
            var after: [Int?] = Array(0..<count).filter { old in !removed.contains { $0.contains(old) } }
            var inserted: [Range<Int>] = []
            var at = 0
            while at <= after.count {
                at += Int.random(in: 0...4, using: &generator)
                guard at <= after.count else { break }
                let added = Int.random(in: 0...3, using: &generator)
                after.insert(contentsOf: Array(repeating: nil, count: added), at: at)
                if added > 0 { inserted.append(at..<at + added) }
                at += added + Int.random(in: 0...1, using: &generator)
            }
            let move = LineMove(removed: removed, inserted: inserted)
            for old in 0..<count {
                #expect(move.line(for: old) == after.firstIndex(of: old), "\(removed) \(inserted) line \(old)")
            }
            for new in after.indices {
                #expect(move.inverse.line(for: new) == after[new], "\(removed) \(inserted) line \(new)")
            }
        }
    }
}

/// Moving problems in row mode (`LineMove.move(_:from:to:)`) against file lines worked out again from the documents.
struct RowModeMoveFuzzTests {
    /// A seeded generator, so a failure repeats.
    struct Generator {
        var state: UInt64
        mutating func next(_ bound: Int) -> Int {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return Int((state >> 33) % UInt64(bound))
        }
    }

    /// A row for `BackslashScanner`: up to two line breaks, `\n` or `\r\n`, each after a backslash.
    func row(_ generator: inout Generator) -> String {
        var text = "r\(generator.next(100))"
        for _ in 0..<generator.next(3) { text += "\\" + (generator.next(2) == 0 ? "\n" : "\r\n") + "x\(generator.next(10))" }
        return text
    }

    @Test func movedProblemsNameTheFileLinesOfTheDocumentAfter() throws {
        var generator = Generator(state: 12345)
        for _ in 0..<400 {
            let count = 1 + generator.next(12)
            let text = (0..<count).map { _ in row(&generator) }.joined(separator: "\n") + (generator.next(2) == 0 ? "\n" : "")
            var list = LineList(file: try LineFile(data: Data(text.utf8)), scanner: BackslashScanner())
            list.scanAll()
            var edits = LineEdits()
            for _ in 0..<generator.next(3) where list.count > 0 {
                edits.set(line: generator.next(list.count), to: row(&generator), mayHoldLineBreaks: true)
            }
            let beforeDocument = LineDocument(lines: list, edits: edits)
            let before = FileLineIndex(beforeDocument)
            let rows = edits.count(in: list)
            // One problem per row, `offsets[row]` line breaks into it.
            var offsets: [Int] = []
            var problems: [LineProblem] = []
            for row in 0..<rows {
                let offset = generator.next(LineBreakCount.in(beforeDocument.text(ofLine: row)) + 1)
                offsets.append(offset)
                #expect(before.fileLine(ofLine: row) == beforeDocument.fileLine(ofLine: row))
                problems.append(LineProblem(line: row, diagnostic: Diagnostic(range: NSRange(), severity: .warning,
                    message: "Line \(before.fileLine(ofLine: row) + offset + 1): P\(row)")))
            }
            // One range removed and one added.
            var removed: [Range<Int>] = []
            if rows > 0, generator.next(3) > 0 {
                let start = generator.next(rows)
                removed = [start..<start + 1 + generator.next(rows - start)]
            }
            var after = edits
            for range in removed.reversed() { after.delete(range) }
            var inserted: [Range<Int>] = []
            if generator.next(3) > 0 {
                let at = generator.next(after.count(in: list) + 1)
                let added = 1 + generator.next(3)
                inserted = [at..<at + added]
                after.insert((0..<added).map { _ in row(&generator) }, at: at, mayHoldLineBreaks: true)
            }
            let afterDocument = LineDocument(lines: list, edits: after)
            let afterIndex = FileLineIndex(afterDocument)
            let move = LineMove(removed: removed, inserted: inserted)
            for problem in move.move(problems, from: before, to: afterIndex).problems {
                let name = try #require(problem.diagnostic.message.split(separator: "P").last)
                let old = try #require(Int(name))
                #expect(move.line(for: old) == problem.line)
                let fileLine = afterDocument.fileLine(ofLine: problem.line)
                #expect(afterIndex.fileLine(ofLine: problem.line) == fileLine)
                #expect(problem.diagnostic.message == "Line \(fileLine + offsets[old] + 1): P\(old)",
                        "\(text.debugDescription) removed \(removed) inserted \(inserted)")
                #expect(afterIndex.line(containingFileLine: fileLine + offsets[old]) == problem.line)
            }
        }
    }
}
