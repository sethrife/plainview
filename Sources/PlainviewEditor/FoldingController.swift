import AppKit
import PlainviewKit

/// The control shown in the gutter on a record line, such as a JSONL line.
public enum RecordMark: Sendable {
    case collapsed, expanded
}

/// Connects a TextKit 2 text view to collapsing, coloring and error underlines.
@MainActor
public final class FoldingController: NSObject {
    public let textView: NSTextView
    public private(set) var state = FoldState()
    public private(set) var lines = LineIndex("")
    public var onChange: (() -> Void)?

    /// Shorter texts parse at once, so colors never lag. Longer ones parse in the background.
    public var immediateParseLimit = 100_000

    /// How many spaces the Tab key indents by. Nil inserts a tab.
    public var indentWidth: Int?

    /// Called for every change to the text, with the exact edited range in the new text and the change in length.
    public var onEdit: ((NSRange, Int) -> Void)?

    /// The record control for a line, shown instead of a collapse control. Nil for none.
    public var recordMark: ((Int) -> RecordMark?)?

    /// Called when the record control on a line is clicked.
    public var onRecordToggle: ((Int) -> Void)?

    /// Whether the text view may replace these ranges, checked before every change. Nil allows every change.
    public var allowsChange: (([NSRange]) -> Bool)?

    /// The one-based number to show for a line, or nil for none. Without it, each line shows its own number.
    public var lineLabel: ((Int) -> Int?)?

    /// The one-based number the gutter shows for a zero-based line, or nil for none, such as inside an expanded record.
    public func number(ofLine line: Int) -> Int? {
        guard let lineLabel else { return line + 1 }
        return lineLabel(line)
    }

    /// The language used for coloring and collapsing. Nil for plain text.
    public var grammar: Grammar? {
        didSet {
            // Still none: the tokenizer's colors stay, and so do the tokens they were drawn from, which the next run
            // diffs against to redraw only what changed.
            if oldValue == nil, grammar == nil { return }
            // Without a grammar, the tokenizer's colors replace the old tree's everywhere.
            if tree != nil, grammar == nil, tokenizer != nil { refresh(NSRange(location: 0, length: lines.length)) }
            tree = nil
            unparsedRange = nil
            parsedAlone = []
            if grammar != nil { plainTokens = [] }
            state.setFolds([])
            parse(text: textView.string, afterEdit: false)
        }
    }

    /// Colors a type without a grammar, such as CSV. Ignored while `grammar` is set.
    public var tokenizer: (any Tokenizer)? {
        didSet {
            guard grammar == nil else { return }
            parse(text: textView.string, afterEdit: false)
        }
    }

    /// The ranges of expanded records, sorted, which `tokenizer` colors as such. Read each time it runs.
    public var expandedRanges: () -> [NSRange] = { [] }

    /// Colors again after `expandedRanges` changed without an edit, such as when records change after their text does.
    public func expandedRangesDidChange() {
        guard grammar == nil, tokenizer != nil else { return }
        parse(text: textView.string, afterEdit: false)
    }

    /// The tokenizer's tokens for the whole text, sorted. Moved by edits until it runs again.
    private(set) var plainTokens: [Token] = []

    /// Problems to underline. They move with edits until new ones are set.
    public var diagnostics: [Diagnostic] = [] {
        didSet {
            guard diagnostics != oldValue else { return }
            for problem in oldValue + diagnostics { refresh(problem.range) }
            onChange?()
        }
    }

    /// What Find looks for: every place it is in a paragraph is highlighted, ignoring case. Nil or empty for nothing.
    public var searchText: String? {
        didSet {
            guard searchText != oldValue else { return }
            // At once, so scrolling to a match after this isn't undone by a later layout.
            relayout(from: 0, to: textView.textStorage?.length ?? 0)
        }
    }

