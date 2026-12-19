import Foundation
import Testing
import PlainviewKit

@Test func lineIndexHandlesEveryLineEnding() {
    #expect(LineIndex("").starts == [0])
    #expect(LineIndex("a\nb").starts == [0, 2])
    #expect(LineIndex("a\r\nb").starts == [0, 3])
    #expect(LineIndex("a\rb\n").starts == [0, 2, 4])
}

@Test func lineIndexFindsLinesAndRanges() {
    let index = LineIndex("ab\ncd\n")
    #expect(index.line(at: 0) == 0)
    #expect(index.line(at: 2) == 0)
    #expect(index.line(at: 3) == 1)
    #expect(index.line(at: 6) == 2)
    #expect(index.range(ofLine: 1) == NSRange(location: 3, length: 3))
    #expect(index.range(ofLine: 2) == NSRange(location: 6, length: 0))
}

@Test func lineIndexCountsUTF16() {
    #expect(LineIndex("😀\nx").starts == [0, 3])
}
