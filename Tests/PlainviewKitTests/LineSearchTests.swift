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
        var asked = 0
        let found = LineSearch.lines(containing: "a", in: try lines(String(repeating: "a\n", count: 5000)), isCancelled: {
            asked += 1
            return asked == 3
        })
        #expect(asked == 3)
        #expect(found.count == 2000)   // asked before lines 0, 1,000 and 2,000
    }
}

extension LineSearchTests {
    @Test func asciiQueriesAfterOtherTextHaveUTF16Ranges() throws {
        let found = LineSearch.lines(containing: "ADA", in: try lines("{\"é😀\":\"日本 ada\"}\n"))
        #expect(found == [LineMatch(line: 0, range: NSRange(location: 11, length: 3))])
    }

    @Test func otherQueriesIgnoreCase() throws {
        let found = LineSearch.lines(containing: "É", in: try lines("abc\nxé\nÉ\n"))
        #expect(found == [LineMatch(line: 1, range: NSRange(location: 1, length: 1)),
                          LineMatch(line: 2, range: NSRange(location: 0, length: 1))])
    }

    @Test func carriageReturnsAreNotPartOfTheLine() throws {
        #expect(LineSearch.lines(containing: "a\r", in: try lines("a\r\nb\n")).isEmpty)
        #expect(LineSearch.lines(containing: "a", in: try lines("a\r\nb\n")) == [LineMatch(line: 0, range: NSRange(location: 0, length: 1))])
    }

    /// Letters such as "ß" and "K" (Kelvin) match ASCII queries without containing them.
    @Test func matchesAreTheSameAsStringSearch() throws {
        let rows = ["Straße", "STRASSE", "\u{212A}elvin", "kelvin", "ﬁle", "FILE", "ſun", "Ẋ marks", "x\u{0307}", "e\u{0301}",
                    "café", "naïve İstanbul", "a;b", "a\u{037E}b", "\u{1FEF}tick`", "日本語", "ǰ", "plain", "\u{FB06}op",
                    // Marks, joiners and selectors after ASCII, where NSString's search differs from String's.
                    "x\u{200D}y", "0\u{301}aß", "0\u{301}a", "\t\u{331}", "{\"n\":\"1\u{FE0F}\u{20E3}\"}", "a`\u{200D}b`",
                    // ASCII, where the match is not at the first place the query's first letter is.
                    "aab", "AaB", "xAbAB", "abab", "bbaBAb", "SsS", "a ab", "aaaaab"]
        let text = rows.joined(separator: "\n") + "\n"
        for query in ["ss", "s", "k", "K", "fi", "FILE", "sun", "x", "e", "é", "i", "İ", ";", "`", "st", "j", "plain", "zz", "日本", "0a", "\t", "1", "ab", "aB", "bab", "AB", "sss", "aaab", " a"] {
            let expected = rows.enumerated().compactMap { line, row in
                row.range(of: query, options: .caseInsensitive).map { LineMatch(line: line, range: NSRange($0, in: row)) }
            }
            #expect(LineSearch.lines(containing: query, in: try lines(text)) == expected, "query \(query)")
        }
    }

    /// ASCII lines are matched from their bytes: the same places and lengths as String's search.
    @Test func asciiMatchesAreTheSameAsStringSearch() throws {
        var seed: UInt64 = 42
        func next(_ bound: Int) -> Int {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Int(seed >> 33) % bound
        }
        let letters = Array("aAbB \t`;\r~@[{_")
        func text(_ length: Int) -> String { String((0..<length).map { _ in letters[next(letters.count)] }) }
        // A "\r" at the end of a row would be part of its line end.
        let rows = (0..<2000).map { _ in "x" + text(next(12)) + "x" }
        let all = rows.joined(separator: "\n") + "\n"
        for _ in 0..<60 {
            let query = text(1 + next(3))
            let expected = rows.enumerated().compactMap { line, row in
                row.range(of: query, options: .caseInsensitive).map { LineMatch(line: line, range: NSRange($0, in: row)) }
            }
            #expect(LineSearch.lines(containing: query, in: try lines(all)) == expected, "query \(query.debugDescription)")
        }
    }

    @Test func searchingStopsAtTheLimit() throws {
        let found = LineSearch.lines(containing: "a", in: try lines(String(repeating: "a\n", count: 50)), limit: 3)
        #expect(found.map(\.line) == [0, 1, 2])
    }

    /// 42 MB of lines like `{"id":12345,"name":"Ada Lovelace",…}`, with `replacing` swapped in when given.
    func manyLines(count: Int = 500_000, _ edit: ((String) -> String)? = nil) throws -> LineList {
        let row = #"{"id":12345,"name":"Ada Lovelace","tags":["x","y"],"note":"nothing to see here"}"#
        let line = Array((edit?(row) ?? row).utf8) + [0x0A]
        var lines = LineList(file: try LineFile(data: Data((0..<count).flatMap { _ in line })))
        lines.scanAll()
        return lines
    }

    @Test func findingAWordOnEveryLineIsFast() throws {
        let lines = try manyLines()
        let start = ContinuousClock.now
        let found = LineSearch.lines(containing: "NAME", in: lines, limit: .max)
        let elapsed = ContinuousClock.now - start
        print("Found \(found.count) lines with an ASCII query in \(elapsed)")
        #expect(found.count == 500_000)
        #expect(found.last == LineMatch(line: 499_999, range: NSRange(location: 13, length: 4)))
        #expect(elapsed < .seconds(2))
    }

    @Test func findingOtherLettersIsFast() throws {
        let lines = try manyLines(count: 200_000) { $0.replacingOccurrences(of: "nothing", with: "résumé") }
        let start = ContinuousClock.now
        let found = LineSearch.lines(containing: "RÉSUMÉ", in: lines, limit: .max)
        let elapsed = ContinuousClock.now - start
        print("Found \(found.count) lines with a query of other letters in \(elapsed)")
        #expect(found.count == 200_000)
        #expect(found.last == LineMatch(line: 199_999, range: NSRange(location: 59, length: 6)))
        #expect(elapsed < .seconds(8))   // 1.5 s alone in a debug build: String's search, as NSString's differs
    }

    @Test func searchingReadsChangedLines() throws {
        let list = try lines("{\"n\":\"Ada\"}\n{\"n\":\"Bo\"}\n")
        var edits = LineEdits()
        edits.replace(line: 0, with: "{\"n\":\"Cy\"}", original: list.text(ofLine: 0))
        edits.replace(line: 1, with: "{\"n\":\"ada\"}", original: list.text(ofLine: 1))
        #expect(LineSearch.lines(containing: "ada", in: list, edits: edits) == [LineMatch(line: 1, range: NSRange(location: 6, length: 3))])
    }

    @Test func changedLinesCountTowardTheLimit() throws {
        let list = try lines("a\nb\na\nb\n")
        var edits = LineEdits()
        edits.replace(line: 1, with: "xa", original: "b")
        edits.replace(line: 3, with: "a", original: "b")
        #expect(LineSearch.lines(containing: "a", in: list, edits: edits, limit: 3).map(\.line) == [0, 1, 2])
        #expect(LineSearch.lines(containing: "A", in: list, edits: edits).map(\.range.location) == [0, 1, 0, 0])
    }

    @Test func findsLinesWhereTheyAreNow() throws {
        var list = LineList(file: try LineFile(data: Data("apple\npear\napple pie\n".utf8)))
        list.scanAll()
        var edits = LineEdits()
        edits.delete(0..<1)
        edits.insert(["green apple"], at: 0)
        let found = LineSearch.lines(containing: "apple", in: list, edits: edits)
        #expect(found == [LineMatch(line: 0, range: NSRange(location: 6, length: 5)),
                          LineMatch(line: 2, range: NSRange(location: 0, length: 5))])
    }

    @Test func findsLinesAfterADeleteWhereTheyMoved() throws {
        var list = LineList(file: try LineFile(data: Data("apple\npear\nplum pie\n".utf8)))
        list.scanAll()
        var edits = LineEdits()
        edits.delete(0..<1)
        #expect(LineSearch.lines(containing: "pie", in: list, edits: edits)
                == [LineMatch(line: 1, range: NSRange(location: 5, length: 3))])
        #expect(LineSearch.lines(containing: "apple", in: list, edits: edits).isEmpty)
    }

    @Test func findsLinesOfAnotherFile() throws {
        let list = try lines("apple\npear\n")
        let other = try lines("kiwi\nfig\nKiwi pie\n")
        var edits = LineEdits.lines(of: other, replacing: list)
        edits.delete(0..<1)
        #expect(LineSearch.lines(containing: "kiwi", in: list, edits: edits)
                == [LineMatch(line: 1, range: NSRange(location: 0, length: 4))])
        #expect(LineSearch.lines(containing: "apple", in: list, edits: edits).isEmpty)
    }

    @Test func searchingIsFast() throws {
        let line = Array(#"{"id":12345,"name":"Ada Lovelace","tags":["x","y"],"note":"nothing to see here"}"#.utf8) + [0x0A]
        let data = Data((0..<500_000).flatMap { _ in line })   // 42 MB
        var lines = LineList(file: try LineFile(data: data))
        lines.scanAll()
        let start = ContinuousClock.now
        let found = LineSearch.lines(containing: "Babbage", in: lines)
        let elapsed = ContinuousClock.now - start
        print("Searched \(data.count) bytes in \(elapsed)")
        #expect(found.isEmpty)
        #expect(elapsed < .seconds(2))
    }
}