    private var tree: SyntaxTree?
    private var editCount = 0
    private var parseTask: Task<Void, Never>?
    private var staleRange: NSRange?
    /// The text edited since `tree` was parsed, while it waits for a parse in the background. It was drawn with the old
    /// tree's tokens, so it is drawn again even where the new tree has the same structure, as after an edit of white
    /// space: Tree-sitter doesn't count that as a change.
    private var unparsedRange: NSRange?
    /// Whole lines put in since `tree` was parsed, such as an expanded record, each parsed by itself: their colors until
    /// the parse in the background is done, so they are never black meanwhile.
    private var parsedAlone: [(range: NSRange, tree: SyntaxTree)] = []
    /// The longest lines parsed by themselves, and the most at a time, as each is parsed at once.
    private static let aloneParseLimit = 100_000, mostParsedAlone = 10
    private let layoutManager: NSTextLayoutManager
    private let contentStorage: NSTextContentStorage

    public init(textView: NSTextView, grammar: Grammar? = nil) {
        guard let layoutManager = textView.textLayoutManager,
              let contentStorage = textView.textContentStorage else {
            preconditionFailure("FoldingController needs a TextKit 2 text view")
        }
        self.textView = textView
        self.grammar = grammar
        self.layoutManager = layoutManager
        self.contentStorage = contentStorage
        super.init()
        contentStorage.delegate = self
        layoutManager.delegate = self
        textView.delegate = self
        textView.textStorage?.delegate = self
        lines = LineIndex(textView.string)
        parse(text: textView.string, afterEdit: false)
    }

    public func toggle(line: Int) {
        guard let fold = state.fold(atLine: line) else { return }
        state.toggle(fold)
        relayout(from: lines.range(ofLine: line).location, to: NSMaxRange(fold.hiddenRange))
        if state.isCollapsed(fold) { moveSelectionOut(of: fold.hiddenRange) }
        onChange?()
    }

    public func collapseAll() { changeAll { $0.collapseAll() } }

    public func expandAll() { changeAll { $0.expandAll() } }

    /// Keeps the text at the top of the view in sight.
    private func changeAll(_ change: (inout FoldState) -> Void) {
        let before = state.hiddenRanges
        let visible = textView.visibleRect
        let top = textView.characterIndexForInsertion(at: NSPoint(x: visible.minX, y: visible.minY + 1))
        change(&state)
        guard state.hiddenRanges != before else { return }
        relayout(from: 0, to: lines.length)
        let selection = textView.selectedRange()
        if let hidden = state.hiddenRange(containing: selection.location)
            ?? state.hiddenRanges.first(where: { NSIntersectionRange($0, selection).length > 0 }) {
            moveSelectionOut(of: hidden)
        }
        let anchor = state.hiddenRange(containing: top).map(endOfHeader(before:)) ?? top
        textView.scrollRangeToVisible(NSRange(location: anchor, length: 0))
        onChange?()
    }

    public func reveal(_ range: NSRange) {
        guard let first = state.hiddenRange(containing: range.location)
            ?? state.hiddenRanges.first(where: { NSIntersectionRange($0, range).length > 0 }) else { return }
        guard state.reveal(range) else { return }
        relayout(from: max(0, first.location - 1), to: max(NSMaxRange(first), NSMaxRange(range)))
        onChange?()
    }

    // MARK: Parsing

    private func parse(text: String, afterEdit: Bool) {
        parseTask?.cancel()
        guard let grammar else {
            if let tokenizer {
                tokenize(text, with: tokenizer, afterEdit: afterEdit)
            } else {
                plainTokens = []
                if !afterEdit { refresh(NSRange(location: 0, length: lines.length)) }
            }
            return
        }
        if lines.length <= immediateParseLimit {
            guard let new = SyntaxTree.parse(text, grammar: grammar, reusing: tree) else { return }
            install(new, folds: Fold.resolve(new.foldRanges(), in: text, lines: lines))
            return
        }
        parseTask = Task { [weak self] in
            // Waits for a pause in typing.
            if afterEdit { try? await Task.sleep(for: .milliseconds(50)) }
            guard !Task.isCancelled, let self else { return }
            let (text, lines, old, count) = (self.textView.string, self.lines, self.tree, self.editCount)
            let result = await Task.detached(priority: .userInitiated) { () -> (SyntaxTree, [Fold])? in
                guard let new = SyntaxTree.parse(text, grammar: grammar, reusing: old) else { return nil }
                return (new, Fold.resolve(new.foldRanges(), in: text, lines: lines))
            }.value
            // If the text changed meanwhile, a newer parse is already waiting.
            guard !Task.isCancelled, count == self.editCount, let (new, folds) = result else { return }
            self.install(new, folds: folds)
        }
    }

