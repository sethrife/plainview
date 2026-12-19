import AppKit
import PlainviewKit

/// Connects a TextKit 2 text view to a `FoldState`.
@MainActor
public final class FoldingController: NSObject {
    public let textView: NSTextView
    public private(set) var state = FoldState()
    public private(set) var lines = LineIndex("")
    public var onChange: (() -> Void)?

    /// The text as of the last parse.
    private var parsedText = ""
    private let parse: ((String) -> [FoldRange])?
    private let layoutManager: NSTextLayoutManager
    private let contentStorage: NSTextContentStorage

    public init(textView: NSTextView, parse: ((String) -> [FoldRange])? = nil) {
        guard let layoutManager = textView.textLayoutManager,
              let contentStorage = textView.textContentStorage else {
            preconditionFailure("FoldingController needs a TextKit 2 text view")
        }
        self.textView = textView
        self.parse = parse
        self.layoutManager = layoutManager
        self.contentStorage = contentStorage
        super.init()
        contentStorage.delegate = self
        layoutManager.delegate = self
        textView.delegate = self
        textView.textStorage?.delegate = self
        lines = LineIndex(textView.string)
        reparse()
    }

    public func toggle(line: Int) {
        guard let fold = state.fold(atLine: line) else { return }
        state.toggle(fold)
        relayout(from: lines.range(ofLine: line).location, to: NSMaxRange(fold.hiddenRange))
        if state.isCollapsed(fold) { moveSelectionOut(of: fold) }
        onChange?()
    }

    public func reveal(_ range: NSRange) {
        guard let first = state.hiddenRange(containing: range.location)
            ?? state.hiddenRanges.first(where: { NSIntersectionRange($0, range).length > 0 }) else { return }
        guard state.reveal(range) else { return }
        relayout(from: max(0, first.location - 1), to: max(NSMaxRange(first), NSMaxRange(range)))
        onChange?()
    }

    private func reparse() {
        guard let parse else { return }
        let text = textView.string
        parsedText = text
        state.setFolds(Fold.resolve(parse(text), in: text, lines: lines))
    }

    private func moveSelectionOut(of fold: Fold) {
        let selection = textView.selectedRange()
        let hidden = fold.hiddenRange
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
    public func textStorage(
        _ textStorage: NSTextStorage,
        didProcessEditing editedMask: NSTextStorageEditActions,
        range editedRange: NSRange,
        changeInLength delta: Int
    ) {
        guard editedMask.contains(.editedCharacters) else { return }
        lines.update(text: textStorage.string as NSString, editedRange: editedRange, delta: delta)
        guard parse != nil else {
            onChange?()
            return
        }
        let hadHidden = !state.hiddenRanges.isEmpty
        let exact = TextEdit.exactRange(
            old: parsedText as NSString, new: textStorage.string as NSString, editedRange: editedRange, delta: delta)
        state.applyEdit(editedRange: exact, delta: delta)
        reparse()
        if hadHidden {
            // Editing can expand or move folds; refresh once this edit has finished.
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.relayout(from: 0, to: self.textView.textStorage?.length ?? 0)
                self.onChange?()
            }
        }
        onChange?()
    }
}

extension FoldingController: NSTextViewDelegate {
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
