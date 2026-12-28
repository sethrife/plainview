import AppKit
import PlainviewKit

/// A large line-based file, such as JSONL, as a list with one row per line. Rows are read from the document's
/// mapped lines, and from its changes (`edits`) for lines that were changed. The list holds no copy of the text.
///
/// In row mode (`LineList.scanner`), such as for CSV, a row may span several file lines: rows show the file line they
/// start on, line breaks inside them show as arrows, and Go to Line goes by file line (`select(fileLine:)`). The `line`
/// of the list's API is still the row.
@MainActor
public final class RecordListView: NSObject, TextSurface, NSTableViewDataSource, NSTableViewDelegate {
    /// Holds the table, and the find bar over it.
    public let scrollView: NSScrollView
    /// Empty, never shown and not editable: there only because every surface has a text view.
    public let textView: NSTextView
    /// One row per line.
    public let tableView: RecordTable
    /// The table, which takes the focus in the window.
    public var focusView: NSView { tableView }
    /// The lines found so far. Complete once scanning ends, when `onScanned` is called.
    public private(set) var lines: LineList
    let grammar: Grammar?
    /// Colors the rows for a type without a grammar, such as CSV. Setting it shows every row again.
    public var tokenizer: (any Tokenizer)? {
        didSet {
            cache.removeAllObjects()
            for record in records.values where grammar == nil { record.editor.controller.tokenizer = tokenizer }
            updateRows()
        }
    }
    /// The file lines of the document's rows, for this version of `lines` and `edits`, made when first asked for.
    /// Dropped whenever either changes, and before `lines` grows, so it never holds a copy of `lines` being changed.
    var fileLineCache: FileLineIndex?
    private let cache = NSCache<NSNumber, ShownRow>()
    private var scanTask: Task<Void, Never>?
    /// Whether `onScanned` has been called, for this list or lines that replaced it.
    private var hasReportedScan = false
    /// Whether `close()` was called, after which nothing changes.
    private(set) var isClosed = false

    // MARK: Expanded records (see RecordListView+Records.swift)

    /// Expands, collapses and checks records. Nil means nothing expands.
    public var expander: (any RecordExpander)?
    /// Options for expanding, read each time.
    public var options: () -> FormatOptions = { FormatOptions() }
    /// What a line's record needs from the rest of the file to expand, such as CSV's header labels for rows after the
    /// first, asked on expanding. The list adds the line's text (`RecordContext.original`) and the file's line break
    /// (`RecordContext.lineBreak`). Nil gives no labels (`RecordContext.none`).
    public var recordContext: ((Int) -> RecordContext)?
    /// Called after the first line's text may have changed: scanning found it, it was replaced, deleted, or lines came
    /// before it, or new lines replaced the list's (`replaceLines(_:edits:)`), such as after a save. A CSV header gives
    /// the labels.
    public var onHeaderChanged: (() -> Void)?
    /// Which lines are expanded, and the table rows they cover.
    public internal(set) var rows = ListRows()
    /// The expanded records, by line.
    var records: [Int: ExpandedRecordView] = [:]
    /// Shows a problem, such as why a line can't expand or a record can't collapse. Its range is in the line's text
    /// or the record's.
    public var onProblem: ((Diagnostic) -> Void)?
    /// Shows a message, such as the limit being reached.
    public var onNotice: ((String) -> Void)?
    /// A collapse changed a line: the line, and its new text.
    public var onLineChange: ((Int, String) -> Void)?
    /// A record was expanded, collapsed, restored, or its text changed.
    public var onRecordsChange: (() -> Void)?
    /// Called for the user's expanding: the row's button, Return and →. The window sets it to expand as an undo step,
    /// with `expand(line:)`. Nil expands at once.
    public var onExpandRequest: ((Int) -> Void)?
    /// Called for the user's collapsing: the row's button, ← and Escape in the record. The window sets it to collapse
    /// as an undo step, with `collapse(line:)`. Nil collapses at once.
    public var onCollapseRequest: ((Int) -> Void)?
    /// Called for the Delete key with the selected lines. Nil does nothing.
    public var onDeleteRequest: ((IndexSet) -> Void)?
    /// Escape in the table, not in a record, where it goes back to the table: true when it did something, such as
    /// stopping Format. Otherwise the table has it.
    public var onEscape: (() -> Bool)?
    /// Whether the user can't change records: the row's button and the keys expand, collapse and delete nothing, and
    /// no record's text can be typed in, such as while Format runs. `expand(line:)` and `collapse(line:)` still work.
    public var isReadOnly = false {
        didSet { for record in records.values { record.isReadOnly = isReadOnly } }
    }
    /// The query of the last search, while its matches are shown. Typing in a record finds it again there.
    /// Every place it is in the rows and the records is highlighted.
    var shownQuery: String? {
        didSet {
            guard shownQuery != oldValue else { return }
            for record in records.values { record.editor.controller.searchText = shownQuery }
            updateRows()
        }
    }
    /// Whether the last search stopped at its limit, for its count, which records' matches change.
    var shownAtLimit = false

    /// Changes to `lines` not yet saved: the document's lines. Rows, copying and Find read through them. Setting it
    /// shows lines replaced; lines deleted or added go through `move(_:edits:)`, which moves what hangs off them.
    /// In row mode, a replaced row may span more or fewer file lines than before: the problems, the records and the
    /// gutter follow the file lines of the rows after it.
    public var edits = LineEdits() {
        didSet {
            guard edits != oldValue else { return }
            // The file lines before, for the problems' messages, while the cache, if any, still holds them.
            let before = lines.scanner != nil && !isHoldingUpdates && !problems.isEmpty
                ? fileLineCache ?? FileLineIndex(LineDocument(lines: lines, edits: oldValue)) : nil
            fileLineCache = nil
            for line in Set(oldValue.changedLines).union(edits.changedLines) where oldValue.replacement(ofLine: line) != edits.replacement(ofLine: line) {
                cache.removeObject(forKey: line as NSNumber)
            }
            guard !isHoldingUpdates else { return }
            if let before { renumberProblems(from: before) }
            renumberRecords()
            updateGutter()
            updateRows()
            searchAgain()
            if headerSource(edits: oldValue, lines: lines) != headerSource(edits: edits, lines: lines) { onHeaderChanged?() }
        }
    }