    private func install(_ new: SyntaxTree, folds: [Fold]) {
        let hiddenBefore = state.hiddenRanges
        let changed = tree.map { new.changedRange(from: $0) } ?? NSRange(location: 0, length: lines.length)
        tree = new
        state.setFolds(folds)
        if let changed { refresh(changed) }
        if let unparsedRange { refresh(unparsedRange) }
        unparsedRange = nil
        parsedAlone = []
        if state.hiddenRanges != hiddenBefore { refresh(NSRange(location: 0, length: lines.length)) }
        onChange?()
    }

    /// `text` is the whole text when it is short enough to color at once.
    private func tokenize(_ text: String, with tokenizer: any Tokenizer, afterEdit: Bool) {
        if lines.length <= immediateParseLimit {
            installTokens(tokenizer.tokens(in: text, expanded: expandedRanges()))
            return
        }
        parseTask = Task { [weak self] in
            // Waits for a pause in typing.
            if afterEdit { try? await Task.sleep(for: .milliseconds(50)) }
            guard !Task.isCancelled, let self else { return }
            let (text, expanded, count) = (self.textView.string, self.expandedRanges(), self.editCount)
            let found = await Task.detached(priority: .userInitiated) { tokenizer.tokens(in: text, expanded: expanded) }.value
            // If the text changed meanwhile, a newer run is already waiting.
            guard !Task.isCancelled, count == self.editCount else { return }
            self.installTokens(found)
        }
    }

    private func installTokens(_ new: [Token]) {
        let changed = Self.changedRange(from: plainTokens, to: new)
        plainTokens = new
        if let changed { refresh(changed) }
    }

    /// The text covered by tokens that differ between `old` and `new`, or nil when none do.
    static func changedRange(from old: [Token], to new: [Token]) -> NSRange? {
        var start = 0
        while start < old.count, start < new.count, old[start] == new[start] { start += 1 }
        var oldEnd = old.count, newEnd = new.count
        while oldEnd > start, newEnd > start, old[oldEnd - 1] == new[newEnd - 1] {
            oldEnd -= 1
            newEnd -= 1
        }
        // Tokens are sorted and never overlap, so each side's differing tokens span from its first to its last.
        var first = Int.max, last = Int.min
        if start < oldEnd {
            first = old[start].range.location
            last = NSMaxRange(old[oldEnd - 1].range)
        }
        if start < newEnd {
            first = min(first, new[start].range.location)
            last = max(last, NSMaxRange(new[newEnd - 1].range))
        }
        guard first <= last else { return nil }
        return NSRange(location: first, length: last - first)
    }

    /// The tokenizer's tokens that overlap `range`.
    private func plainTokens(in range: NSRange) -> [Token] {
        var low = 0, high = plainTokens.count
        while low < high {
            let middle = (low + high) / 2
            if NSMaxRange(plainTokens[middle].range) <= range.location { low = middle + 1 } else { high = middle }
        }
        var found: [Token] = []
        while low < plainTokens.count, plainTokens[low].range.location < NSMaxRange(range) {
            found.append(plainTokens[low])
            low += 1
        }
        return found
    }

    /// The tokens of lines parsed by themselves that overlap `range`, or nil when there are none.
    private func tokensParsedAlone(in range: NSRange) -> [Token]? {
        guard let (whole, tree) = parsedAlone.last(where: { NSIntersectionRange($0.range, range).length > 0 }) else { return nil }
        let part = NSIntersectionRange(whole, range)
        return tree.tokens(in: NSRange(location: part.location - whole.location, length: part.length)).map {
            Token(range: NSRange(location: $0.range.location + whole.location, length: $0.range.length), kind: $0.kind)
        }
    }

