import Foundation
import Testing
@testable import PlainviewKit

struct LineSearchTests {
    func lines(_ text: String) throws -> LineList {
        var lines = LineList(file: try LineFile(data: Data(text.utf8)))
        lines.scanAll()
        return lines
    }

    @Test func findsLinesIgnoringCase() throws {
        let found = LineSearch.lines(containing: "ada", in: try lines("{\"n\":\"Ada\"}\n{\"n\":\"Bo\"}\n[\"ADA\"]\n"))
        #expect(found == [LineMatch(line: 0, range: NSRange(location: 6, length: 3)),
                          LineMatch(line: 2, range: NSRange(location: 2, length: 3))])
    }

    @Test func rangesAreUTF16() throws {
        let found = LineSearch.lines(containing: "x", in: try lines("日本x\n"))
        #expect(found == [LineMatch(line: 0, range: NSRange(location: 2, length: 1))])
    }

    @Test func emptyQueriesFindNothing() throws {
        #expect(LineSearch.lines(containing: "", in: try lines("a\n")).isEmpty)
    }

    @Test func searchingStopsWhenCancelled() throws {
        let found = LineSearch.lines(containing: "a", in: try lines(String(repeating: "a\n", count: 5000)), isCancelled: { true })
        #expect(found.count < 5000)
    }
}
