import AppKit

/// What a document window needs from an editing area.
@MainActor
public protocol TextSurface: AnyObject {
    var scrollView: NSScrollView { get }
    var textView: NSTextView { get }
    /// The view that takes keyboard focus. The text view, except for the record list.
    var focusView: NSView { get }
}

extension TextSurface {
    public var focusView: NSView { textView }
}

/// A plain editing area on TextKit 1, which stays fast with very large files.
/// It has no line numbers and no collapsing.
@MainActor
public final class LargeTextView: TextSurface {
    public let scrollView: NSScrollView
    public let textView: NSTextView

    public init(text: String) {
        (scrollView, textView) = makeScrollingTextView(text: text, textKit2: false)
    }
}

/// The text view settings shared by both editing areas.
@MainActor
func makeScrollingTextView(text: String, textKit2: Bool) -> (NSScrollView, NSTextView) {
    makeScrollingTextView(text: text, textView: NSTextView(usingTextLayoutManager: textKit2))
}

#if DEBUG
/// Turns Writing Tools off in every editing area made from now on, for tests. Writing Tools shows its button in a child
/// window a moment after the selection changes, and crashes the process if that window was dropped by then, which tests
/// do with every window they make.
@MainActor public var writingToolsOffForTesting = false
#endif

/// The same, with a text view, and maybe a scroll view, made by the caller, such as subclasses.
@MainActor
func makeScrollingTextView(text: String, textView: NSTextView,
                           scrollView: NSScrollView = NSScrollView()) -> (NSScrollView, NSTextView) {
    #if DEBUG
    if writingToolsOffForTesting { textView.writingToolsBehavior = .none }
    #endif
    if textView.textLayoutManager == nil { textView.layoutManager?.allowsNonContiguousLayout = true }
    textView.isRichText = false
    textView.allowsUndo = true
    textView.usesFindBar = true
    textView.isIncrementalSearchingEnabled = true
    textView.isAutomaticQuoteSubstitutionEnabled = false
    textView.isAutomaticDashSubstitutionEnabled = false
    textView.isAutomaticTextReplacementEnabled = false
    textView.isAutomaticSpellingCorrectionEnabled = false
    textView.font = .monospacedSystemFont(ofSize: 13, weight: .regular)
    textView.textColor = .textColor
    textView.isVerticallyResizable = true
    textView.autoresizingMask = [.width]
    textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
    scrollView.frame = NSRect(x: 0, y: 0, width: 700, height: 500)
    scrollView.hasVerticalScroller = true
    scrollView.documentView = textView
    textView.frame = NSRect(origin: .zero, size: scrollView.contentSize)
    // Set once the text view is in place. Set before, the view kept its bottom in place as the text grew,
    // so large files opened scrolled to the end. Setting the text also leaves the caret at the end.
    textView.string = text
    textView.setSelectedRange(NSRange(location: 0, length: 0))
    return (scrollView, textView)
}

/// Wraps the text's lines to the view, or leaves them whole, to scroll sideways.
@MainActor
public func setWrapping(_ wraps: Bool, of textView: NSTextView, in scrollView: NSScrollView) {
    // Without what a gutter covers.
    let insets = scrollView.contentView.contentInsets
    let width = max(0, scrollView.contentSize.width - insets.left - insets.right)
    scrollView.hasHorizontalScroller = !wraps
    textView.isHorizontallyResizable = !wraps
    textView.textContainer?.widthTracksTextView = wraps
    textView.textContainer?.size = NSSize(width: wraps ? width : CGFloat.greatestFiniteMagnitude,
                                          height: CGFloat.greatestFiniteMagnitude)
    if wraps { textView.setFrameSize(NSSize(width: width, height: textView.frame.height)) }
}