    /// Follows an edit, and parses the text it put in by itself when that is whole lines.
    private func parseAlone(_ editedRange: NSRange, delta: Int, in text: NSString, grammar: Grammar) {
        let oldEnd = NSMaxRange(editedRange) - delta
        parsedAlone = parsedAlone.compactMap { range, tree in
            if editedRange.location >= NSMaxRange(range) { return (range, tree) }
            if oldEnd <= range.location { return (NSRange(location: range.location + delta, length: range.length), tree) }
            // An edit past either end leaves nothing sure.
            guard editedRange.location >= range.location, oldEnd <= NSMaxRange(range) else { return nil }
            let inside = NSRange(location: editedRange.location - range.location, length: editedRange.length)
            return (NSRange(location: range.location, length: range.length + delta), tree.edited(inside, delta: delta))
        }
        guard editedRange.length > 1, editedRange.length <= Self.aloneParseLimit else { return }
        func isLineBreak(_ index: Int) -> Bool { [0x0A, 0x0D].contains(text.character(at: index)) }
        let end = NSMaxRange(editedRange)
        guard editedRange.location == 0 || isLineBreak(editedRange.location - 1),
              end == text.length || isLineBreak(end) || isLineBreak(end - 1),
              let tree = SyntaxTree.parse(text.substring(with: editedRange), grammar: grammar) else { return }
        parsedAlone.removeAll { NSIntersectionRange($0.range, editedRange).length > 0 }
        if parsedAlone.count == Self.mostParsedAlone { parsedAlone.removeFirst() }
        parsedAlone.append((editedRange, tree))
    }

    /// Redraws a range once the current edit has finished.
    private func refresh(_ range: NSRange) {
        if let stale = staleRange {
            staleRange = NSUnionRange(stale, range)
            return
        }
        staleRange = range
        DispatchQueue.main.async { [weak self] in
            guard let self, let stale = self.staleRange else { return }
            self.staleRange = nil
            let length = self.textView.textStorage?.length ?? 0
            let start = min(stale.location, length)
            self.relayout(from: start, to: max(start, min(NSMaxRange(stale), length)))
            self.onChange?()
        }
    }

    private func moveSelectionOut(of hidden: NSRange) {
        let selection = textView.selectedRange()
        let caretInside = selection.location >= hidden.location && selection.location < NSMaxRange(hidden)
        guard caretInside || NSIntersectionRange(selection, hidden).length > 0 else { return }
        textView.setSelectedRange(NSRange(location: endOfHeader(before: hidden), length: 0))
    }

    /// When one end of the selection moves into collapsed text, carries it across to the far side.
    /// Returns nil when neither end stayed put, or the moving end is in visible text.
    private func extending(_ old: NSRange, to new: NSRange) -> NSRange? {
        let start = new.location
        let end = NSMaxRange(new)
        if start == old.location, let hidden = state.hiddenRange(containing: end) {
            let target = end > NSMaxRange(old) ? NSMaxRange(hidden) : max(start, endOfHeader(before: hidden))
            return NSRange(location: start, length: target - start)
        }
        if end == NSMaxRange(old), let hidden = state.hiddenRange(containing: start) {
            let target = start < old.location ? endOfHeader(before: hidden) : min(end, NSMaxRange(hidden))
            return NSRange(location: target, length: end - target)
        }
        return nil
    }

    /// The caret position at the end of the visible line before a hidden range.
    private func endOfHeader(before hidden: NSRange) -> Int {
        let string = textView.string as NSString
        var contentsEnd = 0
        string.getLineStart(nil, end: nil, contentsEnd: &contentsEnd,
                            for: NSRange(location: hidden.location - 1, length: 0))
        return contentsEnd
    }

    /// Marks paragraphs as changed so TextKit asks again which ones to show.
    private func relayout(from start: Int, to end: Int) {
        guard let storage = textView.textStorage else { return }
        let range = (storage.string as NSString).lineRange(
            for: NSRange(location: start, length: min(end, storage.length) - start))
        contentStorage.performEditingTransaction {
            storage.edited(.editedAttributes, range: range, changeInLength: 0)
        }
        textView.needsDisplay = true
    }

    private func offset(of location: any NSTextLocation) -> Int {
        contentStorage.offset(from: contentStorage.documentRange.location, to: location)
    }
}

