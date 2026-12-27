/// How line numbers move when lines are removed and added: what was removed, counted as before, and what was added,
/// counted as after. Removing applies first. For problems, expanded records and the selection, after deleting or
/// adding rows or replacing every line.
public struct LineMove: Sendable, Equatable {
    /// Lines removed, counted before the move. Sorted and apart.
    public let removed: [Range<Int>]
    /// Lines added, counted after the move. Sorted and apart.
    public let inserted: [Range<Int>]
    /// Lines removed before each range of `removed`, and lines added before each range of `inserted`, so a line moves
    /// in two binary searches however many ranges there are.
    private let removedBefore: [Int]
    private let insertedBefore: [Int]
    /// Where each range of `inserted` starts counted between removing and adding: a line there or later goes after it.
    private let insertedAt: [Int]

    public init(removed: [Range<Int>] = [], inserted: [Range<Int>] = []) {
        self.removed = removed.filter { !$0.isEmpty }
        self.inserted = inserted.filter { !$0.isEmpty }
        precondition(zip(self.removed, self.removed.dropFirst()).allSatisfy { $0.upperBound <= $1.lowerBound }
                     && zip(self.inserted, self.inserted.dropFirst()).allSatisfy { $0.upperBound <= $1.lowerBound },
                     "Ranges of lines must be in order and apart.")
        precondition((self.removed.first?.lowerBound ?? 0) >= 0 && (self.inserted.first?.lowerBound ?? 0) >= 0,
                     "Lines start at 0.")
        removedBefore = Self.before(self.removed)
        insertedBefore = Self.before(self.inserted)
        insertedAt = zip(self.inserted, insertedBefore).map { $0.lowerBound - $1 }
    }

    /// The lines in the ranges before each one, and last, in all of them.
    private static func before(_ ranges: [Range<Int>]) -> [Int] {
        var result = [0]
        result.reserveCapacity(ranges.count + 1)
        for range in ranges { result.append(result[result.count - 1] + range.count) }
        return result
    }

    /// The move back.
    public var inverse: LineMove { LineMove(removed: inserted, inserted: removed) }

    /// Where a line goes, or nil when it was removed.
    public func line(for old: Int) -> Int? {
        // The first removed range that ends after the line: the line is in it, or every range before it is before the line.
        let index = Self.partition(removed.count) { removed[$0].upperBound > old }
        if index < removed.count, removed[index].lowerBound <= old { return nil }
        let line = old - removedBefore[index]
        // Every added range that starts at or before the line, counted between removing and adding.
        let added = Self.partition(insertedAt.count) { insertedAt[$0] > line }
        return line + insertedBefore[added]
    }

    /// The first index in `0..<count` for which `isAfter` holds, which once it holds for one, holds for every later one.
    private static func partition(_ count: Int, _ isAfter: (Int) -> Bool) -> Int {
        var low = 0, high = count
        while low < high {
            let middle = (low + high) / 2
            if isAfter(middle) { high = middle } else { low = middle + 1 }
        }
        return low
    }

    /// Problems in line order, moved, without those on removed lines, which are counted.
    public func move(_ problems: [LineProblem]) -> (problems: [LineProblem], errors: Int, warnings: Int) {
        var kept: [LineProblem] = []
        kept.reserveCapacity(problems.count)
        var errors = 0, warnings = 0
        for problem in problems {
            if let line = line(for: problem.line) {
                kept.append(line == problem.line ? problem : problem.moved(to: line))
            } else if problem.diagnostic.severity == .error {
                errors += 1
            } else {
                warnings += 1
            }
        }
        return (kept, errors, warnings)
    }

    /// As `move(_:)`, for problems found in the document `before` indexes, moved into the document `after` indexes,
    /// the document after the move: in row mode their messages' file lines move with their rows' first file lines
    /// (`LineProblem.moved(to:from:to:)`), even for a problem whose row number stays. Without a scanner, as `move(_:)`.
    public func move(_ problems: [LineProblem], from before: FileLineIndex,
                     to after: FileLineIndex) -> (problems: [LineProblem], errors: Int, warnings: Int) {
        guard before.isRowMode || after.isRowMode else { return move(problems) }
        var kept: [LineProblem] = []
        kept.reserveCapacity(problems.count)
        var errors = 0, warnings = 0
        for problem in problems {
            if let line = line(for: problem.line) {
                kept.append(problem.moved(to: line, from: before, to: after))
            } else if problem.diagnostic.severity == .error {
                errors += 1
            } else {
                warnings += 1
            }
        }
        return (kept, errors, warnings)
    }
}