    /// The font of the rows' text. Changing it sets the row height and shows every row again.
    public var font: NSFont {
        didSet {
            guard font != oldValue else { return }
            cache.removeAllObjects()
            widestText = 0
            tableView.rowHeight = Self.rowHeight(for: font)
            fontChanged()
            tableView.reloadData()
            layoutRecords()
        }
    }

    /// Whether long lines wrap in expanded records. The rows never wrap: they scroll sideways.
    public var wrapsLines = true {
        didSet {
            guard wrapsLines != oldValue else { return }
            for record in records.values { record.wrapsLines = wrapsLines }
            fitRecords()
        }
    }
    /// The width of the widest row text shown so far, which the column fits. It grows as rows are shown, as measuring
    /// every line of a large file would take long.
    private var widestText: CGFloat = 0
    /// Whether the column is about to be fitted to `widestText`.
    private var willFitColumn = false
    /// The width of the part of the table in sight, when last fitted.
    private var viewportWidth: CGFloat = 0

    /// The problem to show on each line: a dot, and the message for VoiceOver.
    public var problems: [Int: Diagnostic] = [:] { didSet { if !isHoldingUpdates { updateRows() } } }
    /// A match from Find, highlighted in its row.
    var highlight: LineMatch? { didSet { if !isHoldingUpdates { updateRows() } } }
    /// The document's number of lines found so far, the rows' lines: `lines` read through `edits`.
    public var lineCount: Int { edits.count(in: lines) }

    /// Where the line numbers end, wide enough for the number of the last row.
    private(set) var gutter = RecordRow.gutter(forRowCount: 0)
    /// Called when the selection changes, with the first selected line, zero-based, or nil when none is.
    public var onSelectLine: ((Int?) -> Void)?
    /// Called once scanning has found every line.
    public var onScanned: ((LineList) -> Void)?
    private(set) lazy var findBar = makeFindBar()
    var matches: [LineMatch] = []
    private var searchTask: Task<[LineMatch], Never>?
    private var pendingSearch: Task<Void, Never>?
    /// The most lines Find lists. Lowered in tests.
    static var searchLimit = 100_000
    /// This list's limit instead of `searchLimit`, in tests.
    var findLimit: Int?
    typealias Searcher = @Sendable (String, LineList, LineEdits, Int, () -> Bool) -> [LineMatch]
    /// Finds the matching lines, off the main thread. Slowed down in tests.
    var searcher: Searcher = { LineSearch.lines(containing: $0, in: $1, edits: $2, limit: $3, isCancelled: $4) }

    /// The first selected line, zero-based, or nil when none is.
    public var selectedLine: Int? { tableView.selectedRow >= 0 ? rows.place(ofRow: tableView.selectedRow).line : nil }
    /// A line, zero-based, to select once scanning reaches it, or ends. Nil when no line is waiting. A file line
    /// from `select(fileLine:)` in row mode (`pendingLineIsFileLine`).
    public internal(set) var pendingLine: Int? {
        didSet {
            if pendingLine == nil { pendingLineIsFileLine = false }
            if pendingLine != oldValue { onPendingLineChange?(pendingLine) }
        }
    }
    /// Whether `pendingLine` is a file line, which stays when lines move, rather than a line.
    var pendingLineIsFileLine = false
    /// Called when a line starts waiting for the scan, from `select(line:)`, and with nil once it is selected,
    /// a row is chosen instead, or the list closes.
    public var onPendingLineChange: ((Int?) -> Void)?
    /// Whether a line waited for the scan, such as from Go to Line. The search after scanning then leaves the selection.
    private var aLineWaitedForTheScan = false

