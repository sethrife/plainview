import Testing
@testable import PlainviewKit

struct ListRowsTests {
    @Test func withoutExpansionsRowsAreLines() {
        let rows = ListRows()
        #expect(rows.rowCount(lineCount: 10) == 10)
        #expect(rows.place(ofRow: 4) == ListRows.Place(line: 4, offset: 0))
        #expect(rows.row(ofLine: 4) == 4)
    }

    @Test func anExpansionAddsFillerRowsAfterItsLine() {
        var rows = ListRows()
        let expanded = rows.expand(line: 2, rows: 4)   // `#expect` can't call a mutating method
        #expect(expanded)
        #expect(rows.rowCount(lineCount: 10) == 13)
        #expect(rows.place(ofRow: 2) == ListRows.Place(line: 2, offset: 0))
        #expect(rows.place(ofRow: 5) == ListRows.Place(line: 2, offset: 3))
        #expect(rows.place(ofRow: 6) == ListRows.Place(line: 3, offset: 0))
        #expect(rows.row(ofLine: 3) == 6)
        #expect(rows.row(ofLine: 1) == 1)
    }

    @Test func severalExpansionsAddUp() {
        var rows = ListRows()
        rows.expand(line: 8, rows: 2)
        rows.expand(line: 1, rows: 3)
        #expect(rows.expansions.map(\.line) == [1, 8])
        #expect(rows.row(ofLine: 8) == 10)
        #expect(rows.place(ofRow: 11) == ListRows.Place(line: 8, offset: 1))
        #expect(rows.place(ofRow: 12) == ListRows.Place(line: 9, offset: 0))
        rows.setRows(1, forLine: 1)
        #expect(rows.row(ofLine: 8) == 8)
        rows.collapse(line: 8)
        #expect(rows.rowCount(lineCount: 10) == 10)
    }

    @Test func atMostTenAtATime() {
        var rows = ListRows()
        for line in 0..<ListRows.limit {
            let expanded = rows.expand(line: line * 2, rows: 1)
            #expect(expanded)
        }
        #expect(rows.isFull)
        let pastTheLimit = rows.expand(line: 99, rows: 1)
        #expect(!pastTheLimit)
        rows.collapse(line: 2)
        let again = rows.expand(line: 0, rows: 1)
        #expect(!again)   // already expanded
    }
}

extension ListRowsTests {
    @Test func expandingANegativeLineIsAMistake() async {
        await #expect(processExitsWith: .failure) {
            var rows = ListRows()
            rows.expand(line: -1, rows: 3)
        }
    }

    @Test func expansionsMoveWithTheirLines() {
        var rows = ListRows()
        rows.expand(line: 2, rows: 3)
        rows.expand(line: 8, rows: 2)
        rows.move(LineMove(removed: [0..<1], inserted: [5..<7]))
        #expect(rows.expansions.map(\.line) == [1, 9])
        rows.move(LineMove(removed: [1..<2]))
        #expect(rows.expansions.map(\.line) == [8])
    }

    @Test func anExpansionWhereLinesAreAddedGoesAfterThem() {
        var rows = ListRows()
        rows.expand(line: 3, rows: 2)
        rows.move(LineMove(inserted: [3..<5]))
        #expect(rows.expansions.map(\.line) == [5])
    }
}
