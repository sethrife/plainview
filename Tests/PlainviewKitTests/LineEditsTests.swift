import Foundation
import Testing
@testable import PlainviewKit

struct LineEditsTests {
    func lines(_ text: String) throws -> LineList {
        var lines = LineList(file: try LineFile(data: Data(text.utf8)))
        lines.scanAll()
        return lines
    }

    func texts(_ edits: LineEdits, _ file: LineList) -> [String] {
        (0..<edits.count(in: file)).map { edits.text(ofLine: $0, in: file) }
    }

    @Test func deletingLinesMovesTheRestUp() throws {
        let file = try lines("a\nb\nc\nd\n")
        var edits = LineEdits()
        edits.delete(1..<3)
        #expect(texts(edits, file) == ["a", "d"])
        #expect(edits.baseLine(ofLine: 1) == 3)
        #expect(edits.line(ofBaseLine: 3) == 1)
        #expect(edits.line(ofBaseLine: 1) == nil)
        #expect(edits.changedLines.isEmpty)
        #expect(!edits.isEmpty)
    }

    @Test func addedLinesAreNewText() throws {
        let file = try lines("a\nb\n")
        var edits = LineEdits()
        edits.insert(["x", "y"], at: 1)
        #expect(texts(edits, file) == ["a", "x", "y", "b"])
        #expect(edits.changedLines == [1, 2])
        #expect(edits.baseLine(ofLine: 3) == 1)
        #expect(edits.origin(ofLine: 1) == nil)
        edits.insert(["z"], at: edits.count(in: file))
        #expect(texts(edits, file) == ["a", "x", "y", "b", "z"])
    }

    @Test func deletingWhatWasAddedLeavesNoChange() throws {
        let file = try lines("a\nb\n")
        var edits = LineEdits()
        edits.insert(["x"], at: 1)
        edits.delete(1..<2)
        #expect(edits.isEmpty)
        #expect(texts(edits, file) == ["a", "b"])
    }

    @Test func aReplacedLineAfterADeleteGoesBackToItsOwnText() throws {
        let file = try lines("a\nb\nc\n")
        var edits = LineEdits()
        edits.delete(0..<1)
        edits.replace(line: 0, with: "B", original: "b")
        #expect(texts(edits, file) == ["B", "c"])
        #expect(edits.origin(ofLine: 0) == 1)
        #expect(edits.original(ofLine: 0, in: file) == "b")
        edits.replace(line: 0, with: "b", original: "b")
        #expect(edits.changedLines.isEmpty)
        #expect(texts(edits, file) == ["b", "c"])
    }

    @Test func linesBeyondTheScanFollowTheChanges() throws {
        var file = LineList(file: try LineFile(data: Data("a\nb\nc\nd\n".utf8)))
        file.scan(next: 4)   // "a\nb\n"
        var edits = LineEdits()
        edits.replace(line: 1, with: "B", original: "b")
        #expect(edits.count(in: file) == 2)
        file.scanAll()
        #expect(texts(edits, file) == ["a", "B", "c", "d"])
    }

    @Test func anAbsoluteValueReadsTheSameAfterTheFileIsReplaced() throws {
        let old = try lines("a\nb\nc\n")
        var edits = LineEdits()
        edits.delete(0..<1)
        edits.replace(line: 1, with: "C", original: "c")
        let kept = edits.absolute(in: old)
        let new = try lines("b\nC\n")
        #expect(texts(kept.relative(to: new), new) == ["b", "C"])
        // Back on the same file it reads the same, line 0 from the file again.
        let back = kept.relative(to: old)
        #expect(texts(back, old) == ["b", "C"])
        #expect(back.baseLine(ofLine: 0) == 1 && back.changedLines == [1])
        // With no change, it is no change again.
        #expect(LineEdits().absolute(in: old).relative(to: old).isEmpty)
    }

    @Test func allLinesCanComeFromAnotherFile() throws {
        let file = try lines("a\nb\n")
        let other = try lines("x\ny\nz\n")
        let edits = LineEdits.lines(of: other, replacing: file)
        #expect(texts(edits, file) == ["x", "y", "z"])
        #expect(edits.changedLines.isEmpty)
        #expect(edits.place(ofLine: 2, in: file)?.line == 2)
    }

