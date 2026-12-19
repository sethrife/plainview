import AppKit

/// Draws a header line followed by a stand-in for the collapsed text, such as ` … },`.
/// The stand-in is drawn only. It is never part of the document.
final class CollapsedLineFragment: NSTextLayoutFragment {
    var suffix = NSAttributedString()

    private var suffixOrigin: CGPoint {
        guard let line = textLineFragments.last else { return .zero }
        // The line includes its newline, which has no width.
        return CGPoint(x: line.typographicBounds.maxX, y: line.typographicBounds.minY)
    }

    override var renderingSurfaceBounds: CGRect {
        super.renderingSurfaceBounds.union(CGRect(origin: suffixOrigin, size: suffix.size()))
    }

    override func draw(at point: CGPoint, in context: CGContext) {
        super.draw(at: point, in: context)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
        suffix.draw(at: CGPoint(x: point.x + suffixOrigin.x, y: point.y + suffixOrigin.y))
        NSGraphicsContext.restoreGraphicsState()
    }
}
