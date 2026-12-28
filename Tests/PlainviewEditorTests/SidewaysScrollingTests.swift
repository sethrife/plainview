import AppKit
import JSONBundle
import PlainviewKit
import Testing
@testable import PlainviewEditor

/// Scrolling the record list and its expanded records sideways, and highlighting what Find looks for in both.
@MainActor @Suite(.serialized) final class SidewaysScrollingTests {
    private var opened: [(RecordListView, NSWindow)] = []

    deinit {
        let opened = opened
        MainActor.assumeIsolated {
            for (list, window) in opened {
                list.close()
                window.close()
            }
        }
    }

    static let words = (0..<60).map { "word\($0) lorem" }.joined(separator: " ")

    func makeList(_ text: String) async throws -> RecordListView {
        writingToolsOffForTesting = true
        let language = JSONLLanguage()
        let list = RecordListView(lines: LineList(file: try LineFile(data: Data(text.utf8))), grammar: language.grammar,
                                  font: .monospacedSystemFont(ofSize: 13, weight: .regular))
        list.expander = language.recordExpander
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 600),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = list.scrollView
        opened.append((list, window))
        for _ in 0..<400 where !list.lines.isComplete { try await Task.sleep(for: .milliseconds(5)) }
        try await settle(list)
        return list
    }

    /// Lays the list out, and lets the column fit the rows made.
    func settle(_ list: RecordListView) async throws {
        for _ in 0..<3 {
            list.scrollView.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    func scroll(_ list: RecordListView, toX x: CGFloat) async throws {
        let clip = list.scrollView.contentView
        clip.scroll(to: NSPoint(x: x, y: clip.bounds.minY))
        list.scrollView.reflectScrolledClipView(clip)
        try await settle(list)
    }

    func row(_ list: RecordListView, _ index: Int) throws -> RecordRow {
        try #require(list.tableView.view(atColumn: 0, row: index, makeIfNecessary: false) as? RecordRow)
    }

    /// The marked parts of a row's text.
    func marked(_ text: NSAttributedString) -> [String] {
        var found: [String] = []
        text.enumerateAttribute(.plainviewFindMatch, in: NSRange(location: 0, length: text.length)) { mark, range, _ in
            if mark != nil { found.append((text.string as NSString).substring(with: range)) }
        }
        return found
    }

    @Test func longRowsScrollSideways() async throws {
        let list = try await makeList(String(repeating: "{\"text\":\"\(Self.words)\"}\n", count: 50))
        let cell = try row(list, 0)
        // All of the text has room, and the end of it can be scrolled to.
        #expect(cell.content.frame.width >= cell.content.intrinsicContentSize.width - 1)
        let end = cell.content.convert(cell.content.bounds, to: list.tableView).maxX
        #expect(end > 2000)
        #expect(list.tableView.frame.width >= end)
        try await scroll(list, toX: 500)
        #expect(list.scrollView.contentView.bounds.minX == 500)
        // The line number stays in sight, and the text goes under the gutter.
        #expect(cell.number.frame.maxX >= 500)
        #expect(cell.number.frame.maxX < 560)
        #expect(cell.toggle.frame.minX > 500)
        #expect(cell.content.convert(cell.content.bounds, to: cell).minX < 60)
        #expect(cell.content.superview?.frame.minX == 556)
        // The window's width still makes no difference to how far the text goes.
        list.scrollView.window?.setContentSize(NSSize(width: 700, height: 600))
        try await settle(list)
        #expect(list.tableView.frame.width >= end)
    }

    @Test func shortRowsDoNotScrollSideways() async throws {
        let list = try await makeList(String(repeating: "{\"a\":1}\n", count: 50))
        #expect(list.tableView.frame.width == list.scrollView.contentSize.width)
    }

    @Test func aRecordStaysInSightAndScrollsItsOwnText() async throws {
        let list = try await makeList(String(repeating: "{\"text\":\"\(Self.words)\"}\n", count: 50))
        list.expand(line: 1)
        try await settle(list)
        let record = try #require(list.expandedRecord(ofLine: 1))
        let textView = record.editor.textView
        let wrappedWidth = textView.frame.width
        let wrappedHeight = record.frame.height
        #expect(!record.editor.scrollView.hasHorizontalScroller)
        #expect(wrappedWidth < 900)
        let before = record.convert(record.bounds, to: nil)
        try await scroll(list, toX: 400)
        #expect(record.convert(record.bounds, to: nil) == before)
        #expect(before.maxX <= 900)

        list.wrapsLines = false
        try await settle(list)
        #expect(record.editor.scrollView.hasHorizontalScroller)
        #expect(textView.frame.width > 1000)
        #expect(record.frame.height < wrappedHeight)
        textView.scrollRangeToVisible(NSRange(location: (record.text as NSString).range(of: "word59").location, length: 6))
        #expect(record.editor.scrollView.contentView.bounds.minX > 0)

        list.wrapsLines = true
        try await settle(list)
        #expect(textView.frame.width == wrappedWidth)
        #expect(record.frame.height == wrappedHeight)
    }

    @Test func aRecordLeavesToTheListWhatItCannotScroll() async throws {
        let list = try await makeList("{\"text\":\"\(Self.words)\"}\n[1]\n")
        list.wrapsLines = false
        list.expand(line: 0)
        list.expand(line: 1)
        try await settle(list)
        let long = try #require(list.expandedRecord(ofLine: 0)?.editor.scrollView as? RecordScrollView)
        #expect(long.passesOn(dx: 0, dy: 5) == true)
        #expect(long.passesOn(dx: 5, dy: 1) == false)
        #expect(long.passesOn(dx: 0, dy: 0) == nil)
        let short = try #require(list.expandedRecord(ofLine: 1)?.editor.scrollView as? RecordScrollView)
        #expect(short.passesOn(dx: 5, dy: 0) == true)
    }

    @Test func findScrollsSidewaysToItsMatchAndBack() async throws {
        let list = try await makeList("{\"text\":\"\(Self.words) needle\"}\n{\"needle\":1,\"text\":\"\(Self.words)\"}\n")
        await list.find("needle")
        #expect(list.selectedLine == 0)
        let clip = list.scrollView.contentView
        #expect(clip.bounds.minX > 0)
        let end = try row(list, 0).content.convert(NSPoint(x: try row(list, 0).content.bounds.maxX, y: 0), to: list.tableView).x
        #expect(clip.bounds.maxX >= end - 24)   // the match is just before the row's last two characters
        list.findNext()
        #expect(list.selectedLine == 1)
        #expect(clip.bounds.minX == 0)
    }

    @Test func everyMatchInEveryRowIsHighlighted() async throws {
        let list = try await makeList("{\"Lorem\":\"lorem LOREM\"}\n[1]\n[\"a lorem\"]\n")
        list.showFind()
        await list.find("lorem")
        #expect(marked(try row(list, 0).content.attributedStringValue) == ["Lorem", "lorem", "LOREM"])
        #expect(marked(try row(list, 1).content.attributedStringValue).isEmpty)
        #expect(marked(try row(list, 2).content.attributedStringValue) == ["lorem"])
        list.hideFind()
        #expect(marked(try row(list, 0).content.attributedStringValue).isEmpty)
        #expect(marked(try row(list, 2).content.attributedStringValue).isEmpty)
    }

    /// The marked parts of a record's text, as displayed.
    func marked(_ record: ExpandedRecordView) throws -> [String] {
        let storage = try #require(record.editor.textView.textContentStorage)
        let text = record.text as NSString
        var found: [String] = []
        text.enumerateSubstrings(in: NSRange(location: 0, length: text.length), options: .byParagraphs) { _, _, range, _ in
            if let shown = record.editor.controller.textContentStorage(storage, textParagraphWith: range) {
                found += self.marked(shown.attributedString)
            }
        }
        return found
    }

    @Test func everyMatchInARecordIsHighlighted() async throws {
        let list = try await makeList("{\"lorem\":[\"a lorem\",\"LOREM lorem\"]}\n{\"b\":\"lorem\"}\n")
        list.expand(line: 0)
        list.showFind()
        await list.find("lorem")
        let record = try #require(list.expandedRecord(ofLine: 0))
        #expect(try marked(record) == ["lorem", "lorem", "LOREM", "lorem"])
        // One expanded while Find shows its matches, and text typed since.
        list.expand(line: 1)
        let second = try #require(list.expandedRecord(ofLine: 1))
        #expect(try marked(second) == ["lorem"])
        second.text = "{\n  \"b\": \"lorem lorem\"\n}"
        #expect(try marked(second) == ["lorem", "lorem"])
        // The text itself is untouched.
        #expect(record.editor.textView.textStorage?.attribute(.backgroundColor, at: 5, effectiveRange: nil) == nil)
        list.hideFind()
        #expect(try marked(record).isEmpty)
        #expect(try marked(second).isEmpty)
    }

    @Test func findOpensACollapsedPartItsMatchIsIn() async throws {
        let list = try await makeList("{\"a\":1,\"b\":[1,\"needle\",3]}\n")
        list.expand(line: 0)
        let record = try #require(list.expandedRecord(ofLine: 0))
        record.editor.controller.toggle(line: 2)
        #expect(!record.editor.controller.state.hiddenRanges.isEmpty)
        await list.find("needle")
        #expect(record.editor.controller.state.hiddenRanges.isEmpty)
        #expect(record.editor.textView.selectedRange().location == (record.text as NSString).range(of: "needle").location)
    }

    @Test func aMatchFarDownATallRecordIsScrolledTo() async throws {
        let items = (0..<400).map { $0 == 350 ? "\"needle\"" : "\($0)" }.joined(separator: ",")
        let list = try await makeList("[\(items)]\n")
        list.expand(line: 0)
        try await settle(list)
        await list.find("needle")
        try await settle(list)
        let textView = try #require(list.expandedRecord(ofLine: 0)).editor.textView
        let range = (textView.string as NSString).range(of: "needle")
        let onScreen = textView.firstRect(forCharacterRange: range, actualRange: nil)
        let rect = textView.convert(try #require(textView.window).convertFromScreen(onScreen), from: nil)
        #expect(textView.visibleRect.intersects(rect))
    }

    /// Takes the wheel's events a record passes on.
    final class Receiver: NSView {
        var received = 0
        override func scrollWheel(with event: NSEvent) { received += 1 }
    }

    /// Only events that are passed on: AppKit's own scrolling stops the run loop, which ends the tests' process.
    @Test func theWheelOverAWrappedRecordGoesToTheList() async throws {
        let list = try await makeList("{\"a\":1}\n")
        list.expand(line: 0)
        let record = try #require(list.expandedRecord(ofLine: 0)).editor.scrollView
        let receiver = Receiver()
        let next = record.nextResponder
        record.nextResponder = receiver
        defer { record.nextResponder = next }
        for (dx, dy) in [(-50, 0), (0, -50)] as [(Int32, Int32)] {
            let event = try #require(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: dy, wheel2: dx, wheel3: 0))
            record.scrollWheel(with: try #require(NSEvent(cgEvent: event)))
        }
        #expect(receiver.received == 2)
    }
}