extension FoldingController: @MainActor NSTextContentStorageDelegate {
    /// Colors are added to what is displayed, never to the stored text.
    public func textContentStorage(
        _ textContentStorage: NSTextContentStorage, textParagraphWith range: NSRange
    ) -> NSTextParagraph? {
        guard let storage = textContentStorage.textStorage, range.length > 0 else { return nil }
        let tokens = tokensParsedAlone(in: range) ?? tree?.tokens(in: range) ?? plainTokens(in: range)
        let problems = diagnostics.filter { NSIntersectionRange($0.range, range).length > 0 }
        let plain = storage.attributedSubstring(from: range)
        let matches = searchText.map { RowText.matches(of: $0, in: plain.string) } ?? []
        guard !tokens.isEmpty || !problems.isEmpty || !matches.isEmpty else { return nil }

        let text = NSMutableAttributedString(attributedString: plain)
        func add(_ attributes: [NSAttributedString.Key: Any], _ target: NSRange) {
            let visible = NSIntersectionRange(target, range)
            guard visible.length > 0 else { return }
            text.addAttributes(attributes, range: NSRange(location: visible.location - range.location, length: visible.length))
        }
        for token in tokens { add([.foregroundColor: TokenColors.color(for: token.kind)], token.range) }
        for problem in problems {
            add([.underlineStyle: NSUnderlineStyle([.thick, .patternDot]).rawValue,
                 .underlineColor: problem.severity == .error ? NSColor.systemRed : NSColor.systemOrange], problem.range)
        }
        for match in matches { text.addAttributes(RowText.matchAttributes, range: match) }
        return NSTextParagraph(attributedString: text)
    }

    public func textContentManager(
        _ textContentManager: NSTextContentManager,
        shouldEnumerate textElement: NSTextElement,
        options: NSTextContentManager.EnumerationOptions
    ) -> Bool {
        guard !state.hiddenRanges.isEmpty, let range = textElement.elementRange else { return true }
        return state.hiddenRange(containing: offset(of: range.location)) == nil
    }
}

extension FoldingController: @MainActor NSTextLayoutManagerDelegate {
    public func textLayoutManager(
        _ textLayoutManager: NSTextLayoutManager,
        textLayoutFragmentFor location: any NSTextLocation,
        in textElement: NSTextElement
    ) -> NSTextLayoutFragment {
        if let range = textElement.elementRange,
           let fold = state.fold(atLine: lines.line(at: offset(of: range.location))),
           state.isCollapsed(fold) {
            let fragment = CollapsedLineFragment(textElement: textElement, range: range)
            fragment.suffix = NSAttributedString(string: fold.suffix, attributes: [
                .font: textView.font ?? .monospacedSystemFont(ofSize: 13, weight: .regular),
                .foregroundColor: NSColor.secondaryLabelColor,
            ])
            return fragment
        }
        return NSTextLayoutFragment(textElement: textElement, range: textElement.elementRange)
    }
}

extension FoldingController: @MainActor NSTextStorageDelegate {
    /// Runs before AppKit widens the range to whole paragraphs, so `editedRange` is exact.
    public func textStorage(
        _ textStorage: NSTextStorage,
        willProcessEditing editedMask: NSTextStorageEditActions,
        range editedRange: NSRange,
        changeInLength delta: Int
    ) {
        guard editedMask.contains(.editedCharacters) else { return }
        editCount += 1
        let linesBefore = lines.count
        lines.update(text: textStorage.string as NSString, editedRange: editedRange, delta: delta)
        onEdit?(editedRange, delta)
        diagnostics = diagnostics.compactMap { $0.moved(by: editedRange, delta: delta) }

        let hiddenBefore = state.hiddenRanges
        state.applyEdit(editedRange: editedRange, delta: delta, lineDelta: lines.count - linesBefore)
        if !hiddenBefore.isEmpty { refresh(NSRange(location: 0, length: lines.length)) }
        tree = tree?.edited(editedRange, delta: delta)
        // A shorter text is parsed below, before TextKit draws the edit.
        if let grammar, lines.length > immediateParseLimit {
            parseAlone(editedRange, delta: delta, in: textStorage.string as NSString, grammar: grammar)
            let start = min(unparsedRange?.location ?? editedRange.location, editedRange.location)
            let end = max(unparsedRange.map { NSMaxRange($0) + delta } ?? 0, NSMaxRange(editedRange))
            unparsedRange = NSRange(location: start, length: end - start)
        }
        if !plainTokens.isEmpty { movePlainTokens(by: editedRange, delta: delta, in: textStorage.string as NSString) }
        if grammar != nil || tokenizer != nil {
            let text = lines.length <= immediateParseLimit ? textStorage.string : ""
            parse(text: text, afterEdit: true)
        }
        onChange?()
    }
}

