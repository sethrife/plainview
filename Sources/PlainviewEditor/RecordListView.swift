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
    var shownQuery: FindQuery? {
        didSet {
            guard shownQuery != oldValue else { return }
            for record in records.values { record.editor.controller.findQuery = shownQuery }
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
    var widestText: CGFloat = 0
    /// Whether the column is about to be fitted to `widestText`.
    var willFitColumn = false
    /// The width of the part of the table in sight, when last fitted.
    var viewportWidth: CGFloat = 0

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
    var searchTask: Task<[LineMatch], Never>?
    var pendingSearch: Task<Void, Never>?
    /// The most lines Find lists. Lowered in tests.
    static var searchLimit = 100_000
    /// This list's limit instead of `searchLimit`, in tests.
    var findLimit: Int?
    typealias Searcher = @Sendable (FindQuery, LineList, LineEdits, Int, () -> Bool) -> [LineMatch]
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

    func rowText(_ row: Int) -> ShownRow {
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
}

extension NSAttributedString.Key {
    /// Marks the match from Find in a row's text.
    static let plainviewFindMatch = NSAttributedString.Key("PlainviewFindMatch")
}

/// A row's colored text, and how much of it is the line, without a "…" after a cut.
final class ShownRow {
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