    @Test func changesLeftAfterASaveLineUpWithTheNewFile() throws {
        let old = try lines("a\nb\nc\nd\n")
        var written = LineEdits()
        written.delete(0..<1)
        written.replace(line: 0, with: "B", original: "b")
        // Changed during the save: another line, and one the save wrote, back.
        var now = written
        now.replace(line: 2, with: "D", original: "d")
        now.replace(line: 0, with: "b", original: "b")
        let new = try lines("B\nc\nd\n")
        let left = now.left(afterWriting: written, over: old, to: new)
        #expect(texts(left, new) == ["b", "c", "D"])
        #expect(left.changedLines == [0, 2])
        // A line the save wrote, changed again during it to other text, keeps that text.
        var again = written
        again.replace(line: 0, with: "Z", original: "b")
        let changed = again.left(afterWriting: written, over: old, to: new)
        #expect(texts(changed, new) == ["Z", "c", "d"])
        #expect(changed.changedLines == [0])
        // Nothing changed during the save leaves nothing.
        #expect(written.left(afterWriting: written, over: old, to: new).isEmpty)
    }

    @Test func linesUnchangedDuringASaveAreAsItWroteThem() throws {
        // The save wrote an expanded record's line over line 1, which the document's changes hold as "x" or as the file.
        let old = try lines("a\nb\n")
        let new = try lines("a\nrecord\n")
        var written = LineEdits()
        written.replace(line: 1, with: "x", original: "b")
        #expect(written.left(afterWriting: written, over: old, to: new).isEmpty)
        // A line changed during the save is kept beside it.
        var now = written
        now.replace(line: 0, with: "A", original: "a")
        let left = now.left(afterWriting: written, over: old, to: new)
        #expect(texts(left, new) == ["A", "record"])
        #expect(left.changedLines == [0])
    }

