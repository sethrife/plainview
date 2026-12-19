import AppKit
import PlainviewKit

/// A scrolling text view with a gutter and collapsing.
@MainActor
public final class EditorView: TextSurface {
    public let scrollView: NSScrollView
    public let controller: FoldingController
    public let gutter: GutterView
    public var textView: NSTextView { controller.textView }

    public init(text: String, parse: ((String) -> [FoldRange])? = nil) {
        let (scrollView, textView) = makeScrollingTextView(text: text, textKit2: true)

        self.scrollView = scrollView
        controller = FoldingController(textView: textView, parse: parse)
        gutter = GutterView(scrollView: scrollView, controller: controller)
        scrollView.verticalRulerView = gutter
        scrollView.hasVerticalRuler = true
        scrollView.rulersVisible = true
    }
}
