import AppKit
import PlainviewKit

/// A scrolling text view with a gutter and collapsing.
@MainActor
public final class EditorView: TextSurface {
    public let scrollView: NSScrollView
    public let controller: FoldingController
    public let gutter: GutterView
    public var textView: NSTextView { controller.textView }

    public convenience init(text: String, grammar: Grammar? = nil) {
        self.init(text: text, grammar: grammar, textView: NSTextView(usingTextLayoutManager: true))
    }

    /// With a TextKit 2 text view made by the caller, such as a subclass.
    init(text: String, grammar: Grammar?, textView: NSTextView) {
        let (scrollView, textView) = makeScrollingTextView(text: text, textView: textView)

        self.scrollView = scrollView
        controller = FoldingController(textView: textView, grammar: grammar)
        gutter = GutterView(scrollView: scrollView, controller: controller)
        scrollView.verticalRulerView = gutter
        scrollView.hasVerticalRuler = true
        scrollView.rulersVisible = true
    }
}
