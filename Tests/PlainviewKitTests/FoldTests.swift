import Foundation
import Testing
import PlainviewKit

private func resolve(_ text: String, _ ranges: [FoldRange]) -> [Fold] {
    Fold.resolve(ranges, in: text, lines: LineIndex(text))
}

@Test func foldHidesLinesAfterTheHeader() {
    let text = "{\n  a\n},\nz"
    let folds = resolve(text, [FoldRange(start: 0, end: 7)])
    #expect(folds.count == 1)
    #expect(folds[0].headerLine == 0)
    #expect((text as NSString).substring(with: folds[0].hiddenRange) == "  a\n},\n")
    #expect(folds[0].suffix == " … },")
}

@Test func singleLineRangesDoNotFold() {
    #expect(resolve("{ a }\n", [FoldRange(start: 0, end: 5)]).isEmpty)
}

@Test func longestRangeWinsOnASharedHeaderLine() {
    let text = "[{\n a\n}\n]"
    let folds = resolve(text, [FoldRange(start: 1, end: 7), FoldRange(start: 0, end: 9)])
    #expect(folds.map(\.id) == [0])
}

@Test func closingLineThatOpensAnotherFoldStaysVisible() {
    let text = "{\n a\n}, {\n b\n}"
    let folds = resolve(text, [FoldRange(start: 0, end: 6), FoldRange(start: 8, end: 14)])
    #expect(folds.count == 2)
    #expect((text as NSString).substring(with: folds[0].hiddenRange) == " a\n")
    #expect(folds[0].suffix == " …")
}

@Test func blocksWithoutAClosingBracketShowOnlyTheEllipsis() {
    let text = "key:\n  a: 1\n  b: 2\n"
    let folds = resolve(text, [FoldRange(start: 0, end: 18)])
    #expect(folds[0].suffix == " …")
}
