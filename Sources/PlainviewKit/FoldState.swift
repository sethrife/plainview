import Foundation

/// Tracks which folds are collapsed. Never changes the text.
public struct FoldState: Sendable {
    public private(set) var folds: [Fold] = []
    private var collapsed: Set<Int> = []
    /// Hidden ranges, sorted and merged.
    public private(set) var hiddenRanges: [NSRange] = []

    public init() {}

    public func fold(atLine line: Int) -> Fold? {
        var low = 0
        var high = folds.count
        while low < high {
            let middle = (low + high) / 2
            if folds[middle].headerLine < line { low = middle + 1 } else { high = middle }
        }
        return low < folds.count && folds[low].headerLine == line ? folds[low] : nil
    }

    public func isCollapsed(_ fold: Fold) -> Bool { collapsed.contains(fold.id) }

    public mutating func toggle(_ fold: Fold) {
        if collapsed.remove(fold.id) == nil { collapsed.insert(fold.id) }
        rebuild()
    }

    /// Collapses every fold. One that encloses all the others stays as it is,
    /// because collapsing it would leave a single line.
    public mutating func collapseAll() {
        var targets = folds[...]
        if let first = folds.first, let last = folds.last, first != last,
           last.hiddenRange.location < NSMaxRange(first.hiddenRange) {
            targets = targets.dropFirst()
        }
        collapsed.formUnion(targets.map(\.id))
        rebuild()
    }

    public mutating func expandAll() {
        collapsed = []
        rebuild()
    }

    /// Replaces the folds, dropping collapsed entries that no longer exist.
    public mutating func setFolds(_ newFolds: [Fold]) {
        folds = newFolds
        collapsed.formIntersection(newFolds.map(\.id))
        rebuild()
    }

    /// Moves every fold to follow an edit, until freshly parsed folds arrive through `setFolds`.
    /// Folds whose hidden text was edited, or joined to the header line, expand.
    /// `editedRange` is in the new text; `delta` and `lineDelta` are the changes in length and line count.
    public mutating func applyEdit(editedRange: NSRange, delta: Int, lineDelta: Int = 0) {
        let start = editedRange.location
        let oldEnd = NSMaxRange(editedRange) - delta
        var stillCollapsed: Set<Int> = []
        folds = folds.compactMap { fold in
            var moved = fold
            let hidden = fold.hiddenRange
            if oldEnd <= fold.id {
                moved.id += delta
                moved.headerLine += lineDelta
                moved.hiddenRange.location += delta
            } else if start <= fold.id {
                return nil // The opening character itself was replaced.
            } else if oldEnd < hidden.location {
                moved.hiddenRange.location += delta
            } else if start < NSMaxRange(hidden) {
                guard start >= hidden.location, oldEnd <= NSMaxRange(hidden) else { return nil }
                moved.hiddenRange.length += delta
                return moved
            }
            if collapsed.contains(fold.id) { stillCollapsed.insert(moved.id) }
            return moved
        }
        collapsed = stillCollapsed
        rebuild()
    }

    /// Expands every fold hiding any part of `range`. Returns whether anything changed.
    public mutating func reveal(_ range: NSRange) -> Bool {
        let before = collapsed.count
        for fold in folds where collapsed.contains(fold.id) {
            let hidden = fold.hiddenRange
            if range.location < NSMaxRange(hidden) && max(NSMaxRange(range), range.location + 1) > hidden.location {
                collapsed.remove(fold.id)
            }
        }
        guard collapsed.count != before else { return false }
        rebuild()
        return true
    }

    /// The hidden range containing `offset`, if any.
    public func hiddenRange(containing offset: Int) -> NSRange? {
        var low = 0
        var high = hiddenRanges.count
        while low < high {
            let middle = (low + high) / 2
            if NSMaxRange(hiddenRanges[middle]) <= offset { low = middle + 1 } else { high = middle }
        }
        guard low < hiddenRanges.count, hiddenRanges[low].location <= offset else { return nil }
        return hiddenRanges[low]
    }

    private mutating func rebuild() {
        var merged: [NSRange] = []
        for fold in folds where collapsed.contains(fold.id) {
            if let last = merged.last, fold.hiddenRange.location <= NSMaxRange(last) {
                merged[merged.count - 1] = NSUnionRange(last, fold.hiddenRange)
            } else {
                merged.append(fold.hiddenRange)
            }
        }
        hiddenRanges = merged
    }
}
