import AppKit
import PlainviewKit

/// A large line-based file, such as JSONL, as a list with one row per line. Read-only in this stage.
/// Rows are read from the mapped file. The document's text is kept in a text view that is never shown,
/// so saving and reloading work as for the other surfaces.
@MainActor
public final class RecordListView: NSObject, TextSurface, NSTableViewDataSource, NSTableViewDelegate {
    public let scrollView: NSScrollView
    public let textView: NSTextView
    public let tableView: RecordTable
    public var focusView: NSView { tableView }
    public private(set) var lines: LineList
    private let grammar: Grammar?
    private let cache = NSCache<NSNumber, NSAttributedString>()
    private var scanTask: Task<Void, Never>?

    public var font: NSFont {
        didSet {
            cache.removeAllObjects()
            tableView.rowHeight = Self.rowHeight(for: font)
            tableView.reloadData()
        }
    }

    /// The problem to show on each line: a dot, and the message for VoiceOver.
    public var problems: [Int: Diagnostic] = [:] { didSet { reloadVisibleRows() } }
    /// A match from Find, highlighted in its row.
    var highlight: LineMatch? { didSet { reloadVisibleRows() } }
    public var onSelectLine: ((Int?) -> Void)?
    /// Called once scanning has found every line.
    public var onScanned: ((LineList) -> Void)?

    public var selectedLine: Int? { tableView.selectedRow >= 0 ? tableView.selectedRow : nil }

    public init(file: LineFile, text: String, grammar: Grammar?, font: NSFont) {
        lines = LineList(file: file)
        self.grammar = grammar
        self.font = font
        textView = NSTextView(frame: .zero)
        textView.string = text
        textView.isEditable = false
        tableView = RecordTable()
        scrollView = NSScrollView(frame: NSRect(x: 0, y: 0, width: 700, height: 500))
        super.init()
        cache.countLimit = 5000

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("line"))
        column.resizingMask = .autoresizingMask
        tableView.addTableColumn(column)
        tableView.headerView = nil
        tableView.style = .plain
        tableView.intercellSpacing = .zero
        tableView.gridStyleMask = []
        tableView.backgroundColor = .textBackgroundColor
        tableView.allowsMultipleSelection = true
        tableView.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        tableView.rowHeight = Self.rowHeight(for: font)
        tableView.dataSource = self
        tableView.delegate = self
        tableView.copiedText = { [weak self] in self?.copiedText() ?? "" }
        scrollView.documentView = tableView
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        startScan()
    }

    /// Stops scanning, such as when the window replaces this surface.
    public func close() { scanTask?.cancel() }

    private static func rowHeight(for font: NSFont) -> CGFloat {
        ceil(font.ascender - font.descender + font.leading) + 4
    }

    // MARK: Scanning

    private func startScan() {
        let file = lines.file
        scanTask = Task { [weak self] in
            var offset = file.bodyStart
            while offset < file.data.count {
                let start = offset
                let end = min(start + (4 << 20), file.data.count)
                let breaks = await Task.detached(priority: .userInitiated) { file.lineBreaks(in: start..<end) }.value
                guard let self, !Task.isCancelled else { return }
                lines.add(breaks, through: end)
                tableView.noteNumberOfRowsChanged()
                offset = end
            }
            guard let self, !Task.isCancelled else { return }
            tableView.noteNumberOfRowsChanged()
            onScanned?(lines)
        }
    }

    // MARK: Rows

    public func numberOfRows(in tableView: NSTableView) -> Int { lines.count }

    public func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let cell = tableView.makeView(withIdentifier: RecordRow.identifier, owner: nil) as? RecordRow ?? RecordRow()
        var text = rowText(row)
        if let highlight, highlight.line == row, NSMaxRange(highlight.range) <= text.length {
            let marked = NSMutableAttributedString(attributedString: text)
            marked.addAttribute(.backgroundColor, value: NSColor.findHighlightColor, range: highlight.range)
            text = marked
        }
        cell.show(line: row, text: text, problem: problems[row])
        return cell
    }

    public func tableViewSelectionDidChange(_ notification: Notification) { onSelectLine?(selectedLine) }

    private func rowText(_ row: Int) -> NSAttributedString {
        if let cached = cache.object(forKey: row as NSNumber) { return cached }
        let made = RowText.attributed(lines.text(ofLine: row), grammar: grammar, font: font)
        cache.setObject(made, forKey: row as NSNumber)
        return made
    }

    private func reloadVisibleRows() {
        let visible = tableView.rows(in: tableView.visibleRect)
        guard visible.length > 0 else { return }
        tableView.reloadData(forRowIndexes: IndexSet(integersIn: visible.location..<NSMaxRange(visible)), columnIndexes: [0])
    }

    /// Selects a line, or the last row past the end, and scrolls to it.
    public func select(line: Int) {
        guard lines.count > 0 else { return }
        let row = min(max(0, line), lines.count - 1)
        tableView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        tableView.scrollRowToVisible(row)
    }

    /// The selected lines as they are in the file, one per line.
    public func copiedText() -> String {
        tableView.selectedRowIndexes.map { lines.text(ofLine: $0) }.joined(separator: "\n")
    }
}

