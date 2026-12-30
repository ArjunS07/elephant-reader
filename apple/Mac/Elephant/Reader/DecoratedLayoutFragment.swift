import AppKit

/// A paragraph that draws its block's decoration behind the text: the code
/// block's box, a quote's bar, or a horizontal rule. TextKit 2 asks
/// `ArticleLayoutDelegate` for one of these for any paragraph carrying
/// `.elephantBlock`.
final class DecoratedLayoutFragment: NSTextLayoutFragment {
    let decoration: BlockDecoration

    init(textElement: NSTextElement, range: NSTextRange?, decoration: BlockDecoration) {
        self.decoration = decoration
        super.init(textElement: textElement, range: range)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    private var paragraphStyle: NSParagraphStyle? {
        (textElement as? NSTextParagraph)?.attributedString.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle
    }

    /// The decoration's rectangle, in this fragment's coordinates.
    private var decorationRect: CGRect {
        let frame = layoutFragmentFrame
        let lines = textLineFragments
        guard let first = lines.first, let last = lines.last else { return .zero }
        let top = decoration.position.isFirst ? first.typographicBounds.minY : 0
        let bottom = decoration.position.isLast ? last.typographicBounds.maxY : frame.height
        // Paragraph-style indents are measured from the container's edge;
        // this fragment's own frame may already start at the indent.
        let containerWidth = textLayoutManager?.textContainer?.size.width ?? frame.maxX
        let origin = -frame.minX
        switch decoration.kind {
        case .code:
            let head = paragraphStyle?.headIndent ?? 0
            let tail = paragraphStyle?.tailIndent ?? 0
            let pad = max(0, -tail)
            let left = max(0, head - pad)
            return CGRect(x: origin + left, y: top - pad, width: containerWidth - left, height: bottom - top + pad * 2)
        case .quote(let barX):
            return CGRect(x: origin + barX, y: top + 2, width: 2, height: max(0, bottom - top - 4))
        case .rule:
            let y = (first.typographicBounds.midY).rounded() + 0.5
            return CGRect(x: origin, y: y, width: containerWidth, height: 1)
        }
    }

    override var renderingSurfaceBounds: CGRect {
        super.renderingSurfaceBounds.union(decorationRect.insetBy(dx: -1, dy: -1))
    }

    override func draw(at point: CGPoint, in context: CGContext) {
        let rect = decorationRect.offsetBy(dx: point.x, dy: point.y)
        context.saveGState()
        switch decoration.kind {
        case .code:
            let path = CGPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), cornerWidth: 4, cornerHeight: 4, transform: nil)
            context.addPath(path)
            context.setFillColor(decoration.fill.cgColor)
            context.fillPath()
            context.addPath(path)
            context.setStrokeColor(decoration.stroke.cgColor)
            context.setLineWidth(1)
            context.strokePath()
        case .quote:
            context.setFillColor(decoration.stroke.cgColor)
            context.fill(rect)
        case .rule:
            context.setFillColor(decoration.stroke.cgColor)
            context.fill(rect)
        }
        context.restoreGState()
        super.draw(at: point, in: context)
    }
}

/// Hands TextKit decorated fragments for decorated paragraphs.
final class ArticleLayoutDelegate: NSObject, NSTextLayoutManagerDelegate {
    func textLayoutManager(_ textLayoutManager: NSTextLayoutManager, textLayoutFragmentFor location: any NSTextLocation, in textElement: NSTextElement) -> NSTextLayoutFragment {
        if let paragraph = textElement as? NSTextParagraph, paragraph.attributedString.length > 0,
           let decoration = paragraph.attributedString.attribute(.elephantBlock, at: 0, effectiveRange: nil) as? BlockDecoration {
            return DecoratedLayoutFragment(textElement: textElement, range: textElement.elementRange, decoration: decoration)
        }
        return NSTextLayoutFragment(textElement: textElement, range: textElement.elementRange)
    }
}
