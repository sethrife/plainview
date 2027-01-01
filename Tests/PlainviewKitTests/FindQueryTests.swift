import Foundation
import Testing
@testable import PlainviewKit

@Suite struct FindQueryTests {
    func found(_ query: FindQuery, in text: String) -> [Int] { query.matches(in: text).map { NSRange($0, in: text).location } }

    @Test func matchingCase() {
        #expect(found(FindQuery("cat"), in: "Cat cat CAT") == [0, 4, 8])
        #expect(found(FindQuery("cat", matchesCase: true), in: "Cat cat CAT") == [4])
        #expect(found(FindQuery("É", matchesCase: true), in: "é É") == [2])
    }

    @Test func wholeWords() {
        let query = FindQuery("cat", wholeWords: true)
        #expect(found(query, in: "concat cats cat2 cat_id my_cat cat") == [31])
        #expect(found(query, in: "\"Cat\":cat,(cat) cat-flap a.cat") == [1, 6, 11, 16, 27])
        #expect(found(FindQuery("cat", matchesCase: true, wholeWords: true), in: "Cat cat cats") == [4])
        // Letters of any language, and letters with marks on them.
        #expect(found(query, in: "écat caté cat") == [10])
        #expect(found(query, in: "e\u{301}cat cat") == [6])
        #expect(found(FindQuery("naïve", wholeWords: true), in: "naïvely naïve") == [8])
    }

    /// An edge of the query that isn't part of a word can have anything next to it.
    @Test func wholeWordsOfOtherCharacters() {
        #expect(found(FindQuery("\"id\"", wholeWords: true), in: "x\"id\"y") == [1])
        #expect(found(FindQuery("id\":", wholeWords: true), in: "\"uid\":1,\"id\":2") == [9])
        #expect(found(FindQuery("two words", wholeWords: true), in: "two wordsy two words") == [11])
    }

    @Test func emptyFindsNothing() {
        #expect(FindQuery("").matches(in: "abc").isEmpty)
        #expect(FindQuery("a", wholeWords: true).matches(in: "").isEmpty)
    }

    /// The search of every line reads bytes where it can: it finds what the query finds in each line.
    @Test func searchingLinesFindsTheSame() throws {
        var seed: UInt64 = 7
        func next(_ bound: Int) -> Int {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Int(seed >> 33) % bound
        }
        let ascii = ["a", "A", "b", "B", "_", "1", " ", "\"", "k", ";"]
        let any = ascii + ["é", "e\u{301}", "\u{301}", "\u{212A}", "ß", "ﬁ", "日", "😀", "1\u{FE0F}\u{20E3}", "\u{37E}", "\u{200D}", "S", "s"]
        for letters in [ascii, any] {
            let rows = (0..<1500).map { _ in "." + (0..<next(10)).map { _ in letters[next(letters.count)] }.joined() + "." }
            var lines = LineList(file: try LineFile(data: Data((rows.joined(separator: "\n") + "\n").utf8)))
            lines.scanAll()
            for _ in 0..<60 {
                let text = (0..<(1 + next(3))).map { _ in letters[next(letters.count)] }.joined()
                for (matchesCase, wholeWords) in [(false, false), (true, false), (false, true), (true, true)] {
                    let query = FindQuery(text, matchesCase: matchesCase, wholeWords: wholeWords)
                    let expected = rows.enumerated().compactMap { line, row in
                        query.firstMatch(in: row).map { LineMatch(line: line, range: NSRange($0, in: row)) }
                    }
                    #expect(LineSearch.lines(containing: query, in: lines) == expected, "\(query)")
                }
            }
        }
    }

    /// One line of 20 MB with a near miss every few bytes.
    @Test func aHugeLineOfNearMissesIsFast() throws {
        var lines = LineList(file: try LineFile(data: Data((String(repeating: "xcat ", count: 4_000_000) + "cat\n").utf8)))
        lines.scanAll()
        let start = ContinuousClock.now
        let found = LineSearch.lines(containing: FindQuery("cat", wholeWords: true), in: lines)
        let elapsed = ContinuousClock.now - start
        print("Found a whole word after 4,000,000 near misses in \(elapsed)")
        #expect(found.map(\.range.location) == [20_000_000])
        #expect(elapsed < .seconds(8))
    }
}