    @Test func segmentsCoverTheDocumentInOrder() throws {
        let file = try lines("a\nb\nc\n")
        var edits = LineEdits()
        edits.replace(line: 1, with: "B", original: "b")
        let segments = edits.segments(in: file)
        #expect(segments.count == 3)
        guard case .lines(_, let first) = segments[0], case .text("B", origin: 1?) = segments[1],
              case .lines(_, let last) = segments[2] else { Issue.record("Wrong segments"); return }
        #expect(first == 0..<1 && last == 2..<3)
        #expect(edits.segments(in: file, for: 1..<3).count == 2)
        // A range after the first segment's end.
        let after = edits.segments(in: file, for: 2..<3)
        #expect(after.count == 1)
        if case .lines(_, let range)? = after.first { #expect(range == 2..<3) } else { Issue.record("Wrong segment") }
        #expect(edits.segments(in: file, for: 1..<1).isEmpty)
        #expect(edits.segments(in: file, for: 3..<3).isEmpty)
    }

    @Test func rowsReadThroughEdits() throws {
        let file = try lines("a\nb\nc\n")
        var edits = LineEdits()
        #expect(edits.isEmpty)
        edits.replace(line: 1, with: "B", original: "b")
        #expect(edits.text(ofLine: 1, in: file) == "B")
        #expect(edits.text(ofLine: 2, in: file) == "c")
        #expect(edits.isChanged(1) && !edits.isChanged(0))
        #expect(edits.changedLines == [1])
    }

    @Test func goingBackToTheOriginalRemovesTheChange() throws {
        var edits = LineEdits()
        edits.replace(line: 0, with: "x", original: "a")
        edits.replace(line: 0, with: "a", original: "a")
        #expect(edits.isEmpty)
    }

    @Test func aChangeCanBeRemoved() throws {
        var edits = LineEdits()
        edits.replace(line: 0, with: "x", original: "a")
        edits.set(line: 2, to: "c")
        edits.removeChange(line: 0)
        edits.removeChange(line: 2)
        edits.removeChange(line: 5)   // nothing to remove
        #expect(edits.isEmpty)
    }

    @Test func setRecordsTextEqualToTheFile() {
        var edits = LineEdits()
        edits.set(line: 3, to: "same")
        #expect(edits.isChanged(3))
        #expect(edits.changedLines == [3] && edits.replacement(ofLine: 3) == "same")
        edits.set(line: 3, to: "other")
        #expect(edits.changedLines == [3] && edits.replacement(ofLine: 3) == "other")
    }

    @Test func aLinesOwnTextMayEndInACarriageReturn() {
        // "x\r\r\n" holds the line "x\r"; writing it back gives the same bytes.
        var edits = LineEdits()
        edits.replace(line: 0, with: "y", original: "x\r")
        edits.replace(line: 0, with: "x\r", original: "x\r")
        #expect(edits.isEmpty)
        // The save snapshot sets an unchanged expanded record to its own text, which may end the same way.
        edits.set(line: 0, to: "x\r")
        #expect(edits.changedLines == [0] && edits.replacement(ofLine: 0) == "x\r")
    }

    @Test func aReplacementMayEndInACarriageReturnWhereItReadsBack() {
        // Where the line's ending is CRLF or there is none, as `LineList.keepsCarriageReturn(ofLine:)` says.
        var edits = LineEdits()
        edits.replace(line: 0, with: "y\r", original: "x", mayEndInCR: true)
        #expect(edits.changedLines == [0] && edits.replacement(ofLine: 0) == "y\r")
    }

    @Test func changedLinesAreSorted() {
        var edits = LineEdits()
        for line in [9, 2, 5] { edits.replace(line: line, with: "\(line)", original: "") }
        #expect(edits.changedLines == [2, 5, 9])
    }

    @Test func aListCanBeMadeFromKnownStarts() throws {
        let file = try LineFile(data: Data("ab\ncd\n".utf8))
        let list = LineList(file: file, starts: [0, 3, 6])
        #expect(list.isComplete)
        #expect(list.count == 2)
        #expect(list.text(ofLine: 1) == "cd")
    }

    @Test func savedLinesFollowTheEditorsRules() {
        let collapse: (String) throws -> String = { text in
            guard text.contains("{") else { throw Diagnostic(range: NSRange(location: 0, length: 1), message: "Bad.") }
            return text.replacingOccurrences(of: "\n", with: "").replacingOccurrences(of: " ", with: "")
        }
        #expect(ExpandedRecords.savedLine(text: "{\n  \"a\": 1\n}", original: "{ \"a\":1 }", isChanged: false, collapse: collapse) == "{ \"a\":1 }")
        #expect(ExpandedRecords.savedLine(text: "{\n  \"a\": 2\n}", original: "{\"a\":1}", isChanged: true, collapse: collapse) == "{\"a\":2}")
        #expect(ExpandedRecords.savedLine(text: "bad\n  text", original: "x", isChanged: true, collapse: collapse) == "bad text")
    }
}

extension LineEditsTests {
    @Test func aReplacementCantHoldALineFeed() async {
        await #expect(processExitsWith: .failure) {
            var edits = LineEdits()
            edits.replace(line: 0, with: "a\nb", original: "a")
        }
    }

    @Test func aReplacementCantHoldACRLF() async {
        await #expect(processExitsWith: .failure) {
            var edits = LineEdits()
            edits.replace(line: 0, with: "a\r\nb", original: "a")
        }
    }

    @Test func aReplacementCantEndInACarriageReturn() async {
        await #expect(processExitsWith: .failure) {
            var edits = LineEdits()
            edits.replace(line: 0, with: "b\r", original: "a")
        }
    }

    @Test func setCantHoldALineBreak() async {
        await #expect(processExitsWith: .failure) {
            var edits = LineEdits()
            edits.set(line: 0, to: "a\r\n")
        }
    }

    @Test func lineNumbersCantBeNegative() async {
        await #expect(processExitsWith: .failure) {
            var edits = LineEdits()
            edits.replace(line: -1, with: "a", original: "b")
        }
        await #expect(processExitsWith: .failure) {
            var edits = LineEdits()
            edits.set(line: -1, to: "a")
        }
    }
}
