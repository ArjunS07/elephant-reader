import AppKit
import ElephantKit
import Markdown

extension NSAttributedString.Key {
    /// A block's decoration (quote bar, code background, rule), drawn by
    /// `DecoratedLayoutFragment`.
    static let elephantBlock = NSAttributedString.Key("elephantBlock")
    /// The id of the highlight covering this text.
    static let elephantHighlight = NSAttributedString.Key("elephantHighlight")
}

/// How a paragraph is decorated. A block of several paragraphs (a quote
/// with two paragraphs) marks where each sits, so the decoration joins up.
final class BlockDecoration: NSObject {
    enum Kind: Equatable {
        /// A bar at `barX` points from the column's leading edge.
        case quote(barX: CGFloat)
        case code
        case rule
    }

    enum Position {
        case only, first, middle, last
        var isFirst: Bool { self == .only || self == .first }
        var isLast: Bool { self == .only || self == .last }
    }

    let kind: Kind
    var position: Position
    let fill: NSColor
    let stroke: NSColor

    init(kind: Kind, position: Position = .only, fill: NSColor, stroke: NSColor) {
        self.kind = kind
        self.position = position
        self.fill = fill
        self.stroke = stroke
    }
}

/// An article ready for the text view.
struct ArticleContent {
    let text: NSAttributedString
    /// The text highlights anchor in: the article body as the web app's
    /// reader shows it, without the title, list markers or discussion.
    let anchor: AnchorText
    /// Footnote and other in-page targets, by id.
    let targets: [String: Int]
    /// Where each stored highlight landed. Highlights whose passage is no
    /// longer in the article are missing.
    var highlightRanges: [String: NSRange] = [:]
}

/// The reading settings the builder needs.
struct ArticleStyle: Equatable {
    var prefs: Preferences
    var palette: Palette

    var size: CGFloat { CGFloat(prefs.fontSize) }
    var leading: CGFloat { CGFloat(prefs.lineHeight) }
    var tracking: CGFloat { CGFloat(prefs.letterSpacing ?? 0) * size }
}

/// Turns an item's stored Markdown (CommonMark with GFM tables and
/// strikethrough, from internal/content) into attributed text, following
/// src/lib/markdown.ts and the reader's CSS. Raw HTML is shown as text,
/// never rendered, like the web app.
@MainActor
final class ArticleBuilder {
    private let style: ArticleStyle
    private let item: Item
    private let source: Source?
    private let upNext: String?
    private let out = NSMutableAttributedString()
    private var excluded: [NSRange] = []
    private var targets: [String: Int] = [:]

    /// Nesting while walking blocks.
    private var listDepth = 0
    private var quoteDepth = 0
    /// Paragraph ranges of the quote being built, to mark first/last.
    private var quoteParagraphs: [[NSRange]] = []

    private var palette: Palette { style.palette }

    init(item: Item, source: Source?, style: ArticleStyle, upNext: String? = nil) {
        self.item = item
        self.source = source
        self.style = style
        self.upNext = upNext
    }

    // MARK: Fonts

    private var body: NSFont { Typography.reading(style.prefs.fontFamily, size: style.size) }

    private func headingFont(_ level: Int) -> NSFont {
        let size: CGFloat
        switch level {
        case 1: size = min(35, max(24, style.size * 1.45))
        case 2: size = min(22.4, max(19.2, style.size * 1.25))
        case 3: size = min(19.2, max(16.8, style.size * 1.1))
        default: size = style.size
        }
        return Typography.title(size: size)
    }

    private var mono: NSFont { Typography.mono(size: (style.size * 0.78).rounded()) }

    // MARK: Paragraph styles