    /// Lists `lines`. Scanning finds the rest of them in the background, starting now from where they were scanned to.
    /// `grammar` colors the rows.
    public init(lines: LineList, grammar: Grammar?, font: NSFont) {
        self.lines = lines
        self.grammar = grammar
        self.font = font
        // TextKit 1, which is lighter, as the text view is never used.
        textView = NSTextView(usingTextLayoutManager: false)
        textView.isEditable = false
        tableView = RecordTable()
        scrollView = NSScrollView(frame: NSRect(x: 0, y: 0, width: 700, height: 500))
        super.init()
        cache.countLimit = 5000
        cache.totalCostLimit = 8_000_000   // UTF-16 units

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("line"))
        column.resizingMask = .autoresizingMask
        tableView.addTableColumn(column)
        tableView.headerView = nil
        tableView.style = .plain
        tableView.intercellSpacing = .zero
        tableView.gridStyleMask = []
        tableView.backgroundColor = .textBackgroundColor
        tableView.allowsMultipleSelection = true
        // `fitColumn()` sizes it, to the window's width or the widest row.
        tableView.columnAutoresizingStyle = .noColumnAutoresizing
        // Type-select would read rows until one matches, which takes long in a large file.
        tableView.allowsTypeSelect = false
        tableView.rowHeight = Self.rowHeight(for: font)
        tableView.dataSource = self
        tableView.delegate = self
        tableView.copiedText = { [weak self] in self?.copiedText() }
        tableView.onKey = { [weak self] key in self?.handle(key) ?? false }
        tableView.onFrameChange = { [weak self] widthChanged in
            guard let self else { return }
            // Fitting the records' rows to their text lays it out: once, when a live resize ends.
            if widthChanged, !tableView.isResizingLive { fitRecords() } else { layoutRecords() }
        }
        tableView.onLiveResizeEnd = { [weak self] in self?.fitRecords() }
        tableView.onLayout = { [weak self] in self?.layoutRecords() }
        connectFindMenu()
        scrollView.documentView = tableView
        tableView.sizeLastColumnToFit()
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = true
        scrollView.autohidesScrollers = true
        let clip = scrollView.contentView
        clip.postsFrameChangedNotifications = true
        clip.postsBoundsChangedNotifications = true
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(viewportResized), name: NSView.frameDidChangeNotification, object: clip)
        center.addObserver(self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification, object: clip)
        gutter = RecordRow.gutter(forRowCount: largestLineNumber)
        startScan()
    }

    /// Stops scanning and searching, such as when the window replaces this surface. Nothing changes after this.
    public func close() {
        isClosed = true
        scanTask?.cancel()
        cancelSearch()
        pendingLine = nil
        removeRecordViews()
    }

    static func rowHeight(for font: NSFont) -> CGFloat {
        ceil(font.ascender - font.descender + font.leading) + 4
    }

    // MARK: Scanning

    /// Scans the rest of `lines` in the background, then reports them with `onScanned`, even when they were complete.
    /// In row mode, each chunk is whole rows found by the scanner from the last row's start, read past the chunk's end
    /// to the end of the last row starting in it.
    private func startScan() {
        let file = lines.file
        let scanned = lines.scanned
        let scanner = lines.scanner
        scanTask = Task { [weak self] in
            var offset = scanned
            while offset < file.data.count {
                let start = offset
                let end = min(start + LineFile.chunkSize, file.data.count)
                let hadRows = (self?.lineCount ?? 0) > 0
                if let scanner {
                    let scan = await Task.detached(priority: .userInitiated) {
                        file.data.withUnsafeBytes { scanner.scanRows(in: $0, from: start, until: end) }
                    }.value
                    guard let self, !Task.isCancelled else { return }
                    fileLineCache = nil
                    lines.add(scan)
                    offset = lines.scanned
                } else {
                    let (breaks, endings) = await Task.detached(priority: .userInitiated) {
                        file.lineBreaksAndEndings(in: start..<end)
                    }.value
                    guard let self, !Task.isCancelled else { return }
                    lines.add(breaks, endings: endings, through: end)
                    offset = end
                }
                guard let self else { return }
                tableView.noteNumberOfRowsChanged()
                updateGutter()
                selectPendingLine()
                // The first row, the header, was just found.
                if !hadRows, lineCount > 0 { onHeaderChanged?() }
            }
            guard let self, !Task.isCancelled else { return }
            await scanEnded()
        }
    }

    /// Once every line is known: shows them, selects a line that waited, reports them, and searches them all.
    private func scanEnded() async {
        tableView.noteNumberOfRowsChanged()
        updateGutter()
        selectPendingLine()
        hasReportedScan = true
        onScanned?(lines)
        // Only the lines found so far were searched. A line that waited for the scan stays selected.
        if scrollView.isFindBarVisible, !findBar.field.stringValue.isEmpty {
            await find(findBar.field.stringValue, movesSelection: !aLineWaitedForTheScan)
        }
    }

    /// Swaps in new lines, such as the file a save wrote, with the changes left after it. The document's lines keep
    /// their numbers, so the selection, the scroll position, the highlight and the problems stay; there may be fewer
    /// when another program changed the file between the save's write and its reading. After a save during which lines
    /// moved, `edits` reads the file before, and the document's lines may go past the new file's end. A scan still running
    /// stops; the new lines are reported with `onScanned` if the old ones never were. Does nothing once the list is
    /// closed.
    public func replaceLines(_ lines: LineList, edits: LineEdits) {
        guard !isClosed else { return }
        scanTask?.cancel()
        scanTask = nil
        let header = headerSource(edits: self.edits, lines: self.lines)
        fileLineCache = nil
        self.lines = lines
        cache.removeAllObjects()
        // Set without its own updates: every row is shown again below.
        withoutUpdates { self.edits = edits }
        // The document's lines, which may go past the file's end.
        let count = lineCount
        // A record on a line that is gone goes, without changing a line.
        for line in records.keys where line >= count { dropRecord(ofLine: line, updatesTable: false) }
        rebaseRecords()
        if problems.keys.contains(where: { $0 >= count }) { withoutUpdates { problems = problems.filter { $0.key < count } } }
        if let highlight, highlight.line >= count { withoutUpdates { self.highlight = nil } }
        matches.removeAll { $0.line >= count }
        renumberRecords()
        tableView.noteNumberOfRowsChanged()
        updateGutter()
        updateRows()
        layoutRecords()
        if header != headerSource(edits: edits, lines: lines) { onHeaderChanged?() }
        if !lines.isComplete {
            startScan()
        } else if !hasReportedScan {
            scanTask = Task { [weak self] in
                guard !Task.isCancelled else { return }
                await self?.scanEnded()
            }
        } else {
            selectPendingLine()
        }
    }

    /// Whether setting `edits`, `problems` or `highlight` leaves the rows to the caller.
    private var isHoldingUpdates = false

    func withoutUpdates(_ change: () -> Void) {
        isHoldingUpdates = true
        defer { isHoldingUpdates = false }
        change()
    }

    // MARK: Find

    private func makeFindBar() -> ListFindBar {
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
    private func connectFindMenu() {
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

    /// Searches every line found so far in the background, then selects the first match at or after the selection.
    public func find(_ query: String) async {
        await find(query, movesSelection: true)
    }

    /// Searches, then selects a match unless `movesSelection` is false, which only updates the matches and the count.
    /// After `movesSelection` false, the highlight moves to the new match on its line, or goes when the line no longer
    /// matches. Matches on lines the list no longer has, as after a save of a file another program changed, are dropped.
    private func find(_ query: String, movesSelection: Bool) async {
        guard !isClosed else { return }
        searchTask?.cancel()
        guard !query.isEmpty else {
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
    private func cancelSearch() {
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

    // MARK: Scrolling sideways

    /// How far the rows are scrolled sideways.
    var scrolledX: CGFloat { max(0, scrollView.contentView.bounds.minX) }

    /// Space after the widest row's text.
    private static let trailingSpace: CGFloat = 12

    /// Makes the column as wide as the window, or the widest text shown so far when that is wider.
    func fitColumn() {
        viewportWidth = scrollView.contentSize.width
        let width = max(viewportWidth, ceil(RecordRow.textStart(gutter: gutter) + widestText + Self.trailingSpace))
        guard let column = tableView.tableColumns.first, column.width != width || tableView.frame.width != width else { return }
        tableView.fittedWidth = width
        column.width = width
        tableView.setFrameSize(NSSize(width: width, height: tableView.frame.height))
    }

    /// Fits the column soon to a row's text when it is the widest so far. Not at once, as the table may be making rows.
    private func noteWidth(of shown: ShownRow) {
        guard shown.width > widestText else { return }
        widestText = shown.width
        guard !willFitColumn else { return }
        willFitColumn = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            willFitColumn = false
            if !isClosed { fitColumn() }
        }
    }

    @objc private func viewportResized() {
        guard !isClosed, scrollView.contentSize.width != viewportWidth else { return }
        fitColumn()
        if tableView.isResizingLive { layoutRecords() } else { fitRecords() }
    }

    /// Keeps the line numbers and the records in place while the text scrolls sideways.
    @objc private func scrolled() {
        guard !isClosed else { return }
        let x = scrolledX
        tableView.enumerateAvailableRowViews { rowView, _ in
            (rowView.view(atColumn: 0) as? RecordRow)?.scrolledX = x
        }
        layoutRecords()
    }

    /// Scrolls sideways so a match in a row shows: back to the start when it shows there too. One past the cut can't.
    private func scrollSideways(to match: LineMatch) {
        guard match.line < lineCount else { return }
        let shown = rowText(match.line)
        guard match.range.location < shown.length else { return }
        widestText = max(widestText, shown.width)
        fitColumn()
        let (start, end) = shown.edges(of: NSIntersectionRange(match.range, NSRange(location: 0, length: shown.length)))
        let clip = scrollView.contentView
        let room = clip.bounds.width - RecordRow.textStart(gutter: gutter)
        let margin = min(40, room / 4)
        guard start < clip.bounds.minX || end > clip.bounds.minX + room else { return }
        let x = end + margin <= room ? 0 : start < clip.bounds.minX || end - start > room - margin * 2 ? start - margin : end + margin - room
        clip.scroll(to: NSPoint(x: max(0, min(x, tableView.frame.width - clip.bounds.width)), y: clip.bounds.minY))
        scrollView.reflectScrolledClipView(clip)
    }

    // MARK: Rows

    /// The lines found so far, and the filler rows of expanded records.
    public func numberOfRows(in tableView: NSTableView) -> Int { rows.rowCount(lineCount: lineCount) }

    /// A row showing the line's number, colored text and problem, or nothing for a filler row.
    public func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let cell = tableView.makeView(withIdentifier: RecordRow.identifier, owner: nil) as? RecordRow ?? RecordRow()
        cell.onToggle = { [weak self] line in self?.toggle(line: line) }
        cell.scrolledX = scrolledX
        show(row: row, in: cell)
        return cell
    }

    /// VoiceOver skips filler rows.
    public func tableView(_ tableView: NSTableView, didAdd rowView: NSTableRowView, forRow row: Int) {
        rowView.setAccessibilityElement(rows.place(ofRow: row).offset == 0)
    }

    private func show(row: Int, in cell: RecordRow) {
        let place = rows.place(ofRow: row)
        guard place.offset == 0, place.line < lineCount else { return cell.showFiller() }
        show(line: place.line, in: cell)
    }

    func show(line row: Int, in cell: RecordRow) {
        let shown = rowText(row)
        var text = shown.text
        let record = records[row]
        // Every place the query is, and the match itself, which may run past the cut and is marked up to it; never on
        // the "…". An expanded record shows its own.
        if record == nil {
            noteWidth(of: shown)
            var found = shownQuery.map { RowText.matches(of: $0, in: text.string) } ?? []
            if let highlight, highlight.line == row { found.append(highlight.range) }
            found = found.map { NSIntersectionRange($0, NSRange(location: 0, length: shown.length)) }.filter { $0.length > 0 }
            if !found.isEmpty {
                let marked = NSMutableAttributedString(attributedString: text)
                for range in found { marked.addAttributes(RowText.matchAttributes, range: range) }
                text = marked
            }
        }
        let toggle: RecordRow.Toggle = if record != nil { .expanded }
            else if let expander, !expander.isBlankRow(shown.text.string) { .collapsed }
            else { .none }
        // An expanded record's own problems, as it is now, replace the line's.
        let problem = record != nil ? record?.problem : problems[row]
        cell.show(line: row, number: fileLines.fileLine(ofLine: row) + 1, text: text, problem: problem, gutter: gutter,
                  toggle: toggle)
    }

    /// The type of the event being handled, if any.
    var currentEventType: () -> NSEvent.EventType? = { NSApp?.currentEvent?.type }

    /// A filler row chosen chooses its record's row, or with the keyboard, going down from that row, the next line's.
    public func tableView(_ tableView: NSTableView, selectionIndexesForProposedSelection proposed: IndexSet) -> IndexSet {
        guard !rows.expansions.isEmpty else { return proposed }
        let current = tableView.selectedRowIndexes
        // A drag, and the mouse going up, choose rows as the click did.
        let isClick = currentEventType().map { [.leftMouseDown, .leftMouseDragged, .leftMouseUp].contains($0) } ?? false
        let count = numberOfRows(in: tableView)
        var chosen = IndexSet()
        for row in proposed {
            let place = rows.place(ofRow: row)
            guard place.offset > 0 else {
                chosen.insert(row)
                continue
            }
            let own = row - place.offset
            let next = own + (rows.expansion(ofLine: place.line)?.rows ?? 1)
            let goesDown = !isClick && !current.contains(row) && current.contains(own) && !current.contains(next)
            chosen.insert(goesDown && next < count ? next : own)
        }
        return chosen
    }

    /// Reports the new selection, which replaces a line waiting for the scan.
    public func tableViewSelectionDidChange(_ notification: Notification) {
        // A row chosen meanwhile replaces a line waiting for the scan.
        pendingLine = nil
        onSelectLine?(selectedLine)
    }

    private func rowText(_ row: Int) -> ShownRow {
        if let cached = cache.object(forKey: row as NSNumber) { return cached }
        if let changed = edits.replacement(ofLine: row) {
            let made = ShownRow(text: attributed(changed, row: row),
                                length: min(changed.utf16.count, RowText.maxLength))
            cache.setObject(made, forKey: row as NSNumber, cost: made.text.length)
            return made
        }
        // Read where the line comes from: this file, or another one.
        guard let (list, line) = edits.place(ofLine: row, in: lines) else { preconditionFailure("A row is text or read from a file.") }
        let range = list.byteRange(ofLine: line)
        let bytes = Self.shownBytes(of: range)
        // A character split at the end of the bytes becomes U+FFFD there, which is past the cut.
        let start = String(decoding: list.file.data[bytes], as: UTF8.self)
        let length = start.utf16.count
        let isCut = bytes != range || length > RowText.maxLength
        let made = ShownRow(text: attributed(start, isCut: isCut, row: row),
                            length: min(length, RowText.maxLength))
        cache.setObject(made, forKey: row as NSNumber, cost: made.text.length)
        return made
    }

    private func attributed(_ text: String, isCut: Bool = false, row: Int) -> NSAttributedString {
        RowText.attributed(text, isCut: isCut, grammar: grammar, tokenizer: tokenizer, isFirstRow: row == 0,
                           showsLineBreaks: lines.scanner != nil, font: font)
    }

    /// The text a row of a line shows, cut as it is cut there.
    public func rowTextForTesting(_ row: Int) -> String { rowText(row).text.string }

    /// Forgets every row's text, such as after lines moved, which changes which line each row shows.
    func clearRowCache() { cache.removeAllObjects() }

    /// The start of a line's bytes that a row shows: enough for `RowText.maxLength` UTF-16 units,
    /// as a character is at most 4 bytes, so a huge line is never decoded whole.
    static func shownBytes(of line: Range<Int>) -> Range<Int> {
        line.lowerBound..<min(line.upperBound, line.lowerBound + RowText.maxLength * 4)
    }

    /// Shows the problems, the highlight and the gutter again in every row the table has made,
    /// including those made ahead of scrolling.
    func updateRows() {
        let count = numberOfRows(in: tableView)
        tableView.enumerateAvailableRowViews { rowView, row in
            guard row < count, let cell = rowView.view(atColumn: 0) as? RecordRow else { return }
            show(row: row, in: cell)
            rowView.setAccessibilityElement(rows.place(ofRow: row).offset == 0)
        }
    }

    private func selectPendingLine() {
        guard let pendingLine else { return }
        if pendingLineIsFileLine { select(fileLine: pendingLine) } else { select(line: pendingLine) }
    }

    /// The number the last row shows: the file line it starts on, counted from 1, or 0 with no rows.
    private var largestLineNumber: Int {
        let count = lineCount
        return count == 0 ? 0 : fileLines.fileLine(ofLine: count - 1) + 1
    }

    /// Fits the gutter to the number the last row shows.
    func updateGutter() { updateGutter(rowCount: largestLineNumber) }

    /// Widens the gutter when the largest line number, the row count without a scanner, gains a digit.
    func updateGutter(rowCount: Int) {
        let wanted = RecordRow.gutter(forRowCount: rowCount)
        guard wanted != gutter else { return }
        gutter = wanted
        updateRows()
        fitColumn()
        fitRecords()
    }

    /// Selects a line, or the last row past the end, and scrolls to it. A line that scanning hasn't reached yet
    /// is selected once it does, or once scanning ends.
    public func select(line: Int) {
        let count = lineCount
        guard line < count || lines.isComplete else {
            pendingLine = line
            pendingLineIsFileLine = false
            aLineWaitedForTheScan = true
            return
        }
        pendingLine = nil
        guard count > 0 else { return }
        let row = rows.row(ofLine: min(max(0, line), count - 1))
        tableView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        tableView.scrollRowToVisible(row)
    }

    /// Selects the line holding a file line, zero-based, and scrolls to it, as for Go to Line: the line itself without a
    /// scanner. Past the end, the last row. A file line that scanning hasn't reached yet is selected once it does, or
    /// once scanning ends, waiting as `pendingLine`.
    public func select(fileLine: Int) {
        guard lines.scanner != nil else { return select(line: fileLine) }
        let line = fileLines.line(containingFileLine: max(0, fileLine))
        guard line < lineCount || lines.isComplete else {
            pendingLine = fileLine
            pendingLineIsFileLine = true
            aLineWaitedForTheScan = true
            return
        }
        select(line: line)
    }

    // MARK: File lines

    /// The file lines of the document's rows as they are now (`FileLineIndex`), made once per version of `lines` and
    /// `edits`, so the gutter, Go to Line and moving problems look rows up quickly.
    public var fileLines: FileLineIndex {
        if let fileLineCache { return fileLineCache }
        let index = FileLineIndex(LineDocument(lines: lines, edits: edits))
        fileLineCache = index
        return index
    }

    /// The file line, zero-based, where a line's row starts: the line itself without a scanner.
    public func fileLine(ofLine line: Int) -> Int { fileLines.fileLine(ofLine: line) }

    /// The line whose row holds a file line, zero-based: the file line itself without a scanner.
    public func line(containingFileLine fileLine: Int) -> Int { fileLines.line(containingFileLine: fileLine) }

    /// Where the first line's text comes from, which tells when it may have changed (`onHeaderChanged`): its new text,
    /// or the file and line it is read from. Nil with no lines.
    struct HeaderSource: Equatable {
        var text: String?
        var file: UUID?
        var line: Int?
    }

    func headerSource(edits: LineEdits, lines: LineList) -> HeaderSource? {
        guard edits.count(in: lines) > 0 else { return nil }
        if let text = edits.replacement(ofLine: 0) { return HeaderSource(text: text) }
        guard let (list, line) = edits.place(ofLine: 0, in: lines) else { return nil }
        return HeaderSource(file: list.file.id, line: line)
    }

    /// After file lines may have changed, such as when a row before a problem's gains a line break: each problem's
    /// message names the file line it named, moved as far as its row's first file line moved since `before`.
    private func renumberProblems(from before: FileLineIndex) {
        let after = fileLines
        withoutUpdates {
            problems = Dictionary(uniqueKeysWithValues: problems.map { line, problem in
                (line, LineProblem(line: line, diagnostic: problem).moved(to: line, from: before, to: after).diagnostic)
            })
        }
    }

    /// After file lines may have changed, such as when rows before a record gain a line break: each record's row
    /// starts where it does now, which its label and problem name.
    func renumberRecords() {
        guard lines.scanner != nil else { return }
        for record in records.values {
            let fileLine = fileLines.fileLine(ofLine: record.line)
            if fileLine != record.fileLine { record.move(toLine: record.line, fileLine: fileLine) }
        }
    }

    /// Whether the selected row, the first of several, shows at least in part.
    public var isSelectionVisible: Bool {
        let row = tableView.selectedRow
        return row >= 0 && tableView.rect(ofRow: row).intersects(tableView.visibleRect)
    }

    /// Scrolls so the selected row, the first of several, shows. Call after the list was resized: the table's height
    /// follows the scroll view's until it is next tiled, which would leave the last rows out of reach.
    public func scrollSelectionToVisible() {
        let row = tableView.selectedRow
        guard row >= 0 else { return }
        tableView.tile()
        tableView.scrollRowToVisible(row)
    }

    /// The selected lines: each line once, though its record covers several rows.
    public var selectedLines: IndexSet {
        let selected = tableView.selectedRowIndexes
        guard !rows.expansions.isEmpty else { return selected }
        var lines = IndexSet()
        // A run of rows is a run of lines.
        for run in selected.rangeView {
            lines.insert(integersIn: rows.place(ofRow: run.lowerBound).line...rows.place(ofRow: run.upperBound - 1).line)
        }
        return lines
    }

    /// The most bytes Copy puts on the pasteboard.
    public static let copyLimit = 64 << 20

    /// The selected lines, with their changes. A run of rows is copied as pieces: stretches of lines next to each other
    /// in a file, as its bytes, line ends and all, and lines of new text, which changed expanded records count as,
    /// copied as they would be saved (`expandedSavedLines()`). Pieces of a run are joined with the ending of the file
    /// line before the join, `\r\n` or `\n`, or for a line without one (new text, or a last line without a break),
    /// with the ending new lines get in this file (`LineList.defaultEnding`), as a save would write them. Runs apart are
    /// joined with `\n`. Nil when that is more than `limit` bytes in all, which is found piece by piece, so a huge
    /// selection, such as Select All, is refused without measuring it all.
    public func copiedText(limit: Int = copyLimit) -> String? {
        let saved = records.isEmpty ? [:] : expandedSavedLines()
        let newEnding = lines.defaultEnding
        var runs: [[CopiedPiece]] = []
        var size = 0
        for run in selectedLines.rangeView {
            if !runs.isEmpty { size += 1 }
            let pieces = pieces(of: run, saved: saved, newEnding: newEnding)
            for (index, piece) in pieces.enumerated() {
                size += piece.size + (index < pieces.count - 1 ? piece.ending.count : 0)
                if size > limit { return nil }
            }
            runs.append(pieces)
        }
        // One buffer, decoded once: every piece is whole lines, so no character is split between pieces.
        var bytes: [UInt8] = []
        bytes.reserveCapacity(size)
        for (index, pieces) in runs.enumerated() {
            if index > 0 { bytes.append(0x0A) }
            for (number, piece) in pieces.enumerated() {
                switch piece.content {
                case .bytes(let data, let range): bytes.append(contentsOf: data[range])
                case .text(let text): bytes.append(contentsOf: text.utf8)
                }
                if number < pieces.count - 1 { bytes.append(contentsOf: piece.ending) }
            }
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    /// A piece of a run of copied rows (`copiedText(limit:)`), and the line ending that follows it when more follows.
    private struct CopiedPiece {
        enum Content {
            /// Lines next to each other in a file: their bytes, from the start of the first to the end of the last.
            case bytes(Data, Range<Int>)
            /// A line of new text, or a changed expanded record's saved line.
            case text(String)
        }

        let content: Content
        let ending: Data

        var size: Int {
            switch content {
            case .bytes(_, let range): range.count
            case .text(let text): text.utf8.count
            }
        }
    }

    /// A run of lines as pieces: the stretches of the files they are read from, split around the lines of changed
    /// expanded records (`saved`), and lines of new text.
    private func pieces(of run: Range<Int>, saved: [Int: String], newEnding: Data) -> [CopiedPiece] {
        func ending(_ list: LineList, _ line: Int) -> Data {
            let ending = list.ending(ofLine: line)
            return ending.isEmpty ? newEnding : ending
        }
        func ending(of origin: LineOrigin?) -> Data {
            guard let (list, line) = origin?.place(in: lines) else { return newEnding }
            return ending(list, line)
        }
        func bytes(_ list: LineList, _ range: Range<Int>) -> CopiedPiece {
            let start = list.byteRange(ofLine: range.lowerBound).lowerBound
            let end = list.byteRange(ofLine: range.upperBound - 1).upperBound
            return CopiedPiece(content: .bytes(list.file.data, start..<end), ending: ending(list, range.upperBound - 1))
        }
        let savedLines = saved.keys.filter(run.contains).sorted()
        var result: [CopiedPiece] = []
        var line = run.lowerBound
        for segment in edits.segments(in: lines, for: run) {
            switch segment {
            case .text(let text, let origin):
                result.append(CopiedPiece(content: .text(saved[line] ?? text), ending: ending(of: origin)))
                line += 1
            case .lines(let list, let range):
                var from = range.lowerBound
                for savedLine in savedLines where savedLine >= line && savedLine < line + range.count {
                    let at = range.lowerBound + savedLine - line
                    if at > from { result.append(bytes(list, from..<at)) }
                    result.append(CopiedPiece(content: .text(saved[savedLine]!), ending: ending(list, at)))
                    from = at + 1
                }
                if from < range.upperBound { result.append(bytes(list, from..<range.upperBound)) }
                line += range.count
            }
        }
        return result
    }
}

extension NSAttributedString.Key {
    /// Marks the match from Find in a row's text.
    static let plainviewFindMatch = NSAttributedString.Key("PlainviewFindMatch")
}

/// A row's colored text, and how much of it is the line, without a "…" after a cut.
private final class ShownRow {
    let text: NSAttributedString
    let length: Int

    init(text: NSAttributedString, length: Int) {
        self.text = text
        self.length = length
    }

    /// How wide the text is drawn. Measured when first asked for.
    lazy var width: CGFloat = ceil(CTLineGetTypographicBounds(CTLineCreateWithAttributedString(text), nil, nil, nil))

    /// Where a part of the text starts and ends, from the text's start.
    func edges(of range: NSRange) -> (start: CGFloat, end: CGFloat) {
        let line = CTLineCreateWithAttributedString(text)
        return (CTLineGetOffsetForStringIndex(line, range.location, nil), CTLineGetOffsetForStringIndex(line, NSMaxRange(range), nil))
    }
}

/// A key the list handles in its table.
public enum ListKey: Sendable {
    /// Return or Enter, and →: expand the selected line.
    case `return`, right
    /// ←: collapse the selected line.
    case left
    /// Tab: move into the selected line's expanded record.
    case tab
    /// Delete or Forward Delete: delete the selected rows.
    case delete
    /// Escape: whatever `RecordListView.onEscape` does, such as stopping Format.
    case escape
}

/// The table, which copies whole lines and handles the Find menu and the keys for the list.
public final class RecordTable: NSTableView, NSMenuItemValidation {
    /// The text to copy, or nil when there is too much of it.
    var copiedText: (() -> String?)?
    /// Find, Find Next and Find Previous, handled by the list.
    var onFind: ((NSTextFinder.Action) -> Void)?
    /// Handles a key, returning false to leave it to the table.
    var onKey: ((ListKey) -> Bool)?
    /// The frame changed, and whether its width did.
    var onFrameChange: ((_ widthChanged: Bool) -> Void)?
    /// A live resize of the window ended.
    var onLiveResizeEnd: (() -> Void)?
    /// Whether the window is being resized live.
    private(set) var isResizingLive = false
    /// The table laid itself out.
    var onLayout: (() -> Void)?
    static let findActions: [NSTextFinder.Action] = [.showFindInterface, .nextMatch, .previousMatch]

    /// Whether the list handled the key.
    @discardableResult
    public func handle(key: ListKey) -> Bool { onKey?(key) ?? false }

    public override func keyDown(with event: NSEvent) {
        let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
        let key: ListKey? = switch event.keyCode {
        case 36, 76: .return
        case 124: .right
        case 123: .left
        case 48: .tab
        case 51, 117: .delete
        case 53: .escape
        default: nil
        }
        if modifiers.isEmpty, let key, handle(key: key) { return }
        super.keyDown(with: event)
    }

    /// The column's width, which the table keeps: AppKit otherwise changes its width along with the window's.
    var fittedWidth: CGFloat?

    public override func setFrameSize(_ newSize: NSSize) {
        let newSize = NSSize(width: fittedWidth ?? newSize.width, height: newSize.height)
        let widthChanged = newSize.width != frame.width
        super.setFrameSize(newSize)
        onFrameChange?(widthChanged)
    }

    public override func setFrameOrigin(_ newOrigin: NSPoint) {
        super.setFrameOrigin(newOrigin)
        onFrameChange?(false)
    }

    public override func layout() {
        super.layout()
        onLayout?()
    }

    public override func viewWillStartLiveResize() {
        super.viewWillStartLiveResize()
        isResizingLive = true
    }

    public override func viewDidEndLiveResize() {
        super.viewDidEndLiveResize()
        isResizingLive = false
        onLiveResizeEnd?()
    }

    @objc func copy(_ sender: Any?) {
        guard !selectedRowIndexes.isEmpty else { return }
        guard let text = copiedText?() else {
            NSSound.beep()
            return
        }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    /// Hands Find, Find Next and Find Previous to the list. NSResponder declares this; text views handle it themselves.
    public override func performTextFinderAction(_ sender: Any?) {
        guard let item = sender as? NSValidatedUserInterfaceItem, let action = NSTextFinder.Action(rawValue: item.tag),
              Self.findActions.contains(action) else { return }
        onFind?(action)
    }

    /// Copy needs a selected row; the Find items need the list.
    public func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(copy(_:)): !selectedRowIndexes.isEmpty
        case #selector(performTextFinderAction(_:)):
            onFind != nil && NSTextFinder.Action(rawValue: item.tag).map(Self.findActions.contains) == true
        default: super.validateUserInterfaceItem(item)
        }
    }
}

/// One row: the problem dot, the line number, the button that expands or collapses the record, and the colored line,
/// laid out like the editor's gutter. A filler row, under an expanded record, shows nothing.
public final class RecordRow: NSTableCellView {
    static let identifier = NSUserInterfaceItemIdentifier("RecordRow")
    let number = NSTextField(labelWithString: "")
    let content = RowTextView()
    let dot = ProblemDot()
    /// ▸ or ▾, as in the editor's gutter.
    let toggle = NSButton()
    /// The button's state.
    enum Toggle { case none, collapsed, expanded }
    /// Called with the row's line when its button is clicked.
    var onToggle: ((Int) -> Void)?
    private var line = 0
    private var toggleStart: NSLayoutConstraint!
    /// The row's text with its token colors, shown unless the row is selected.
    private var coloredText = NSAttributedString()
    private var numberEdge: NSLayoutConstraint!
    private var numberStart: NSLayoutConstraint!
    private var dotStart: NSLayoutConstraint!
    private var textStart: NSLayoutConstraint!
    private var contentStart: NSLayoutConstraint!
    /// Holds `content`, cut off where the gutter ends, which text scrolled sideways goes under.
    private let textArea = NSView()
    private var gutter: CGFloat = 34
    /// How far the list is scrolled sideways: the gutter's parts move right by it, staying in sight.
    var scrolledX: CGFloat = 0 { didSet { if scrolledX != oldValue { place() } } }
    static let numberFont = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)
    static let expandedImage = NSImage(systemSymbolName: "chevron.down", accessibilityDescription: nil)
    static let collapsedImage = NSImage(systemSymbolName: "chevron.right", accessibilityDescription: nil)

    /// Where the line numbers end for a list of `count` rows: at 34 as in the editor's gutter,
    /// or further for numbers of more than three digits, which start at 10, after the dot.
    /// Measured without the label's inset, as the layout places the label by its alignment rect, which is the digits.
    static func gutter(forRowCount count: Int) -> CGFloat {
        let digits = String(repeating: "0", count: max(3, String(count).count)) as NSString
        return max(34, 10 + ceil(digits.size(withAttributes: [.font: numberFont]).width))
    }

    /// Where the rows' text starts, for numbers ending at `gutter`. Expanded records start here too.
    static func textStart(gutter: CGFloat) -> CGFloat { gutter + 22 }

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 700, height: 20))
        identifier = Self.identifier
        number.font = Self.numberFont
        number.textColor = .tertiaryLabelColor
        number.alignment = .right
        textArea.clipsToBounds = true
        textArea.translatesAutoresizingMaskIntoConstraints = false
        addSubview(textArea)
        for view in [number, content, dot] {
            view.translatesAutoresizingMaskIntoConstraints = false
            // VoiceOver reads the row as one, from its label.
            view.setAccessibilityElement(false)
            (view === content ? textArea : self).addSubview(view)
        }
        toggle.translatesAutoresizingMaskIntoConstraints = false
        toggle.isBordered = false
        toggle.bezelStyle = .inline
        toggle.imagePosition = .imageOnly
        toggle.imageScaling = .scaleProportionallyDown
        toggle.contentTintColor = .secondaryLabelColor
        toggle.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 9, weight: .semibold)
        toggle.target = self
        toggle.action = #selector(toggled)
        toggle.refusesFirstResponder = true
        addSubview(toggle)
        toggleStart = toggle.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Self.gutter(forRowCount: 0) + 4)
        // The same places as in the editor's gutter: dot at 4, numbers ending at 34, text from 56.
        // The numbers end further right when they have more than three digits.
        numberEdge = number.trailingAnchor.constraint(equalTo: leadingAnchor, constant: 34)
        numberStart = number.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10)
        dotStart = dot.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4)
        textStart = textArea.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 56)
        contentStart = content.leadingAnchor.constraint(equalTo: textArea.leadingAnchor)
        NSLayoutConstraint.activate([
            numberEdge, numberStart, dotStart, textStart, contentStart, toggleStart,
            textArea.trailingAnchor.constraint(equalTo: trailingAnchor),
            textArea.topAnchor.constraint(equalTo: topAnchor),
            textArea.bottomAnchor.constraint(equalTo: bottomAnchor),
            toggle.widthAnchor.constraint(equalToConstant: 14),
            toggle.heightAnchor.constraint(equalToConstant: 14),
            toggle.centerYAnchor.constraint(equalTo: centerYAnchor),
            dot.centerYAnchor.constraint(equalTo: centerYAnchor),
            dot.widthAnchor.constraint(equalToConstant: 6),
            dot.heightAnchor.constraint(equalToConstant: 6),
            number.centerYAnchor.constraint(equalTo: centerYAnchor),
            content.centerYAnchor.constraint(equalTo: textArea.centerYAnchor),
        ])
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not supported") }

    /// Shows a line: `number` is the line number shown, and named for VoiceOver, `line + 1` when nil.
    func show(line: Int, number shown: Int? = nil, text: NSAttributedString, problem: Diagnostic?, gutter: CGFloat,
              toggle state: Toggle = .none) {
        self.line = line
        let shown = shown ?? line + 1
        if self.gutter != gutter {
            self.gutter = gutter
            place()
        }
        number.stringValue = "\(shown)"
        coloredText = text
        showText()
        dot.isHidden = problem == nil
        if let problem { dot.severity = problem.severity }
        toggle.isHidden = state == .none
        if state != .none {
            let isExpanded = state == .expanded
            let label = "\(isExpanded ? "Collapse" : "Expand") record on line \(shown)"
            // The button's label names the line; the images are shared.
            toggle.image = isExpanded ? Self.expandedImage : Self.collapsedImage
            toggle.setAccessibilityLabel(label)
        }
        setAccessibilityElement(true)
        setAccessibilityLabel("Line \(shown): \(RowText.spoken(text))" + (problem.map { ". \($0.message)" } ?? ""))
    }

    /// Places the gutter's parts and the text for the gutter's width and how far the list is scrolled sideways.
    private func place() {
        numberEdge.constant = scrolledX + gutter
        numberStart.constant = scrolledX + 10
        dotStart.constant = scrolledX + 4
        toggleStart.constant = scrolledX + gutter + 4
        textStart.constant = scrolledX + Self.textStart(gutter: gutter)
        contentStart.constant = -scrolledX
    }

    /// Nothing, under an expanded record, and nothing for VoiceOver.
    func showFiller() {
        number.stringValue = ""
        coloredText = NSAttributedString()
        showText()
        dot.isHidden = true
        toggle.isHidden = true
        setAccessibilityElement(false)
        setAccessibilityLabel(nil)
    }

    @objc private func toggled() { onToggle?(line) }

    /// Emphasized in a selected row, which shows the text in one color.
    public override var backgroundStyle: NSView.BackgroundStyle {
        didSet { showText() }
    }

    /// The colored text, or on the accent color of a selected row, the text in one color that reads there.
    /// A match from Find stays black on its find color.
    private func showText() {
        guard backgroundStyle == .emphasized else {
            content.attributedStringValue = coloredText
            return
        }
        let plain = NSMutableAttributedString(attributedString: coloredText)
        let all = NSRange(location: 0, length: plain.length)
        plain.addAttribute(.foregroundColor, value: NSColor.alternateSelectedControlTextColor, range: all)
        coloredText.enumerateAttribute(.plainviewFindMatch, in: all) { match, range, _ in
            if match != nil { plain.addAttribute(.foregroundColor, value: NSColor.black, range: range) }
        }
        content.attributedStringValue = plain
    }
}

/// The dot for a problem, red for an error and orange for a warning, in the colors of the current appearance.
final class ProblemDot: NSView {
    var severity: Diagnostic.Severity = .error {
        didSet { if severity != oldValue { needsDisplay = true } }
    }

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 6, height: 6))
        wantsLayer = true
        layer?.cornerRadius = 3
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not supported") }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = (severity == .error ? NSColor.systemRed : NSColor.systemOrange).cgColor
        }
    }
}
