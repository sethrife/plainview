import Foundation
import Testing
@testable import PlainviewKit

@Suite struct RowRegroupTests {
    /// A file as a writer listed it, rows starting at `starts`, and as `BackslashScanner` finds its rows.
    func lists(_ text: String, writtenStarts starts: [UInt32]) throws -> (written: LineList, found: LineList) {
        let file = try LineFile(data: Data(text.utf8))
        let written = LineList(file: file, starts: ContiguousArray(starts), scanner: BackslashScanner())
        var found = LineList(file: file, scanner: BackslashScanner())
        found.scanAll()
        return (written, found)
    }

    @Test func rowsReadAsWrittenMakeNoGroups() throws {
        let (written, found) = try lists("a\nb\\\nc\nd\n", writtenStarts: [0, 2, 7, 9])
        #expect(RowRegroup(written: written, found: found) == nil)
    }

    @Test func joinedAndSplitRowsAreGroupedByTheBytesTheyStartAt() throws {
        // Written as rows "a", "b\", "c", "d", "e\nf", "g": the scanner joins "b\" and "c", and splits "e\nf".
        let text = "a\nb\\\nc\nd\ne\nf\ng"
        let (written, found) = try lists(text, writtenStarts: [0, 2, 5, 7, 9, 13])
        let regroup = try #require(RowRegroup(written: written, found: found))
        #expect(regroup.groups == [RowRegroup.Group(written: 1..<3, found: 1..<2),
                                   RowRegroup.Group(written: 4..<5, found: 3..<5)])
        #expect((0..<6).map { regroup.move.line(for: $0) } == [0, nil, nil, 2, nil, 5])
    }

    @Test func changesDuringTheSaveStayOnTheirRowsOrKeepTheirGroupAsText() throws {
        // The document before the save: rows "a", "b\", "c", "d", "e", "f"; the save wrote them as they were.
        let text = "a\nb\\\nc\nd\ne\nf\n"
        let (written, found) = try lists(text, writtenStarts: [0, 2, 5, 7, 9, 11, 13])
        var old = LineList(file: written.file)
        old.scanAll()
        let regroup = try #require(RowRegroup(written: written, found: found))
        // During the save: row 2 ("c", joined to row 1 in the file) and row 4 ("e", a row of its own) changed.
        var now = LineEdits()
        now.replace(line: 2, with: "C", original: "c")
        now.replace(line: 4, with: "E", original: "e")
        let result = regroup.changesLeft(now: now, written: LineEdits(), over: old, writtenList: written, found: found,
                                         writtenText: { old.text(ofLine: $0) },
                                         current: { now.text(ofLine: $0, in: old) })
        #expect(result.hasChanges)
        let document = LineDocument(lines: found, edits: result.edits)
        #expect((0..<document.count).map { document.text(ofLine: $0) } == ["a", "b\\\nC", "d", "E", "f"])
        #expect((0..<6).map { result.move.line(for: $0) } == [0, nil, nil, 2, 3, 4])
        // With nothing changed during the save, the document is the file's rows.
        let unchanged = regroup.changesLeft(now: LineEdits(), written: LineEdits(), over: old, writtenList: written,
                                            found: found, writtenText: { old.text(ofLine: $0) },
                                            current: { old.text(ofLine: $0) })
        #expect(!unchanged.hasChanges)
        #expect(unchanged.edits.isEmpty)
    }
}