extension FoldingController {
    /// Follows an edit: a token that ends at or before it stays, one that starts at or after its old end moves by
    /// `delta`, and those the edit touched are dropped. TextKit redraws the edited lines itself; the rest of a dropped
    /// token that spans lines, such as a quoted CSV header name, is redrawn here. In place: tokens are sorted and never
    /// overlap, so those the edit touched lie between the ones that end at or before it and the ones that start at or
    /// after its old end.
    private func movePlainTokens(by editedRange: NSRange, delta: Int, in text: NSString) {
        var first = 0, high = plainTokens.count
        while first < high {
            let middle = (first + high) / 2
            if NSMaxRange(plainTokens[middle].range) <= editedRange.location { first = middle + 1 } else { high = middle }
        }
        let oldEnd = NSMaxRange(editedRange) - delta
        var end = first
        while end < plainTokens.count, plainTokens[end].range.location < oldEnd { end += 1 }
        var lost: NSRange?
        if first < end {
            let start = min(plainTokens[first].range.location, editedRange.location)
            let stop = max(NSMaxRange(editedRange), NSMaxRange(plainTokens[end - 1].range) + delta)
            lost = NSRange(location: start, length: stop - start)
            plainTokens.removeSubrange(first..<end)
        }
        if delta != 0, first < plainTokens.count {
            plainTokens.withUnsafeMutableBufferPointer { tokens in
                for index in first..<tokens.count {
                    let range = tokens[index].range
                    tokens[index] = Token(range: NSRange(location: range.location + delta, length: range.length),
                                          kind: tokens[index].kind)
                }
            }
        }
        guard let lost else { return }
        let edited = text.paragraphRange(for: editedRange)
        if lost.location < edited.location || NSMaxRange(lost) > NSMaxRange(edited) { refresh(lost) }
    }
}

extension Diagnostic {
    /// Follows an edit. Nil when the edit touched the problem itself.
    func moved(by editedRange: NSRange, delta: Int) -> Diagnostic? {
        if editedRange.location >= NSMaxRange(range) { return self }
        guard NSMaxRange(editedRange) - delta <= range.location else { return nil }
        let moved = NSRange(location: range.location + delta, length: range.length)
        return Diagnostic(range: moved, severity: severity, message: message)
    }
}

extension FoldingController: NSTextViewDelegate {
    public func textView(
        _ textView: NSTextView,
        shouldChangeTextInRanges affectedRanges: [NSValue],
        replacementStrings: [String]?
    ) -> Bool {
        allowsChange?(affectedRanges.map(\.rangeValue)) ?? true
    }

    public func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard selector == #selector(NSResponder.insertTab(_:)), let indentWidth else { return false }
        let selection = textView.selectedRange()
        let column = selection.location - lines.starts[lines.line(at: selection.location)]
        textView.insertText(String(repeating: " ", count: indentWidth - column % indentWidth), replacementRange: selection)
        return true
    }

    public func textView(
        _ textView: NSTextView,
        willChangeSelectionFromCharacterRanges oldRanges: [NSValue],
        toCharacterRanges newRanges: [NSValue]
    ) -> [NSValue] {
        guard newRanges.count == 1, let new = newRanges.first?.rangeValue else { return newRanges }
        if new.length > 0, let old = oldRanges.first?.rangeValue,
           let extended = extending(old, to: new) {
            return [NSValue(range: extended)]
        }
        guard let hidden = state.hiddenRange(containing: new.location) else { return newRanges }
        if new.length > 0 {
            // Find selects its match: show it.
            if NSMaxRange(new) <= NSMaxRange(hidden) { reveal(new) }
            return newRanges
        }
        // The caret steps over collapsed text.
        let old = oldRanges.first?.rangeValue.location ?? 0
        let header = endOfHeader(before: hidden)
        let target = old <= header && NSMaxRange(hidden) < lines.length ? NSMaxRange(hidden) : header
        return [NSValue(range: NSRange(location: target, length: 0))]
    }
}
