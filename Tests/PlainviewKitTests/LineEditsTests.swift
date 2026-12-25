import Foundation
import Testing
@testable import PlainviewKit

struct LineEditsTests {
    func lines(_ text: String) throws -> LineList {
        var lines = LineList(file: try LineFile(data: Data(text.utf8)))
        lines.scanAll()
        return lines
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

    @Test func savedChangesAreRemovedAndLaterOnesKept() throws {
        var saved = LineEdits()
        saved.replace(line: 0, with: "x", original: "a")
        saved.replace(line: 5, with: "y", original: "b")
        var now = saved
        now.replace(line: 5, with: "z", original: "b")   // changed again during the save
        now.replace(line: 9, with: "w", original: "c")   // new during the save
        let left = now.removing(saved, writtenFrom: try lines("a\n"))
        #expect(left.changedLines == [5, 9])
        #expect(left.replaced[5] == "z")
    }

    @Test func aLineChangedBackDuringASaveDiffersFromTheNewFile() throws {
        let old = try lines("a\nb\n")
        var saved = LineEdits()
        saved.replace(line: 0, with: "x", original: "a")
        var now = saved
        now.replace(line: 0, with: "a", original: "a")   // back to the old file's text while "x" was written
        #expect(now.isEmpty)
        let left = now.removing(saved, writtenFrom: old)
        #expect(left.replaced == [0: "a"])
    }

    @Test func savedLinesStillTheSameAreRemoved() throws {
        let old = try lines("a\nb\nc\n")
        var saved = LineEdits()
        saved.replace(line: 0, with: "x", original: "a")
        saved.replace(line: 1, with: "y", original: "b")
        var now = saved
        now.replace(line: 1, with: "z", original: "b")   // changed again: kept
        now.replace(line: 2, with: "w", original: "c")   // not in the save: kept
        let left = now.removing(saved, writtenFrom: old)
        #expect(left.replaced == [1: "z", 2: "w"])
    }

    @Test func aSetLineEqualToTheOldFileLeavesNoChange() throws {
        // The snapshot set line 0 to its own text; the new file holds the same text.
        var saved = LineEdits()
        saved.set(line: 0, to: "a")
        let left = LineEdits().removing(saved, writtenFrom: try lines("a\n"))
        #expect(left.isEmpty)
    }

    @Test func setRecordsTextEqualToTheFile() {
        var edits = LineEdits()
        edits.set(line: 3, to: "same")
        #expect(edits.isChanged(3))
        #expect(edits.replaced == [3: "same"])
        edits.set(line: 3, to: "other")
        #expect(edits.replaced == [3: "other"])
    }

    @Test func aLinesOwnTextMayEndInACarriageReturn() {
        // "x\r\r\n" holds the line "x\r"; writing it back gives the same bytes.
        var edits = LineEdits()
        edits.replace(line: 0, with: "y", original: "x\r")
        edits.replace(line: 0, with: "x\r", original: "x\r")
        #expect(edits.isEmpty)
        // The save snapshot sets an unchanged expanded record to its own text, which may end the same way.
        edits.set(line: 0, to: "x\r")
        #expect(edits.replaced == [0: "x\r"])
    }

    @Test func aReplacementMayEndInACarriageReturnWhereItReadsBack() {
        // Where the line's ending is CRLF or there is none, as `LineList.keepsCarriageReturn(ofLine:)` says.
        var edits = LineEdits()
        edits.replace(line: 0, with: "y\r", original: "x", mayEndInCR: true)
        #expect(edits.replaced == [0: "y\r"])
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
