import AppKit
import PlainviewKit

/// The list's find bar: searching every line in the background, going from match to match, and showing them.
extension RecordListView {
    func makeFindBar() -> ListFindBar {
        let bar = ListFindBar()
        bar.onChange = { [weak self] query in
            guard let self else { return }
            // The last query's search is no longer wanted. Its count stays for a moment, so typing
            // quickly does not flicker, then says it is searching until the search, after a pause, ends.
            cancelSearch()
            pendingSearch = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(100))
                guard !Task.isCancelled else { return }
                if !query.isEmpty { self?.findBar.count.stringValue = Self.searching }
                try? await Task.sleep(for: .milliseconds(100))
                guard !Task.isCancelled else { return }
                await self?.find(query)
            }
        }
        bar.onNext = { [weak self] in self?.findNext() }
        bar.onPrevious = { [weak self] in self?.findPrevious() }
        bar.onDone = { [weak self] in self?.hideFind() }
        return bar
    }

    /// Connects the Find menu, through the table. Called from `init`.
    func connectFindMenu() {
        tableView.onFind = { [weak self] action in
            switch action {
            case .showFindInterface: self?.showFind()
            case .nextMatch: self?.findNext()
            case .previousMatch: self?.findPrevious()
            default: break
            }
        }
    }

    /// Shows the find bar and puts the focus in its field. Opening it again searches for the query left in the field.
    public func showFind() {
        scrollView.findBarView = findBar
        if !scrollView.isFindBarVisible {
            // Closing dropped the matches: find the query left in the field again.
            let query = findBar.field.stringValue
            if !query.isEmpty {
                cancelSearch()
                pendingSearch = Task { [weak self] in await self?.find(query) }
            }
            scrollView.isFindBarVisible = true
            // The bar lies over the content, which gets a top inset for it. Move the rows down by
            // that inset, as the clip view stays where it was and would leave the first rows under the bar.
            let clip = scrollView.contentView
            clip.scroll(to: NSPoint(x: clip.bounds.minX, y: clip.bounds.minY - clip.contentInsets.top))
            scrollView.reflectScrolledClipView(clip)
        }
        tableView.window?.makeFirstResponder(findBar.field)
    }

    /// Hides the bar and drops the search, its matches and the highlight, so Find Next does nothing until Find.
    public func hideFind() {
        cancelSearch()
        matches = []
        shownQuery = nil
        findBar.show(count: "")
        scrollView.isFindBarVisible = false
        highlight = nil
        tableView.window?.makeFirstResponder(tableView)
    }

    /// Searches every line found so far in the background, as the find bar's buttons say, then selects the first match at or after the selection.
    public func find(_ query: String) async {
        await find(query, movesSelection: true)
    }

    /// Searches, then selects a match unless `movesSelection` is false, which only updates the matches and the count.
    /// After `movesSelection` false, the highlight moves to the new match on its line, or goes when the line no longer
    /// matches. Matches on lines the list no longer has, as after a save of a file another program changed, are dropped.
    func find(_ text: String, movesSelection: Bool) async {
        let query = FindQuery(text, matchesCase: findBar.matchesCase, wholeWords: findBar.wholeWords)
        guard !isClosed else { return }
        searchTask?.cancel()
        guard !text.isEmpty else {
            searchTask = nil
            matches = []
            shownQuery = nil
            highlight = nil
            findBar.show(count: "")
            return
        }
        let lines = self.lines
        let edits = self.edits
        let limit = findLimit ?? Self.searchLimit
        let searcher = self.searcher
        let task = Task.detached(priority: .userInitiated) {
            searcher(query, lines, edits, limit, { Task.isCancelled })
        }
        searchTask = task
        // The last count stays while a quick search runs, rather than flickering.
        let slow = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(100))
            guard !Task.isCancelled, let self, searchTask == task else { return }
            findBar.count.stringValue = Self.searching
        }
        var found = await task.value
        slow.cancel()
        // Cancelled by a newer search, or by closing the bar or the list.
        guard !task.isCancelled else { return }
        searchTask = nil
        let count = lineCount
        if let last = found.last, last.line >= count { found.removeAll { $0.line >= count } }
        // Before records' matches replace their lines', which changes the count.
        let atLimit = found.count >= limit
        let searchedTo = found.last?.line ?? -1
        found = withRecords(found, query: query, limit: limit)
        matches = found
        shownQuery = query
        shownAtLimit = atLimit
        findBar.show(count: Self.countText(found.count, atLimit: atLimit, isComplete: lines.isComplete))
        guard movesSelection else {
            // The highlighted line may have changed. One past the last match of a search that stopped at its limit
            // wasn't searched, so its highlight stays.
            if let highlight, !atLimit || highlight.line <= searchedTo {
                let match = found.first { $0.line == highlight.line }
                if match != highlight { self.highlight = match }
            }
            return
        }
        // From the selected line, or the highlighted one: that line while it matches, so typing more
        // or searching again after scanning stays put, or else the next line that does.
        let anchor = selectedLine ?? highlight?.line ?? 0
        if let match = found.first(where: { $0.line >= anchor }) ?? found.first { reveal(match) } else { highlight = nil }
    }

    /// Whether a search is running.
    var isSearching: Bool { searchTask != nil }

    /// After lines changed: while Find shows a query, finds it again, leaving the selection.
    func searchAgain() {
        guard !isClosed, scrollView.isFindBarVisible, !findBar.field.stringValue.isEmpty else { return }
        let query = findBar.field.stringValue
        cancelSearch()
        pendingSearch = Task { [weak self] in await self?.find(query, movesSelection: false) }
    }

    /// Stops the search waiting to start and the one running; neither changes anything after this.
    func cancelSearch() {
        pendingSearch?.cancel()
        pendingSearch = nil
        searchTask?.cancel()
        searchTask = nil
    }

    static let searching = "Searching…"

    /// "Not found", "1 line", "12,345 lines", or "100,000+ lines" when the search stopped at its limit (`atLimit`).
    /// While scanning, more lines may match: "Not found yet…" or "12,345+ lines…".
    static func countText(_ count: Int, atLimit: Bool, isComplete: Bool) -> String {
        let number = count.formatted(.number.grouping(.automatic))
        guard isComplete else { return count == 0 ? "Not found yet…" : "\(number)+ lines…" }
        switch count {
        case 0 where !atLimit: return "Not found"
        case 1 where !atLimit: return "1 line"
        default: return "\(number)\(atLimit ? "+" : "") lines"
        }
    }

    /// Selects the next matching line after the selection, wrapping to the first. Beeps when there is none.
    public func findNext() {
        let current = selectedLine ?? -1
        guard let match = matches.first(where: { $0.line > current }) ?? matches.first else { return NSSound.beep() }
        reveal(match)
    }

    /// Selects the previous matching line before the selection, wrapping to the last. Beeps when there is none.
    public func findPrevious() {
        let current = selectedLine ?? Int.max
        guard let match = matches.last(where: { $0.line < current }) ?? matches.last else { return NSSound.beep() }
        reveal(match)
    }

    private func reveal(_ match: LineMatch) {
        highlight = match
        select(line: match.line)
        if let record = records[match.line] { reveal(match.range, in: record) } else { scrollSideways(to: match) }
    }
}
