import Foundation
import Testing
import PlainviewKit

private let text = "{\n  a: {\n   b\n  }\n}"

private func makeState(_ text: String = text) -> FoldState {
    var state = FoldState()
    let string = text as NSString
    let outer = string.range(of: "{").location
    let inner = string.range(of: "a: {").location + 3
    let innerEnd = string.range(of: "  }").location + 3
    state.setFolds(Fold.resolve(
        [FoldRange(start: inner, end: innerEnd), FoldRange(start: outer, end: string.length)],
        in: text, lines: LineIndex(text)))
    return state
}

@Test func toggleCollapsesAndExpands() throws {
    var state = makeState()
    let inner = try #require(state.fold(atLine: 1))
    state.toggle(inner)
    #expect(state.isCollapsed(inner))
    #expect(state.hiddenRanges == [inner.hiddenRange])
    state.toggle(inner)
    #expect(state.hiddenRanges.isEmpty)
}

@Test func nestedCollapsesMergeAndInnerSurvivesOuter() throws {
    var state = makeState()
    let outer = try #require(state.fold(atLine: 0))
    let inner = try #require(state.fold(atLine: 1))
    state.toggle(inner)
    state.toggle(outer)
    #expect(state.hiddenRanges == [outer.hiddenRange])
    state.toggle(outer)
    #expect(state.hiddenRanges == [inner.hiddenRange])
}

@Test func hiddenRangeLookupUsesHalfOpenBounds() throws {
    var state = makeState()
    let inner = try #require(state.fold(atLine: 1))
    state.toggle(inner)
    #expect(state.hiddenRange(containing: inner.hiddenRange.location - 1) == nil)
    #expect(state.hiddenRange(containing: inner.hiddenRange.location) == inner.hiddenRange)
    #expect(state.hiddenRange(containing: NSMaxRange(inner.hiddenRange)) == nil)
}

@Test func revealExpandsEveryEnclosingFold() throws {
    var state = makeState()
    state.toggle(try #require(state.fold(atLine: 0)))
    state.toggle(try #require(state.fold(atLine: 1)))
    let hit = (text as NSString).range(of: "b")
    #expect(state.reveal(hit) == true)
    #expect(state.hiddenRanges.isEmpty)
    #expect(state.reveal(hit) == false)
}

@Test func editBeforeACollapsedFoldMovesIt() throws {
    var state = makeState()
    state.toggle(try #require(state.fold(atLine: 1)))
    let edited = "{\nxx  a: {\n   b\n  }\n}"
    state.applyEdit(editedRange: NSRange(location: 2, length: 2), delta: 2)
    state.setFolds(makeState(edited).folds)
    let inner = try #require(state.fold(atLine: 1))
    #expect(state.isCollapsed(inner))
}

@Test func foldsMoveThemselvesUntilTheNextParse() throws {
    var state = makeState()
    let inner = try #require(state.fold(atLine: 1))
    state.toggle(inner)
    // Two lines added at the top.
    state.applyEdit(editedRange: NSRange(location: 0, length: 2), delta: 2, lineDelta: 2)
    let moved = try #require(state.fold(atLine: 3))
    #expect(moved.id == inner.id + 2)
    #expect(state.isCollapsed(moved))
    #expect(state.hiddenRanges == [NSRange(location: inner.hiddenRange.location + 2, length: inner.hiddenRange.length)])
}

@Test func editInsideHiddenTextExpandsTheFold() throws {
    var state = makeState()
    state.toggle(try #require(state.fold(atLine: 1)))
    let location = (text as NSString).range(of: "b").location
    let edited = "{\n  a: {\n   xb\n  }\n}"
    state.applyEdit(editedRange: NSRange(location: location, length: 1), delta: 1)
    state.setFolds(makeState(edited).folds)
    #expect(state.hiddenRanges.isEmpty)
}

@Test func collapseAllKeepsTheOutermostFoldOpen() throws {
    var state = makeState()
    let outer = try #require(state.fold(atLine: 0))
    let inner = try #require(state.fold(atLine: 1))
    state.collapseAll()
    #expect(!state.isCollapsed(outer))
    #expect(state.hiddenRanges == [inner.hiddenRange])
    state.toggle(outer)
    state.collapseAll()
    #expect(state.isCollapsed(outer)) // Never expands anything.
    state.expandAll()
    #expect(state.hiddenRanges.isEmpty)
    #expect(!state.isCollapsed(inner))
}

@Test func collapseAllWithoutAnOutermostFoldCollapsesEverything() {
    let text = "{\n 1\n}\n{\n 2\n}"
    var state = FoldState()
    state.setFolds(Fold.resolve([FoldRange(start: 0, end: 6), FoldRange(start: 7, end: 13)], in: text, lines: LineIndex(text)))
    state.collapseAll()
    #expect(state.hiddenRanges.count == 2)
    state.setFolds(Array(state.folds.prefix(1)))
    state.expandAll()
    state.collapseAll()
    #expect(state.hiddenRanges.count == 1)
}
