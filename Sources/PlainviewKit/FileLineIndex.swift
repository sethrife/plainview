/// File lines of a document as it is now, for looking up many rows: `LineDocument.fileLine(ofLine:)` and
/// `line(containingFileLine:)` walk every change on each call, where this walks them once, when made, and then looks
/// up a row or file line in time logarithmic in the number of changes. Made for one version of a document: make
/// another when its lines or changes change. Without a scanner, file lines are rows, and making one costs nothing.
public struct FileLineIndex: Sendable {
    /// A run of rows read from a list, or one row of new text, in document order.
    private struct Run: Sendable {
        /// The document row where the run starts, and the file line where that row starts.
        var row: Int
        var fileLine: Int
        /// Which of `lists` the rows are read from, and the first of them there; -1 for a row of new text.
        var list: Int
        var listRow: Int
    }

    /// Nil without a scanner, when file lines are rows.
    private let runs: [Run]?
    private let lists: [LineList]
    /// The document's rows, and its file lines: where a row after the last would start.
    private let rows: Int
    private let fileLines: Int

    public init(_ document: LineDocument) {
        guard document.lines.scanner != nil else {
            runs = nil
            lists = []
            rows = 0
            fileLines = 0
            return
        }
        var runs: [Run] = []
        var lists: [LineList] = []
        var row = 0, fileLine = 0
        for segment in document.edits.segments(in: document.lines) {
            switch segment {
            case .lines(let list, let range):
                guard !range.isEmpty else { continue }
                // Few lists: the document's, and those of files before saves that changes still read.
                let index = lists.firstIndex { $0 == list } ?? { lists.append(list); return lists.count - 1 }()
                runs.append(Run(row: row, fileLine: fileLine, list: index, listRow: range.lowerBound))
                row += range.count
                fileLine += range.count + list.extraLines(inRows: range)
            case .text(let text, _):
                runs.append(Run(row: row, fileLine: fileLine, list: -1, listRow: 0))
                row += 1
                fileLine += 1 + LineBreakCount.in(text)
            }
        }
        self.runs = runs
        self.lists = lists
        rows = row
        fileLines = fileLine
    }

    /// Whether the document is in row mode (`LineList.scanner`), where file lines aren't rows.
    var isRowMode: Bool { runs != nil }

    /// The file line, from 0, where a row starts, as `LineDocument.fileLine(ofLine:)` gives it; past the last row,
    /// where it would start.
    public func fileLine(ofLine line: Int) -> Int {
        guard let runs else { return line }
        guard line < rows else { return fileLines + (line - rows) }
        // The last run starting at or before the row.
        var low = 0, high = runs.count
        while low < high {
            let middle = (low + high) / 2
            if runs[middle].row <= line { low = middle + 1 } else { high = middle }
        }
        let run = runs[low - 1]
        guard run.list >= 0 else { return run.fileLine }
        let list = lists[run.list]
        let offset = line - run.row
        return run.fileLine + offset + list.extraLines(inRows: run.listRow..<run.listRow + offset)
    }

    /// The row holding a file line, from 0, as `LineDocument.line(containingFileLine:)` gives it; past the end, the
    /// row it would be.
    public func line(containingFileLine fileLine: Int) -> Int {
        guard let runs else { return fileLine }
        guard fileLine < fileLines else { return rows + (fileLine - fileLines) }
        // The last run starting at or before the file line.
        var low = 0, high = runs.count
        while low < high {
            let middle = (low + high) / 2
            if runs[middle].fileLine <= fileLine { low = middle + 1 } else { high = middle }
        }
        let run = runs[low - 1]
        guard run.list >= 0 else { return run.row }
        let list = lists[run.list]
        let first = list.fileLine(ofRow: run.listRow)
        return run.row + list.row(containingFileLine: first + (fileLine - run.fileLine)) - run.listRow
    }
}
