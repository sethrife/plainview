import AppKit
import PlainviewKit

/// Scrolling the rows sideways: the column is as wide as the widest row shown, while the line numbers and the expanded
/// records stay in place.
extension RecordListView {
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
    func noteWidth(of shown: ShownRow) {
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

    @objc func viewportResized() {
        guard !isClosed, scrollView.contentSize.width != viewportWidth else { return }
        fitColumn()
        if tableView.isResizingLive { layoutRecords() } else { fitRecords() }
    }

    /// Keeps the line numbers and the records in place while the text scrolls sideways.
    @objc func scrolled() {
        guard !isClosed else { return }
        let x = scrolledX
        tableView.enumerateAvailableRowViews { rowView, _ in
            (rowView.view(atColumn: 0) as? RecordRow)?.scrolledX = x
        }
        layoutRecords()
    }

    /// Scrolls sideways so a match in a row shows: back to the start when it shows there too. One past the cut can't.
    func scrollSideways(to match: LineMatch) {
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
}
