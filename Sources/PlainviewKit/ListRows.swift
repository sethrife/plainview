/// Table rows for a list of lines in which a few lines are expanded. An expanded line keeps its own row and
/// adds filler rows after it, which its record's editor covers, so every row has the same height.
public struct ListRows: Sendable, Equatable {
    public static let limit = 10

    public struct Expansion: Sendable, Equatable {
        public fileprivate(set) var line: Int
        /// Rows the expanded record covers, its own included. At least 1.
        public fileprivate(set) var rows: Int
    }

    /// Where a row is: its line, and how far into that line's expansion (0 for the line's own row).
    public struct Place: Sendable, Equatable {
        public let line: Int
        public let offset: Int
        public init(line: Int, offset: Int) { self.line = line; self.offset = offset }
    }

    /// Sorted by line.
    public private(set) var expansions: [Expansion] = []

    public init() {}

    public var isFull: Bool { expansions.count >= Self.limit }

    public func expansion(ofLine line: Int) -> Expansion? { expansions.first { $0.line == line } }

    public func rowCount(lineCount: Int) -> Int { lineCount + expansions.reduce(0) { $0 + $1.rows - 1 } }

    public func row(ofLine line: Int) -> Int {
        line + expansions.lazy.filter { $0.line < line }.reduce(0) { $0 + $1.rows - 1 }
    }

    public func place(ofRow row: Int) -> Place {
        var extra = 0   // filler rows before `row`
        for expansion in expansions {
            let start = expansion.line + extra
            if row < start { break }
            if row < start + expansion.rows { return Place(line: expansion.line, offset: row - start) }
            extra += expansion.rows - 1
        }
        return Place(line: row - extra, offset: 0)
    }

    /// False when ten lines are already expanded, or this one is.
    @discardableResult
    public mutating func expand(line: Int, rows: Int) -> Bool {
        precondition(line >= 0, "Lines start at 0.")
        guard !isFull, expansion(ofLine: line) == nil else { return false }
        expansions.append(Expansion(line: line, rows: max(1, rows)))
        expansions.sort { $0.line < $1.line }
        return true
    }

    public mutating func collapse(line: Int) { expansions.removeAll { $0.line == line } }

    /// Moves the expansions with their lines. Expansions of removed lines go: remove their records first.
    public mutating func move(_ move: LineMove) {
        expansions = expansions.compactMap { expansion in
            guard let line = move.line(for: expansion.line) else { return nil }
            var moved = expansion
            moved.line = line
            return moved
        }
    }

    public mutating func setRows(_ rows: Int, forLine line: Int) {
        guard let index = expansions.firstIndex(where: { $0.line == line }) else { return }
        expansions[index].rows = max(1, rows)
    }
}
