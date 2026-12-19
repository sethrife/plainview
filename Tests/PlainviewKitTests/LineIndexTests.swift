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

@Test func incrementalUpdatesMatchAFreshIndex() {
    var random = SystemRandomNumberGenerator()
    let pieces = ["a", "\n", "\r", "\r\n", "\u{2028}", "xyz", ""]
    func sample(_ count: Int) -> String { (0..<count).map { _ in pieces.randomElement(using: &random)! }.joined() }
    for _ in 0..<3000 {
        let text = NSMutableString(string: sample(8))
        var index = LineIndex(text as String)
        for _ in 0..<4 {
            let start = Int.random(in: 0...text.length, using: &random)
            let removed = Int.random(in: 0...(text.length - start), using: &random)
            let inserted = sample(Int.random(in: 0...3, using: &random))
            text.replaceCharacters(in: NSRange(location: start, length: removed), with: inserted)
            let count = (inserted as NSString).length
            index.update(text: text, editedRange: NSRange(location: start, length: count), delta: count - removed)
            #expect(index == LineIndex(text as String))
        }
    }
}