    private func paragraph(
        font: NSFont, leading: CGFloat? = nil, before: CGFloat = 0, after: CGFloat? = nil,
        indent: CGFloat = 0, firstIndent: CGFloat? = nil, tail: CGFloat = 0,
        alignment: NSTextAlignment = .natural, tabs: [NSTextTab] = []
    ) -> NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        let lineHeight = font.pointSize * (leading ?? self.style.leading)
        let natural = font.ascender - font.descender + font.leading
        // CSS line-height spreads the extra space around the line; TextKit
        // puts it below as line spacing, which reads the same in a column.
        style.lineSpacing = max(0, lineHeight - natural)
        style.paragraphSpacingBefore = before
        style.paragraphSpacing = after ?? self.style.size * 0.9
        style.headIndent = indent
        style.firstLineHeadIndent = firstIndent ?? indent
        style.tailIndent = tail
        style.alignment = alignment
        style.tabStops = tabs
        style.defaultTabInterval = 28
        style.lineBreakStrategy = [.pushOut, .hangulWordPriority]
        return style
    }

    private func base(_ font: NSFont, color: NSColor? = nil) -> [NSAttributedString.Key: Any] {
        [.font: font, .foregroundColor: color ?? palette.fg, .kern: style.tracking]
    }

    // MARK: Build

    func build() -> ArticleContent {
        header()
        if item.isPaper {
            paperBody()
        } else {
            byline()
            if let markdown = item.contentMarkdown, !markdown.isEmpty {
                let document = Document(parsing: Self.tidy(markdown))
                for block in document.children { self.block(block) }
            } else if !item.plainText.isEmpty {
                for chunk in item.plainText.components(separatedBy: "\n\n") where !chunk.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    appendParagraph(chunk.trimmingCharacters(in: .whitespacesAndNewlines))
                }
            }
        }
        footer()
        upNextLink()
        // A paragraph's trailing spacing after the last one only pads the end.
        trimTrailingNewline()
        let anchor = AnchorText(rendered: out.string, excluded: excluded)
        return ArticleContent(text: out, anchor: anchor, targets: targets)
    }

    /// Runs `body`, then leaves the text it appended out of the anchor text.
    private func outsideAnchor(_ body: () -> Void) {
        let start = out.length
        body()
        if out.length > start { excluded.append(NSRange(location: start, length: out.length - start)) }
    }

    private func header() {
        outsideAnchor {
            let font = headingFont(1)
            var attributes = base(font)
            attributes[.kern] = -0.02 * font.pointSize
            attributes[.paragraphStyle] = paragraph(font: font, leading: 1.22, after: style.size * 1.1)
            out.append(NSAttributedString(string: item.title + "\n", attributes: attributes))
        }
    }

    private func byline() {
        let text = item.byline(source: source)
        guard !text.isEmpty else { return }
        let font = Typography.mono(size: 11.5)
        var attributes = base(font, color: palette.secondary)
        attributes[.kern] = 0
        attributes[.paragraphStyle] = paragraph(font: font, leading: 1.5, after: style.size * 1.5)
        out.append(NSAttributedString(string: text + "\n", attributes: attributes))
    }

    private func paperBody() {
        let meta = item.metadata
        let authors = meta["authors"].map(\.strings)?.filter { !$0.isEmpty }.joined(separator: ", ") ?? ""
        let affiliations = ((meta["affiliations"].map(\.strings) ?? []) + [meta["venue"]?.string].compactMap { $0 })
            .filter { !$0.isEmpty }.joined(separator: ", ")
        if !authors.isEmpty { appendParagraph(authors, after: 0) }
        if !affiliations.isEmpty { appendParagraph(affiliations, color: palette.secondary, after: style.size * 0.4) }
        let date = Formatting.mediumDate(item.publishedAt)
        if !date.isEmpty {
            let font = Typography.mono(size: 11.5)
            var attributes = base(font, color: palette.secondary)
            attributes[.paragraphStyle] = paragraph(font: font, leading: 1.5, after: style.size * 1.5)
            out.append(NSAttributedString(string: date + "\n", attributes: attributes))
        }
        if let abstract = meta["abstract"]?.string, !abstract.isEmpty { appendParagraph(abstract) }
        if let links = meta["links"]?.array, !links.isEmpty {
            let line = NSMutableAttributedString()
            for (index, link) in links.enumerated() {
                guard let label = link["label"]?.string else { continue }
                if index > 0 { line.append(NSAttributedString(string: "   ", attributes: base(body))) }
                var attributes = base(body)
                if let url = link["url"]?.string.flatMap(Self.safeURL) { attributes[.link] = url }
                line.append(NSAttributedString(string: label, attributes: attributes))
            }
            line.append(NSAttributedString(string: "\n", attributes: base(body)))
            line.addAttribute(.paragraphStyle, value: paragraph(font: body), range: NSRange(location: 0, length: line.length))
            out.append(line)
        }
    }

    private func appendParagraph(_ text: String, color: NSColor? = nil, after: CGFloat? = nil) {
        var attributes = base(body, color: color)
        attributes[.paragraphStyle] = paragraph(font: body, after: after)
        out.append(NSAttributedString(string: text + "\n", attributes: attributes))
    }

    // MARK: Blocks

    /// Indent for the current list and quote nesting.
    private var indent: CGFloat { CGFloat(listDepth) * style.size * 1.5 + CGFloat(quoteDepth) * style.size }

    private func block(_ markup: Markup) {
        switch markup {
        case let paragraph as Paragraph:
            self.paragraph(paragraph)
        case let heading as Heading:
            self.heading(heading)
        case let quote as BlockQuote:
            blockQuote(quote)
        case let code as CodeBlock:
            codeBlock(code.code)
        case let html as HTMLBlock:
            // Shown as text, as markdown-it does with html: false.
            codeBlock(html.rawHTML)
        case let list as UnorderedList:
            self.list(Array(list.listItems), ordered: false, start: 1)
        case let list as OrderedList:
            self.list(Array(list.listItems), ordered: true, start: Int(list.startIndex))
        case is ThematicBreak:
            rule()
        case let table as Markdown.Table:
            self.table(table)
        default:
            for child in markup.children { block(child) }
        }
    }

    private func paragraph(_ paragraph: Paragraph, marker: String? = nil) {
        let start = out.length
        // A paragraph that is only an image (and maybe a link around it)
        // is a figure: centered, with room around it.
        let images = paragraph.children.compactMap { child -> Markdown.Image? in
            if let image = child as? Markdown.Image { return image }
            if let link = child as? Markdown.Link, link.childCount == 1 { return link.child(at: 0) as? Markdown.Image }
            return nil
        }
        let isFigure = !images.isEmpty && images.count == paragraph.children.filter({ !($0 is SoftBreak) && !(($0 as? Markdown.Text)?.string.trimmingCharacters(in: .whitespaces).isEmpty ?? false) }).count
        if let marker { appendMarker(marker) }
        for child in paragraph.children { inline(child, attributes: base(body, color: quoteDepth > 0 ? palette.secondary : nil)) }
        out.append(NSAttributedString(string: "\n", attributes: base(body)))
        let font = body
        let style: NSParagraphStyle
        if isFigure {
            style = self.paragraph(font: font, leading: 1, before: self.style.size * 0.8, after: self.style.size * 1.4, alignment: .center)
        } else if marker != nil {
            let markerWidth = self.style.size * 1.5
            style = self.paragraph(font: font, after: self.style.size * 0.35, indent: indent, firstIndent: indent - markerWidth,
                                   tabs: [NSTextTab(textAlignment: .left, location: indent)])
        } else {
            style = self.paragraph(font: font, after: listDepth > 0 ? self.style.size * 0.35 : nil, indent: indent)
        }
        let range = NSRange(location: start, length: out.length - start)
        out.addAttribute(.paragraphStyle, value: style, range: range)
        noteQuoteParagraph(range)
    }

    private func appendMarker(_ marker: String) {
        outsideAnchor {
            var attributes = base(body, color: palette.muted)
            attributes[.font] = Typography.reading(style.prefs.fontFamily, size: style.size, weight: marker == "•" ? .regular : .medium)
            out.append(NSAttributedString(string: marker + "\t", attributes: attributes))
        }
    }

    private func heading(_ heading: Heading) {
        let start = out.length
        let font = headingFont(heading.level)
        var attributes = base(font)
        attributes[.kern] = -0.02 * font.pointSize
        for child in heading.children { inline(child, attributes: attributes) }
        out.append(NSAttributedString(string: "\n", attributes: attributes))
        let before: CGFloat
        let after: CGFloat
        switch heading.level {
        case 1, 2: before = 30; after = 8
        case 3: before = 24; after = 6
        default: before = 20; after = 5
        }
        let range = NSRange(location: start, length: out.length - start)
        out.addAttribute(.paragraphStyle, value: paragraph(font: font, leading: 1.22, before: before, after: after, indent: indent), range: range)
        noteQuoteParagraph(range)
    }

    private func blockQuote(_ quote: BlockQuote) {
        quoteDepth += 1
        quoteParagraphs.append([])
        for child in quote.children { block(child) }
        quoteDepth -= 1
        let ranges = quoteParagraphs.removeLast()
        let barX = indent + style.size * 0.15
        for (index, range) in ranges.enumerated() {
            let position: BlockDecoration.Position = ranges.count == 1 ? .only : index == 0 ? .first : index == ranges.count - 1 ? .last : .middle
            out.addAttribute(.elephantBlock, value: BlockDecoration(kind: .quote(barX: barX), position: position, fill: .clear, stroke: palette.border), range: range)
            // Space around the quote as a whole, not between its paragraphs.
            if let style = (out.attribute(.paragraphStyle, at: range.location, effectiveRange: nil) as? NSParagraphStyle)?.mutableCopy() as? NSMutableParagraphStyle {
                if position.isFirst { style.paragraphSpacingBefore = max(style.paragraphSpacingBefore, self.style.size * 0.4) }
                if position.isLast { style.paragraphSpacing = max(style.paragraphSpacing, self.style.size * 1.25) }
                out.addAttribute(.paragraphStyle, value: style, range: range)
            }
        }
        // An outer quote also contains these paragraphs.
        if !quoteParagraphs.isEmpty { quoteParagraphs[quoteParagraphs.count - 1].append(contentsOf: ranges) }
    }

    private func noteQuoteParagraph(_ range: NSRange) {
        if !quoteParagraphs.isEmpty { quoteParagraphs[quoteParagraphs.count - 1].append(range) }
    }

    /// One paragraph, lines joined with line separators, so the background
    /// is drawn as one box.
    private func codeBlock(_ code: String) {
        let start = out.length
        var text = code
        while text.hasSuffix("\n") { text.removeLast() }
        text = text.replacingOccurrences(of: "\t", with: "    ").replacingOccurrences(of: "\n", with: "\u{2028}")
        var attributes = base(mono, color: palette.fg)
        attributes[.kern] = 0
        out.append(NSAttributedString(string: text + "\n", attributes: attributes))
        let pad = style.size * 0.75
        let paragraphStyle = paragraph(font: mono, leading: 1.55, before: style.size * 0.4 + pad, after: style.size * 1.2 + pad,
                                       indent: indent + pad, tail: -pad)
        let range = NSRange(location: start, length: out.length - start)
        out.addAttribute(.paragraphStyle, value: paragraphStyle, range: range)
        out.addAttribute(.elephantBlock, value: BlockDecoration(kind: .code, fill: palette.surface, stroke: palette.border), range: range)
        noteQuoteParagraph(range)
    }

    private func list(_ items: [ListItem], ordered: Bool, start: Int) {
        listDepth += 1
        for (index, item) in items.enumerated() {
            var marker: String? = ordered ? "\(start + index)." : (listDepth.isMultiple(of: 2) ? "◦" : "•")
            if let checkbox = item.checkbox { marker = checkbox == .checked ? "☑" : "☐" }
            for child in item.children {
                if let paragraph = child as? Paragraph {
                    self.paragraph(paragraph, marker: marker)
                    marker = nil
                } else {
                    if let marker { appendMarkerParagraph(marker) }
                    marker = nil
                    block(child)
                }
            }
        }
        listDepth -= 1
        // Space after the list as a whole.
        if listDepth == 0, out.length > 0,
           let style = (out.attribute(.paragraphStyle, at: out.length - 1, effectiveRange: nil) as? NSParagraphStyle)?.mutableCopy() as? NSMutableParagraphStyle {
            var range = NSRange()
            _ = out.attribute(.paragraphStyle, at: out.length - 1, effectiveRange: &range)
            style.paragraphSpacing = self.style.size * 0.9
            out.addAttribute(.paragraphStyle, value: style, range: range)
        }
    }

    /// A list item that starts with something other than a paragraph.
    private func appendMarkerParagraph(_ marker: String) {
        let start = out.length
        appendMarker(marker)
        out.append(NSAttributedString(string: "\n", attributes: base(body)))
        out.addAttribute(.paragraphStyle, value: paragraph(font: body, after: 0, indent: indent, firstIndent: indent - style.size * 1.5),
                         range: NSRange(location: start, length: out.length - start))
    }

    private func rule() {
        outsideAnchor {
            let start = out.length
            out.append(NSAttributedString(string: "\u{00A0}\n", attributes: base(body)))
            let range = NSRange(location: start, length: out.length - start)
            out.addAttribute(.paragraphStyle, value: paragraph(font: body, leading: 1, before: style.size, after: style.size), range: range)
            out.addAttribute(.elephantBlock, value: BlockDecoration(kind: .rule, fill: .clear, stroke: palette.border), range: range)
        }
    }

    private func table(_ table: Markdown.Table) {
        var rows: [[NSAttributedString]] = []
        let cellFont = Typography.reading(style.prefs.fontFamily, size: (style.size * 0.9).rounded())
        let headFont = Typography.reading(style.prefs.fontFamily, size: (style.size * 0.9).rounded(), weight: .semibold)
        func cells(_ row: Markup, font: NSFont, color: NSColor) -> [NSAttributedString] {
            row.children.map { cell in
                let saved = out.length
                for child in cell.children { inline(child, attributes: base(font, color: color)) }
                let text = out.attributedSubstring(from: NSRange(location: saved, length: out.length - saved))
                out.deleteCharacters(in: NSRange(location: saved, length: out.length - saved))
                return text
            }
        }
        rows.append(cells(table.head, font: headFont, color: palette.secondary))
        for row in table.body.rows { rows.append(cells(row, font: cellFont, color: palette.fg)) }
        let alignments = table.columnAlignments.map { alignment -> NSTextAlignment in
            switch alignment {
            case .some(.center): return .center
            case .some(.right): return .right
            default: return .left
            }
        }
        attachment(TableAttachment(rows: rows, alignments: alignments, palette: palette, font: cellFont))
    }

    /// A block attachment (a table) on its own line.
    private func attachment(_ attachment: NSTextAttachment) {
        outsideAnchor {
            let start = out.length
            out.append(NSAttributedString(attachment: attachment))
            out.append(NSAttributedString(string: "\n", attributes: base(body)))
            out.addAttribute(.paragraphStyle, value: paragraph(font: body, leading: 1, before: style.size * 0.4, after: style.size * 1.3, indent: indent),
                             range: NSRange(location: start, length: out.length - start))
        }
    }

    // MARK: Inline

    private func inline(_ markup: Markup, attributes: [NSAttributedString.Key: Any]) {
        switch markup {
        case let text as Markdown.Text:
            out.append(NSAttributedString(string: text.string, attributes: attributes))
        case is SoftBreak:
            out.append(NSAttributedString(string: " ", attributes: attributes))
        case is LineBreak:
            out.append(NSAttributedString(string: "\u{2028}", attributes: attributes))
        case let code as InlineCode:
            var next = attributes
            let size = ((attributes[.font] as? NSFont)?.pointSize ?? style.size) * 0.86
            next[.font] = Typography.mono(size: size)
            next[.kern] = 0
            next[.backgroundColor] = palette.surface
            out.append(NSAttributedString(string: code.code, attributes: next))
        case let html as InlineHTML:
            out.append(NSAttributedString(string: html.rawHTML, attributes: attributes))
        case is Emphasis:
            var next = attributes
            next[.font] = convert(attributes[.font], italic: true)
            for child in markup.children { inline(child, attributes: next) }
        case is Strong:
            var next = attributes
            next[.font] = convert(attributes[.font], bold: true)
            for child in markup.children { inline(child, attributes: next) }
        case is Strikethrough:
            var next = attributes
            next[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
            for child in markup.children { inline(child, attributes: next) }
        case let link as Markdown.Link:
            self.link(link, attributes: attributes)
        case let image as Markdown.Image:
            self.image(image)
        default:
            for child in markup.children { inline(child, attributes: attributes) }
        }
    }

    private func convert(_ font: Any?, italic: Bool = false, bold: Bool = false) -> NSFont {
        let font = (font as? NSFont) ?? body
        let family = font.familyName ?? ""
        // Reading fonts are variable; pick the variation rather than a trait.
        if let id = Preferences.fonts.first(where: { Typography.readingFamily($0) == family }) {
            let isItalic = italic || font.fontDescriptor.symbolicTraits.contains(.italic)
            let isBold = bold || font.fontDescriptor.symbolicTraits.contains(.bold)
            return Typography.reading(id, size: font.pointSize, weight: isBold ? .semibold : .regular, italic: isItalic)
        }
        var result = font
        if italic { result = NSFontManager.shared.convert(result, toHaveTrait: .italicFontMask) }
        if bold { result = NSFontManager.shared.convert(result, toHaveTrait: .boldFontMask) }
        return result
    }

    private func link(_ link: Markdown.Link, attributes: [NSAttributedString.Key: Any]) {
        let raw = link.destination ?? ""
        // internal/content puts a link's own id in its title: "id:fnref1".
        if let title = link.title, title.hasPrefix("id:") {
            let id = String(title.dropFirst(3))
            if Self.isFragmentID(id) { targets[id] = out.length }
        }
        var next = attributes
        if let fragment = Self.fragment(raw, page: item.canonicalUrl) {
            next[.link] = URL(string: "elephant-fragment:\(fragment)")
            // Footnote markers read as marks, not underlined links.
            next[.underlineStyle] = 0
        } else if let url = Self.safeURL(raw) {
            next[.link] = url
        }
        for child in link.children { inline(child, attributes: next) }
    }

    private func image(_ image: Markdown.Image) {
        guard var raw = image.source, raw.hasPrefix("http://") || raw.hasPrefix("https://") else { return }
        // Ask for https rather than show a broken image; most hosts serve both.
        if raw.hasPrefix("http://") { raw = "https://" + raw.dropFirst("http://".count) }
        guard let url = URL(string: raw) else { return }
        var size: CGSize?
        if let title = image.title, title.hasPrefix("size:") {
            let parts = title.dropFirst(5).split(separator: "x").compactMap { Double($0) }
            if parts.count == 2, parts[0] > 0, parts[1] > 0 { size = CGSize(width: parts[0], height: parts[1]) }
        }
        let attachment = RemoteImageAttachment(itemID: item.id, url: url, size: size, alt: image.plainText, placeholder: palette.surface)
        outsideAnchor {
            out.append(NSAttributedString(attachment: attachment))
        }
    }

    // MARK: Footer

    /// Traction and the discussion quotes, below the article. Not part of
    /// the anchor text, like the web reader's.
    private func footer() {
        let traction = item.tractionNote ?? (item.isPaper ? item.metadata["tractionNote"]?.string : nil)
        let quotes = (item.discussionQuotes?.isEmpty == false ? item.discussionQuotes : nil) ?? []
        guard traction?.isEmpty == false || !quotes.isEmpty else { return }
        outsideAnchor {
            let small = NSFont.systemFont(ofSize: 13)
            if let traction, !traction.isEmpty {
                var attributes = base(small, color: palette.secondary)
                attributes[.kern] = 0
                attributes[.paragraphStyle] = paragraph(font: small, leading: 1.5, before: style.size, after: style.size)
                out.append(NSAttributedString(string: traction.replacingOccurrences(of: " · ", with: ", ") + "\n", attributes: attributes))
            }
            guard !quotes.isEmpty else { return }
            let headFont = Typography.title(size: 19)
            var head = base(headFont)
            head[.paragraphStyle] = paragraph(font: headFont, leading: 1.22, before: style.size * 1.6, after: 10)
            out.append(NSAttributedString(string: "Discussion\n", attributes: head))
            let quoteFont = Typography.reading(style.prefs.fontFamily, size: min(18, max(14, style.size * 0.9)))
            for quote in quotes {
                let start = out.length
                var text = base(quoteFont, color: palette.secondary)
                text[.paragraphStyle] = paragraph(font: quoteFont, leading: 1.6, after: 4, indent: style.size)
                out.append(NSAttributedString(string: quote.text + "\n", attributes: text))
                out.addAttribute(.elephantBlock, value: BlockDecoration(kind: .quote(barX: style.size * 0.15), fill: .clear, stroke: palette.border),
                                 range: NSRange(location: start, length: out.length - start))
                let caption = NSMutableAttributedString()
                var speaker = base(small, color: palette.secondary)
                speaker[.kern] = 0
                if let raw = quote.url, let url = Self.safeURL(raw) { speaker[.link] = url }
                caption.append(NSAttributedString(string: quote.speaker, attributes: speaker))
                var rest = base(small, color: palette.muted)
                rest[.kern] = 0
                for part in [quote.affiliation, quote.traction].compactMap({ $0 }) where !part.isEmpty {
                    caption.append(NSAttributedString(string: "   " + part, attributes: rest))
                }
                caption.append(NSAttributedString(string: "\n", attributes: rest))
                caption.addAttribute(.paragraphStyle, value: paragraph(font: small, leading: 1.4, after: style.size * 1.1, indent: style.size),
                                     range: NSRange(location: 0, length: caption.length))
                out.append(caption)
            }
        }
    }

    /// "Up next" and the next item's title, which opens it.
    private func upNextLink() {
        guard let upNext, !upNext.isEmpty else { return }
        outsideAnchor {
            out.append(NSAttributedString(string: "\u{00A0}\n", attributes: base(body)))
            let ruleRange = NSRange(location: out.length - 2, length: 2)
            out.addAttribute(.paragraphStyle, value: paragraph(font: body, leading: 1, before: style.size * 2, after: style.size * 0.6), range: ruleRange)
            out.addAttribute(.elephantBlock, value: BlockDecoration(kind: .rule, fill: .clear, stroke: palette.border), range: ruleRange)
            let small = NSFont.systemFont(ofSize: 12)
            var label = base(small, color: palette.secondary)
            label[.kern] = 0
            label[.paragraphStyle] = paragraph(font: small, leading: 1.4, after: 4)
            out.append(NSAttributedString(string: "Up next\n", attributes: label))
            let titleFont = Typography.title(size: 18)
            var title = base(titleFont)
            title[.link] = URL(string: "elephant-next:")
            title[.paragraphStyle] = paragraph(font: titleFont, leading: 1.3, after: 0)
            out.append(NSAttributedString(string: upNext + " →\n", attributes: title))
        }
    }

    private func trimTrailingNewline() {
        if out.string.hasSuffix("\n") { out.deleteCharacters(in: NSRange(location: out.length - 1, length: 1)) }
    }

    // MARK: Links

    /// http(s) and mailto links; everything else (relative, javascript:)
    /// renders as plain text, like safeUrl in src/lib/format.ts.
    static func safeURL(_ raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, !trimmed.unicodeScalars.contains(where: { $0.value <= 31 || $0.value == 127 || $0.properties.isWhitespace }),
              let url = URL(string: trimmed), let scheme = url.scheme?.lowercased(),
              ["http", "https", "mailto"].contains(scheme) else { return nil }
        return url
    }

    static func isFragmentID(_ id: String) -> Bool {
        !id.isEmpty && id.count <= 200 && id.allSatisfy { $0.isLetter || $0.isNumber || "_:.-".contains($0) }
    }

    /// "#fn1", or the article's own URL with a fragment: a link within the
    /// article (footnotes). Nil for every other link.
    static func fragment(_ raw: String, page: String) -> String? {
        var id: String?
        if raw.hasPrefix("#") {
            id = String(raw.dropFirst())
        } else if let url = URLComponents(string: raw), let base = URLComponents(string: page), let fragment = url.fragment,
                  url.host == base.host, url.path == base.path, url.query == base.query, url.scheme == base.scheme {
            id = fragment
        }
        guard let decoded = id?.removingPercentEncoding, isFragmentID(decoded) else { return nil }
        return decoded
    }

    /// tidyMarkdown from src/lib/markdown.ts: old articles separate
    /// adjacent lists with a literal <!--THE END--> line.
    static func tidy(_ source: String) -> String {
        let marker = "<!--THE END-->"
        guard source.contains(marker) else { return source }
        var alter = false
        var previous = false
        var out: [String] = []
        for var line in source.components(separatedBy: "\n") {
            if line.trimmingCharacters(in: .whitespaces) == marker {
                alter = !previous
                continue
            }
            if line.isEmpty || line.hasPrefix(" ") || line.hasPrefix("\t") {
                // Still inside the list.
            } else if line.hasPrefix("- ") {
                if alter { line = "* " + line.dropFirst(2) }
            } else if let match = line.firstMatch(of: #/^(\d{1,9})\. /#) {
                if alter { line = "\(match.1)) " + line[match.range.upperBound...] }
            } else {
                alter = false
            }
            previous = alter
            out.append(line)
        }
        return out.joined(separator: "\n")
    }
}
