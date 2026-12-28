import Foundation

/// How the rows of a file as written line up with the rows a scan of the same bytes finds, such as after a save in row
/// mode whose rows read otherwise (`LineFileWriter.Output.needsRescan`): a quote written in one row may close a quote
/// left open in a row before it, joining them, or open one that a later row closes. Rows are matched by the byte each
/// starts at: where a written row and a found row start at the same byte, both lists agree from there.
public struct RowRegroup: Sendable, Equatable {
    /// Written rows and the found rows that hold exactly their bytes, when they aren't one row each: several written
    /// rows joined into one found row, one written row split into several, or both.
    public struct Group: Sendable, Equatable {
        public let written: Range<Int>
        public let found: Range<Int>
    }

    /// The groups, in order. Rows in no group are one written row that is one found row.
    public let groups: [Group]

    /// Where written rows go among found rows: those in groups are removed, and their found rows added.
    public var move: LineMove { LineMove(removed: groups.map(\.written), inserted: groups.map(\.found)) }

    /// The groups of `written`, the list a writer gave for a file, against `found`, the same file scanned, both
    /// complete and of the same bytes; nil when every row is one row in both.
    public init?(written: LineList, found: LineList) {
        precondition(written.isComplete && found.isComplete, "Line up rows once both lists are complete.")
        precondition(written.file.data.count == found.file.data.count, "Line up rows of the same bytes.")
        let size = written.file.data.count
        let writtenCount = written.count, foundCount = found.count
        func writtenStart(_ row: Int) -> Int { row < writtenCount ? Int(written.starts[row]) : size }
        func foundStart(_ row: Int) -> Int { row < foundCount ? Int(found.starts[row]) : size }
        var groups: [Group] = []
        var w = 0, f = 0
        while w < writtenCount || f < foundCount {
            let (a, c) = (w, f)
            if w < writtenCount { w += 1 }
            if f < foundCount { f += 1 }
            // To the next byte where a written row and a found row both start, or the end.
            while true {
                let (x, y) = (writtenStart(w), foundStart(f))
                if x == y { break }
                if x < y { w += 1 } else { f += 1 }
            }
            if w - a != 1 || f - c != 1 { groups.append(Group(written: a..<w, found: c..<f)) }
        }
        guard !groups.isEmpty else { return nil }
        self.groups = groups
    }
}

extension RowRegroup {
    /// The document after a save whose file reads into other rows than were written, as changes to `found`, the file
    /// scanned, and where each row written goes in it (`move`), for whatever is kept by row, such as expanded records.
    ///
    /// The document's rows (`now`, over `old`) must be those written, none deleted or added during the save. A row in no
    /// group keeps a change made to it during the save, as `LineEdits.left(afterWriting:over:to:)` keeps it: one whose
    /// text in `now` differs from `written`, the document's changes when the save started. A group whose rows are as
    /// they were written (`writtenText`) is the found rows; one where any row was changed during the save (`current`,
    /// what each row would be saved as now, typing in an expanded record included) becomes one row of new text: its rows
    /// as they are now, joined by the endings they were written with (`writtenList`, the file as the writer listed
    /// it), so the document holds exactly what the user has, and the next save writes it and reads its rows again.
    /// `hasChanges` says whether any change was kept.
    public func changesLeft(now: LineEdits, written: LineEdits, over old: LineList, writtenList: LineList,
                            found: LineList, writtenText: (Int) -> String, current: (Int) -> String)
        -> (edits: LineEdits, move: LineMove, hasChanges: Bool) {
        let toFound = move
        // Changes to apply, by found row, last first so the rows before each stay as found.
        var replacements: [(found: Range<Int>, text: String)] = []
        var removed: [Range<Int>] = [], inserted: [Range<Int>] = []
        var shift = 0   // rows the document has after the groups so far, less those found
        for group in groups {
            let start = group.found.lowerBound + shift
            removed.append(group.written)
            guard group.written.contains(where: { current($0) != writtenText($0) }) else {
                inserted.append(start..<start + group.found.count)
                continue
            }
            var text = ""
            for row in group.written {
                text += current(row)
                if row < group.written.upperBound - 1 { text += String(decoding: writtenList.ending(ofLine: row), as: UTF8.self) }
            }
            replacements.append((group.found, text))
            inserted.append(start..<start + 1)
            shift += 1 - group.found.count
        }
        // Rows changed during the save that are one row in both.
        for row in Set(now.changedLines).union(written.changedLines) where row < writtenList.count {
            guard let at = toFound.line(for: row), at < found.count else { continue }
            let text = now.text(ofLine: row, in: old)
            guard text != written.text(ofLine: row, in: old), text != found.text(ofLine: at) else { continue }
            replacements.append((at..<at + 1, text))
        }
        var edits = LineEdits()
        let mayHoldLineBreaks = found.scanner != nil
        for (rows, text) in replacements.sorted(by: { $0.found.lowerBound > $1.found.lowerBound }) {
            // The row of new text replaces the last found row, whose ending the group's last written row had.
            if rows.count > 1 { edits.delete(rows.lowerBound..<rows.upperBound - 1) }
            edits.set(line: rows.lowerBound, to: text, mayHoldLineBreaks: mayHoldLineBreaks)
        }
        return (edits, LineMove(removed: removed, inserted: inserted), !replacements.isEmpty)
    }
}
