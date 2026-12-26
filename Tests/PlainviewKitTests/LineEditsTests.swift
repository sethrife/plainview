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
        #expect(edits.origin(ofLine: 0) == .base(1))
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
        let left = try #require(now.left(afterWriting: written, over: old, to: new))
        #expect(texts(left, new) == ["b", "c", "D"])
        #expect(left.changedLines == [0, 2])
        // A line the save wrote, changed again during it to other text, keeps that text.
        var again = written
        again.replace(line: 0, with: "Z", original: "b")
        let changed = try #require(again.left(afterWriting: written, over: old, to: new))
        #expect(texts(changed, new) == ["Z", "c", "d"])
        #expect(changed.changedLines == [0])
        // Nothing changed during the save leaves nothing.
        #expect(written.left(afterWriting: written, over: old, to: new)?.isEmpty == true)
    }

    @Test func linesUnchangedDuringASaveAreAsItWroteThem() throws {
        // The save wrote an expanded record's line over line 1, which the document's changes hold as "x" or as the file.
        let old = try lines("a\nb\n")
        let new = try lines("a\nrecord\n")
        var written = LineEdits()
        written.replace(line: 1, with: "x", original: "b")
        #expect(written.left(afterWriting: written, over: old, to: new)?.isEmpty == true)
        // A line changed during the save is kept beside it.
        var now = written
        now.replace(line: 0, with: "A", original: "a")
        let left = try #require(now.left(afterWriting: written, over: old, to: new))
        #expect(texts(left, new) == ["A", "record"])
        #expect(left.changedLines == [0])
    }

    @Test func segmentsCoverTheDocumentInOrder() throws {
        let file = try lines("a\nb\nc\n")
        var edits = LineEdits()
        edits.replace(line: 1, with: "B", original: "b")
        let segments = edits.segments(in: file)
        #expect(segments.count == 3)
        guard case .lines(_, let first) = segments[0], case .text("B", origin: .base(1)?) = segments[1],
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

    @Test func segmentsCanStartPartwayIntoARun() throws {
        let file = try lines("a\nb\nc\nd\ne\n")
        var edits = LineEdits()
        edits.replace(line: 4, with: "E", original: "e")
        let inside = edits.segments(in: file, for: 1..<3)
        #expect(inside.count == 1)
        if case .lines(let list, let range)? = inside.first { #expect(list == file && range == 1..<3) } else { Issue.record("Wrong segment") }
        let other = try lines("x\ny\nz\n")
        let all = LineEdits.lines(of: other, replacing: file).segments(in: file, for: 1..<3)
        #expect(all.count == 1)
        if case .lines(let list, let range)? = all.first { #expect(list == other && range == 1..<3) } else { Issue.record("Wrong segment") }
    }

    // MARK: Origins

    @Test func originsSurviveARoundTripOnTheSameFile() throws {
        let old = try lines("a\nb\nc\n")
        var edits = LineEdits()
        edits.replace(line: 1, with: "B", original: "b")
        let kept = edits.absolute(in: old)
        #expect(kept.origin(ofLine: 1) == .list(old, 1))
        var back = kept.relative(to: old)
        #expect(back == edits)
        #expect(back.origin(ofLine: 1) == .base(1))
        back.replace(line: 1, with: "b", original: back.original(ofLine: 1, in: old))
        #expect(back.isEmpty)
    }

    @Test func originsOnAnotherFileReadTheOldOne() throws {
        let old = try lines("a\nb\nc\n")
        var edits = LineEdits()
        edits.replace(line: 1, with: "B", original: "b")
        let new = try lines("a\nB\nc\n")
        var moved = edits.absolute(in: old).relative(to: new)
        #expect(moved.origin(ofLine: 1) == .list(old, 1))
        #expect(moved.original(ofLine: 1, in: new) == "b")
        // Put back, it is a line of the old file again, joined with the old file's lines around it.
        moved.replace(line: 1, with: "b", original: moved.original(ofLine: 1, in: new))
        #expect(texts(moved, new) == ["a", "b", "c"])
        #expect(moved.changedLines.isEmpty && moved.runs.count == 1)
    }

    @Test func aLineTypedOverAnotherFilesLineGoesBack() throws {
        let file = try lines("a\nb\n")
        let other = try lines("x\ny\nz\n")
        let all = LineEdits.lines(of: other, replacing: file)
        var edits = all
        #expect(edits.origin(ofLine: 1) == .list(other, 1))
        #expect(edits.original(ofLine: 1, in: file) == "y")
        edits.replace(line: 1, with: "Y", original: edits.original(ofLine: 1, in: file))
        #expect(texts(edits, file) == ["x", "Y", "z"])
        #expect(edits.origin(ofLine: 1) == .list(other, 1) && edits.runs.count == 3)
        edits.replace(line: 1, with: "y", original: edits.original(ofLine: 1, in: file))
        #expect(edits == all)
        edits.set(line: 2, to: "z")
        #expect(edits.isChanged(2) && edits.origin(ofLine: 2) == .list(other, 2))
        edits.removeChange(line: 2)
        #expect(edits == all)
    }

    @Test func anotherFilesLineKeepsItsCarriageReturnAndEnding() throws {
        let file = try lines("a\nb\n")
        let other = try lines("x\r\r\ny\nz")
        let edits = LineEdits.lines(of: other, replacing: file)
        #expect(edits.original(ofLine: 0, in: file) == "x\r")
        let first = try #require(edits.origin(ofLine: 0)?.place(in: file))
        #expect(first.list == other && first.list.keepsCarriageReturn(ofLine: first.line))
        let last = try #require(edits.origin(ofLine: 2)?.place(in: file))
        #expect(last.line == last.list.count - 1 && !last.list.endsWithBreak)
        #expect(LineOrigin.base(1).place(in: file).list == file)
    }

    @Test func newTextHasNoOrigin() throws {
        let file = try lines("a\n")
        var edits = LineEdits()
        edits.insert(["x"], at: 0)
        #expect(edits.original(ofLine: 0, in: file) == nil)
        // With no original, no text puts a line back.
        edits.replace(line: 0, with: "y", original: nil)
        #expect(texts(edits, file) == ["y", "a"])
    }

    // MARK: Lines taken and put back

    @Test func linesTakenGoBackAsTheyWere() throws {
        let file = try lines("a\nb\nc\nd\n")
        var edits = LineEdits()
        edits.replace(line: 2, with: "C", original: "c")
        let before = edits
        let taken = edits.taken(1..<3, in: file)
        #expect(taken.count == 2 && !taken.keepsFile)
        edits.delete(1..<3)
        edits.replace(line: 1, with: "D", original: "d")   // a line the delete didn't take keeps its change
        edits.insert(taken, at: 1, in: file)
        #expect(texts(edits, file) == ["a", "b", "C", "D"])
        #expect(edits.origin(ofLine: 2) == .base(2) && edits.baseLine(ofLine: 1) == 1)
        edits.replace(line: 3, with: "d", original: "d")
        #expect(edits == before)
        // With no change, no change again.
        var none = LineEdits()
        let all = none.taken(0..<4, in: file)
        none.delete(0..<4)
        none.insert(all, at: 0, in: file)
        #expect(none.isEmpty)
    }

    @Test func linesTakenComeBackAsTextAfterTheFileIsReplaced() throws {
        let old = try lines("a\nb\nc\n")
        var edits = LineEdits()
        edits.replace(line: 1, with: "B", original: "b")
        let taken = edits.taken(0..<2, in: old)
        #expect(!taken.keepsFile)
        let new = try lines("c\n")
        var after = LineEdits()
        after.insert(taken, at: 0, in: new)
        #expect(texts(after, new) == ["a", "B", "c"])
        #expect(after.origin(ofLine: 0) == nil && after.origin(ofLine: 1) == nil)
        #expect(after.runs.allSatisfy { if case .text = $0 { true } else { false } })
    }

    @Test func manyLinesTakenKeepTheirFile() throws {
        let old = try lines("a\nb\nc\n")
        let edits = LineEdits()
        let byLines = edits.taken(0..<3, in: old, maxTextLines: 2)
        let byBytes = edits.taken(0..<3, in: old, maxTextBytes: 2)
        #expect(byLines.keepsFile && byBytes.keepsFile)
        let new = try lines("x\n")
        var after = LineEdits()
        after.insert(byLines, at: 0, in: new)
        #expect(texts(after, new) == ["a", "b", "c", "x"])
        #expect(after.origin(ofLine: 1) == .list(old, 1))
        var back = LineEdits()
        back.delete(0..<3)
        back.insert(byBytes, at: 0, in: old)
        #expect(back.isEmpty)
    }

    @Test func linesThatTextWouldChangeKeepTheirFile() throws {
        let edits = LineEdits()
        // Invalid UTF-8, an ending other than the file's, a carriage return of the line's own, no ending at all.
        var invalid = LineList(file: try LineFile(data: Data([0x61, 0x0A, 0xFF, 0x0A])))
        invalid.scanAll()
        #expect(edits.taken(1..<2, in: invalid).keepsFile)
        let mixed = try lines("a\nb\r\nc\n")
        #expect(edits.taken(1..<2, in: mixed).keepsFile)
        #expect(edits.taken(0..<1, in: mixed).keepsFile)   // even the first line, in a file of mixed endings
        let cr = try lines("a\nb\r\r\n")
        #expect(edits.taken(1..<2, in: cr).keepsFile)
        let open = try lines("a\nb")
        #expect(edits.taken(1..<2, in: open).keepsFile)
        #expect(!edits.taken(0..<1, in: open).keepsFile)
        let crlf = try lines("a\r\nb\r\n")
        #expect(!edits.taken(0..<2, in: crlf).keepsFile)
    }

    @Test func linesOfAFileWithMixedEndingsKeepTheirFile() throws {
        let edits = LineEdits()
        // The first line's ending is the one new text gets, but a later file may start with another.
        let mixed = try lines("a\r\nb\nc\n")
        #expect(!mixed.hasOneLineEnding)
        #expect(edits.taken(0..<1, in: mixed).keepsFile)
        #expect(try lines("a\r\nb\r\nc").hasOneLineEnding)
        #expect(try lines("a\nb\r\n").hasOneLineEnding == false)
        #expect(try lines("\r\n\n").hasOneLineEnding == false)
        #expect(try lines("x\r\r\n\n").hasOneLineEnding == false)
        #expect(try lines("one line").hasOneLineEnding)
        // Lines of another file need its endings to be the same as this one's.
        let file = try lines("a\nb\n")
        let crlf = try lines("x\r\ny\r\n")
        let all = LineEdits.lines(of: crlf, replacing: file)
        #expect(all.taken(0..<1, in: file).keepsFile)
        #expect(!LineEdits.lines(of: try lines("x\ny\n"), replacing: file).taken(0..<1, in: file).keepsFile)
    }

    @Test func theTextLimitIsForAllTheRangesTakenTogether() throws {
        let file = try lines("aa\nbb\ncc\ndd\n")
        let edits = LineEdits()
        let byBytes = edits.taken([0..<1, 2..<3], in: file, maxTextBytes: 3)
        #expect(byBytes.map(\.keepsFile) == [false, true])
        let byLines = edits.taken([0..<2, 2..<4], in: file, maxTextLines: 3)
        #expect(byLines.map(\.keepsFile) == [false, true])
        #expect(edits.taken([0..<1, 2..<3], in: file).map(\.keepsFile) == [false, false])
    }

    @Test func linesOfAnotherFileTakenComeBackAsText() throws {
        let file = try lines("a\nb\n")
        let other = try lines("x\ny\nz\n")
        var edits = LineEdits.lines(of: other, replacing: file)
        edits.replace(line: 2, with: "Z", original: "z")
        let taken = edits.taken(1..<3, in: file)
        #expect(!taken.keepsFile)
        edits.delete(1..<3)
        edits.insert(taken, at: 1, in: file)
        #expect(texts(edits, file) == ["x", "y", "Z"])
        #expect(edits.origin(ofLine: 1) == nil && edits.origin(ofLine: 2) == nil)
    }

    @Test func linesTakenFromTheEndComeBackAtTheEnd() throws {
        let file = try lines("a\nb\nc\n")
        var edits = LineEdits()
        edits.insert(["d"], at: 3)
        let taken = edits.taken(2..<4, in: file)
        edits.delete(2..<4)
        #expect(texts(edits, file) == ["a", "b"])
        edits.insert(taken, at: 2, in: file)
        #expect(texts(edits, file) == ["a", "b", "c", "d"])
        #expect(edits.baseLine(ofLine: 2) == 2 && edits.origin(ofLine: 3) == nil)
    }

    // MARK: Alignment

    @Test func replacedLinesAreAlignedAndMovedOnesAreNot() throws {
        let file = try lines("a\nb\nc\n")
        var edits = LineEdits()
        #expect(edits.isAligned)
        edits.replace(line: 1, with: "B", original: "b")
        edits.set(line: 5, to: "past")
        #expect(edits.isAligned)
        var deleted = edits
        deleted.delete(0..<1)
        #expect(!deleted.isAligned)
        var added = edits
        added.insert(["x"], at: 3)
        #expect(!added.isAligned)
        #expect(!LineEdits.lines(of: try lines("x\ny\nz\n"), replacing: file).isAligned)
    }

    // MARK: Prefix

    @Test func thePrefixIsTheFilesBytesWithNoChange() throws {
        var file = LineList(file: try LineFile(data: Data("ab\r\ncd\n".utf8)))
        #expect(LineEdits().textPrefix(in: file) == "ab\r\ncd\n")   // before any scan
        file.scanAll()
        #expect(LineEdits().textPrefix(in: file, maxBytes: 3) == "ab\r")
    }

    @Test func thePrefixReadsThroughChangesAndIsBounded() throws {
        let file = try lines(String(repeating: "b", count: 5000) + "\nc\n")
        var edits = LineEdits()
        edits.replace(line: 1, with: "C", original: "c")
        #expect(edits.textPrefix(in: file) == String(repeating: "b", count: 4096))
        #expect(edits.textPrefix(in: file, maxBytes: 5003) == String(repeating: "b", count: 5000) + "\nC")
        edits.replace(line: 0, with: String(repeating: "x", count: 5_000_000), original: file.text(ofLine: 0))
        #expect(edits.textPrefix(in: file) == String(repeating: "x", count: 4096))
    }

    @Test func thePrefixDoesntCutACharacter() throws {
        let file = try lines("a\nb\n")
        var edits = LineEdits()
        edits.replace(line: 0, with: String(repeating: "a", count: 4095) + "é", original: "a")
        #expect(edits.textPrefix(in: file) == String(repeating: "a", count: 4095))
        let cut = try lines(String(repeating: "a", count: 4094) + "\u{1F600}\n")
        #expect(LineEdits().textPrefix(in: cut) == String(repeating: "a", count: 4094))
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

    @Test func readingANegativeLineFails() async {
        await #expect(processExitsWith: .failure) {
            _ = LineEdits().replacement(ofLine: -1)
        }
    }

    @Test func relativeNeedsACompleteList() async {
        await #expect(processExitsWith: .failure) {
            _ = LineEdits().relative(to: LineList(file: try LineFile(data: Data("a\nb\n".utf8))))
        }
    }

    @Test func nothingIsLeftWhenLinesAreNotWhereTheSaveWroteThem() throws {
        let old = try lines("a\nb\nc\n")
        var written = LineEdits()
        written.replace(line: 0, with: "A", original: "a")
        var now = written
        now.delete(1..<2)
        now.insert(["x"], at: 2)   // as many lines, but not where the save wrote them
        #expect(now.left(afterWriting: written, over: old, to: old) == nil)
        var shorter = written
        shorter.delete(2..<3)
        #expect(shorter.left(afterWriting: written, over: old, to: old) == nil)
        // A delete undone during the save, as undo keeps it, leaves the lines where the save wrote them.
        let undone = written.absolute(in: old).relative(to: old)
        #expect(undone.left(afterWriting: written, over: old, to: old)?.isEmpty == true)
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
