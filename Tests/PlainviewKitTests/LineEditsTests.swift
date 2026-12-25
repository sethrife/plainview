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

    @Test func savedChangesAreRemovedAndLaterOnesKept() {
        var saved = LineEdits()
        saved.replace(line: 0, with: "x", original: "a")
        saved.replace(line: 5, with: "y", original: "b")
        var now = saved
        now.replace(line: 5, with: "z", original: "b")   // changed again during the save
        now.replace(line: 9, with: "w", original: "c")   // new during the save
        let left = now.removing(saved)
        #expect(left.changedLines == [5, 9])
        #expect(left.replaced[5] == "z")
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
