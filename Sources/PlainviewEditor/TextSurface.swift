import AppKit

/// What a document window needs from an editing area.
@MainActor
public protocol TextSurface: AnyObject {
    var scrollView: NSScrollView { get }
    var textView: NSTextView { get }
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
    let textView = NSTextView(usingTextLayoutManager: textKit2)
    if !textKit2 { textView.layoutManager?.allowsNonContiguousLayout = true }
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
    textView.string = text

    let scrollView = NSScrollView(frame: NSRect(x: 0, y: 0, width: 700, height: 500))
    scrollView.hasVerticalScroller = true
    scrollView.documentView = textView
    textView.frame = NSRect(origin: .zero, size: scrollView.contentSize)
    return (scrollView, textView)
}
