import Testing
import PlainviewKit
import PlainviewEditor

@Test func findsNestedBrackets() {
    #expect(Set(BracketScanner.ranges(in: "{[1]}")) == [FoldRange(start: 1, end: 4), FoldRange(start: 0, end: 5)])
}

@Test func ignoresBracketsInStrings() {
    #expect(BracketScanner.ranges(in: #"{"a": "}\"{"}"#) == [FoldRange(start: 0, end: 13)])
}

@Test func ignoresUnmatchedBrackets() {
    #expect(BracketScanner.ranges(in: "{[}").isEmpty)
}