/// The table, which copies whole lines and handles the Find menu for the list.
public final class RecordTable: NSTableView, NSMenuItemValidation {
    var copiedText: (() -> String)?
    /// Set by the list in Task 5. Find, Find Next and Find Previous.
    var onFind: ((NSTextFinder.Action) -> Void)?
    static let findActions: [NSTextFinder.Action] = [.showFindInterface, .nextMatch, .previousMatch]

    @objc func copy(_ sender: Any?) {
        guard !selectedRowIndexes.isEmpty, let text = copiedText?() else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    // NSResponder declares this; text views handle it themselves, the table hands it to the list.
    public override func performTextFinderAction(_ sender: Any?) {
        guard let item = sender as? NSValidatedUserInterfaceItem, let action = NSTextFinder.Action(rawValue: item.tag),
              Self.findActions.contains(action) else { return }
        onFind?(action)
    }

    // If the compiler reports that NSTableView already has this method, mark it `override` and
    // return `super.validateMenuItem(item)` in the default case.
    public func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(copy(_:)): !selectedRowIndexes.isEmpty
        case #selector(performTextFinderAction(_:)):
            onFind != nil && NSTextFinder.Action(rawValue: item.tag).map(Self.findActions.contains) == true
        default: true
        }
    }
}

/// One row: the problem dot, the line number and the colored line, laid out like the editor's gutter.
public final class RecordRow: NSTableCellView {
    static let identifier = NSUserInterfaceItemIdentifier("RecordRow")
    let number = NSTextField(labelWithString: "")
    let content = NSTextField(labelWithString: "")
    let dot = NSView()

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 700, height: 20))
        identifier = Self.identifier
        number.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        number.textColor = .tertiaryLabelColor
        number.alignment = .right
        content.lineBreakMode = .byTruncatingTail
        content.cell?.truncatesLastVisibleLine = true
        content.maximumNumberOfLines = 1
        dot.wantsLayer = true
        dot.layer?.cornerRadius = 3
        for view in [number, content, dot] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        // The same places as in the editor's gutter: dot at 4, numbers ending at 34, text from 56.
        NSLayoutConstraint.activate([
            dot.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            dot.centerYAnchor.constraint(equalTo: centerYAnchor),
            dot.widthAnchor.constraint(equalToConstant: 6),
            dot.heightAnchor.constraint(equalToConstant: 6),
            number.trailingAnchor.constraint(equalTo: leadingAnchor, constant: 34),
            number.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            number.centerYAnchor.constraint(equalTo: centerYAnchor),
            content.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 56),
            content.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            content.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not supported") }

    func show(line: Int, text: NSAttributedString, problem: Diagnostic?) {
        number.stringValue = "\(line + 1)"
        content.attributedStringValue = text
        dot.isHidden = problem == nil
        dot.layer?.backgroundColor = (problem?.severity == .error ? NSColor.systemRed : NSColor.systemOrange).cgColor
        setAccessibilityLabel("Line \(line + 1): \(text.string)" + (problem.map { ". \($0.message)" } ?? ""))
    }
}
