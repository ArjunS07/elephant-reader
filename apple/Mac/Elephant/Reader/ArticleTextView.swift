import AppKit
import ElephantKit

/// The reading surface: a read-only TextKit 2 text view, so selection,
/// Look Up, Services, Writing Tools, the find bar, drag and copy, and
/// accessibility all come from AppKit. It adds a centered reading column,
/// keyboard scrolling (Space, arrows, Page keys), highlights, and notes in
/// the margin when the window is wide enough.
final class ArticleTextView: NSTextView {
    struct Callbacks {
        var createHighlight: (AnchorText.Quote, _ color: String, _ withNote: Bool) -> Void = { _, _, _ in }
        var editHighlight: (_ id: String, _ rect: NSRect) -> Void = { _, _ in }
        var recolorHighlight: (_ id: String, _ color: String) -> Void = { _, _ in }
        var deleteHighlight: (_ id: String) -> Void = { _ in }
        var step: (Int) -> Void = { _ in }
    }

    var callbacks = Callbacks()
    var anchor: AnchorText?
    var targets: [String: Int] = [:]
    /// Highlight id → its range in the text.
    var highlightRanges: [String: NSRange] = [:] { didSet { needsNoteLayout = true } }
    var highlights: [Highlight] = [] { didSet { needsNoteLayout = true } }
    var palette = Palette.warm
    /// The reading column, in points.
    var columnWidth: CGFloat = 672 { didSet { if columnWidth != oldValue { updateContainer() } } }
    var alignLeft = false { didSet { if alignLeft != oldValue { updateContainer() } } }

    static let minGutter: CGFloat = 36
    static let topInset: CGFloat = 40
    static let bottomInset: CGFloat = 120

    private let layoutDelegate = ArticleLayoutDelegate()
    private var noteViews: [String: MarginNoteView] = [:]
    private var needsNoteLayout = false

    // MARK: Setup

    static func make() -> ArticleTextView {
        let view = ArticleTextView(usingTextLayoutManager: true)
        view.configure()
        return view
    }

    private func configure() {
        isEditable = false
        isSelectable = true
        isRichText = true
        importsGraphics = false
        allowsUndo = false
        usesFindBar = true
        isIncrementalSearchingEnabled = true
        displaysLinkToolTips = true
        isAutomaticLinkDetectionEnabled = false
        isVerticallyResizable = true
        isHorizontallyResizable = false
        autoresizingMask = [.width]
        minSize = NSSize(width: 0, height: 0)
        maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textContainer?.widthTracksTextView = false
        textContainer?.lineFragmentPadding = 0
        textContainerInset = NSSize(width: 0, height: Self.topInset)
        textLayoutManager?.delegate = layoutDelegate
        setAccessibilityLabel("Article")
    }

    func apply(_ palette: Palette) {
        self.palette = palette
        backgroundColor = palette.bg
        drawsBackground = true
        insertionPointColor = palette.accent
        selectedTextAttributes = [.backgroundColor: palette.accent.withAlphaComponent(palette.isDark ? 0.42 : 0.24)]
        linkTextAttributes = [
            .foregroundColor: palette.accent,
            .underlineStyle: NSUnderlineStyle.single.rawValue,
            .underlineColor: palette.accent.withAlphaComponent(0.45),
            .cursor: NSCursor.pointingHand,
        ]
        appearance = palette.appearance
        for view in noteViews.values { view.apply(palette) }
    }

    // MARK: Column

    override func setFrameSize(_ newSize: NSSize) {
        let changed = newSize.width != frame.width
        super.setFrameSize(newSize)
        if changed { updateContainer() }
    }

    private var columnX: CGFloat {
        let width = textContainer?.size.width ?? columnWidth
        if alignLeft { return max(Self.minGutter, min(96, (bounds.width - width) / 2)) }
        return max(Self.minGutter, ((bounds.width - width) / 2).rounded())
    }

    private func updateContainer() {
        guard let container = textContainer else { return }
        let width = max(200, min(columnWidth, bounds.width - Self.minGutter * 2))
        if abs(container.size.width - width) > 0.5 {
            container.size = NSSize(width: width, height: CGFloat.greatestFiniteMagnitude)
        }
        needsNoteLayout = true
        needsLayout = true
        needsDisplay = true
    }

    override var textContainerOrigin: NSPoint {
        NSPoint(x: columnX, y: Self.topInset)
    }

    // MARK: Content

    func setContent(_ content: ArticleContent) {
        anchor = content.anchor
        targets = content.targets
        textStorage?.setAttributedString(content.text)
        if let manager = textLayoutManager {
            manager.ensureLayout(for: manager.documentRange)
            manager.textViewportLayoutController.layoutViewport()
        }
        sizeToFitContent()
        needsNoteLayout = true
    }

    /// The document is laid out in full (articles are short enough), so the
    /// view's height, and with it the scroll position, is exact.
    func sizeToFitContent() {
        guard let manager = textLayoutManager else { return }
        var height: CGFloat = 0
        manager.enumerateTextLayoutFragments(from: manager.documentRange.endLocation, options: [.reverse, .ensuresLayout]) { fragment in
            height = fragment.layoutFragmentFrame.maxY
            return false
        }
        let total = ceil(height + Self.topInset + Self.bottomInset)
        let visible = enclosingScrollView?.contentSize.height ?? 0
        setFrameSize(NSSize(width: frame.width, height: max(total, visible)))
    }

    override func layout() {
        super.layout()
        if needsNoteLayout { layoutNotes() }
    }

    // MARK: Keyboard

    override func keyDown(with event: NSEvent) {
        let modifiers = event.modifierFlags.intersection([.command, .option, .control])
        guard modifiers.isEmpty, let scroll = enclosingScrollView else { return super.keyDown(with: event) }
        let shift = event.modifierFlags.contains(.shift)
        let page = scroll.contentView.bounds.height - 60
        let line: CGFloat = 64
        switch event.specialKey {
        case .downArrow? where !shift: return animateScroll(by: line)
        case .upArrow? where !shift: return animateScroll(by: -line)
        case .pageDown?: return animateScroll(by: page)
        case .pageUp?: return animateScroll(by: -page)
        case .home?: return animateScroll(to: 0)
        case .end?: return animateScroll(to: .greatestFiniteMagnitude)
        default: break
        }
        switch event.charactersIgnoringModifiers {
        case " ": return animateScroll(by: shift ? -page : page)
        case "j": return callbacks.step(1)
        case "k": return callbacks.step(-1)
        default: return super.keyDown(with: event)
        }
    }

    private func animateScroll(by delta: CGFloat) {
        guard let clip = enclosingScrollView?.contentView else { return }
        animateScroll(to: clip.bounds.origin.y + delta)
    }

    func animateScroll(to y: CGFloat, duration: TimeInterval = 0.18) {
        guard let scroll = enclosingScrollView else { return }
        let clip = scroll.contentView
        let maxY = max(0, frame.height - clip.bounds.height)
        let target = NSPoint(x: clip.bounds.origin.x, y: min(maxY, max(0, y)))
        NSAnimationContext.runAnimationGroup { context in
            context.duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : duration
            context.allowsImplicitAnimation = true
            clip.animator().setBoundsOrigin(target)
        } completionHandler: {
            scroll.reflectScrolledClipView(clip)
        }
    }

    /// Scrolls so `range` sits a third of the way down the view.
    func reveal(_ range: NSRange, flash: Bool = true) {
        guard let rect = rect(for: range), let clip = enclosingScrollView?.contentView else { return }
        animateScroll(to: rect.minY - clip.bounds.height / 3, duration: 0.3)
        if flash {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.32) { [weak self] in self?.showFindIndicator(for: range) }
        }
    }

    // MARK: Geometry

    /// The first line's rectangle of a range, in view coordinates.
    func rect(for range: NSRange) -> NSRect? {
        guard let window, range.location != NSNotFound else { return nil }
        let screen = firstRect(forCharacterRange: range, actualRange: nil)
        guard screen != .zero else { return nil }
        let inWindow = window.convertFromScreen(screen)
        return convert(inWindow, from: nil)
    }

    func highlightID(at index: Int) -> String? {
        highlightRanges.first { NSLocationInRange(index, $0.value) }?.key
    }

    // MARK: Mouse

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let index = characterIndexForInsertion(at: point)
        let hit = event.clickCount == 1 ? highlightID(at: index) : nil
        super.mouseDown(with: event)
        // A click (not a drag that selected text) on a highlight edits it.
        if let hit, selectedRange().length == 0, let range = highlightRanges[hit], let rect = rect(for: range) {
            callbacks.editHighlight(hit, rect)
        }
    }

    // MARK: Menu

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = super.menu(for: event) ?? NSMenu()
        let point = convert(event.locationInWindow, from: nil)
        let index = characterIndexForInsertion(at: point)
        var items: [NSMenuItem] = []
        if selectedRange().length > 0, quoteForSelection() != nil {
            items.append(NSMenuItem(title: "Highlight", action: #selector(highlightSelection(_:)), keyEquivalent: ""))
            let colors = NSMenuItem(title: "Highlight in Color", action: nil, keyEquivalent: "")
            colors.submenu = colorMenu(action: #selector(highlightSelectionInColor(_:)), current: nil, id: nil)
            items.append(colors)
            items.append(NSMenuItem(title: "Highlight and Add Note…", action: #selector(highlightWithNote(_:)), keyEquivalent: ""))
        } else if let id = highlightID(at: index) {
            let current = highlights.first { $0.id == id }
            let edit = NSMenuItem(title: current?.note.isEmpty == false ? "Edit Note…" : "Add Note…", action: #selector(editHighlightFromMenu(_:)), keyEquivalent: "")
            edit.representedObject = id
            items.append(edit)
            let colors = NSMenuItem(title: "Color", action: nil, keyEquivalent: "")
            colors.submenu = colorMenu(action: #selector(recolorFromMenu(_:)), current: current?.color, id: id)
            items.append(colors)
            let remove = NSMenuItem(title: "Remove Highlight", action: #selector(removeHighlightFromMenu(_:)), keyEquivalent: "")
            remove.representedObject = id
            items.append(remove)
        }
        if !items.isEmpty {
            items.append(.separator())
            for (offset, item) in items.enumerated() {
                item.target = item.action == nil ? nil : self
                menu.insertItem(item, at: offset)
            }
        }
        return menu
    }

    private func colorMenu(action: Selector, current: String?, id: String?) -> NSMenu {
        let menu = NSMenu()
        for color in Highlight.colors {
            let item = NSMenuItem(title: color.capitalized, action: action, keyEquivalent: "")
            item.target = self
            item.representedObject = id.map { [$0, color] } ?? [color]
            item.image = Self.swatch(color)
            item.state = color == current ? .on : .off
            menu.addItem(item)
        }
        return menu
    }

    static func swatch(_ color: String) -> NSImage {
        let marker = Palette.marker(color)
        return NSImage(size: NSSize(width: 12, height: 12), flipped: false) { rect in
            let path = NSBezierPath(ovalIn: rect.insetBy(dx: 0.5, dy: 0.5))
            marker.fill.setFill()
            path.fill()
            marker.edge.setStroke()
            path.stroke()
            return true
        }
    }

    // MARK: Highlight actions

    func quoteForSelection() -> AnchorText.Quote? {
        let range = selectedRange()
        guard range.length > 0 else { return nil }
        return anchor?.quote(forRendered: range)
    }

    /// Item > Highlight Selection (⇧⌘H) reaches this through the responder chain.
    @objc func highlightSelection(_ sender: Any?) {
        createHighlight(color: "amber", withNote: false)
    }

    @objc private func highlightSelectionInColor(_ sender: NSMenuItem) {
        createHighlight(color: (sender.representedObject as? [String])?.last ?? "amber", withNote: false)
    }

    @objc private func highlightWithNote(_ sender: Any?) {
        createHighlight(color: "amber", withNote: true)
    }

    private func createHighlight(color: String, withNote: Bool) {
        guard let quote = quoteForSelection() else {
            NSSound.beep()
            return
        }
        callbacks.createHighlight(quote, color, withNote)
        setSelectedRange(NSRange(location: selectedRange().upperBound, length: 0))
    }

    @objc private func editHighlightFromMenu(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String, let range = highlightRanges[id], let rect = rect(for: range) else { return }
        callbacks.editHighlight(id, rect)
    }

    @objc private func recolorFromMenu(_ sender: NSMenuItem) {
        guard let pair = sender.representedObject as? [String], pair.count == 2 else { return }
        callbacks.recolorHighlight(pair[0], pair[1])
    }

    @objc private func removeHighlightFromMenu(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        callbacks.deleteHighlight(id)
    }

    override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        if item.action == #selector(highlightSelection(_:)) { return quoteForSelection() != nil }
        return super.validateUserInterfaceItem(item)
    }

    // MARK: Highlights in the text

    /// Paints highlights into the text storage: a soft fill and an
    /// underline in the color's edge, like the web reader's marks.
    func applyHighlights(_ highlights: [Highlight], ranges: [String: NSRange]) {
        guard let storage = textStorage else { return }
        storage.beginEditing()
        let whole = NSRange(location: 0, length: storage.length)
        storage.removeAttribute(.elephantHighlight, range: whole)
        // Only remove the highlight look, not inline code backgrounds.
        for range in self.highlightRanges.values where NSMaxRange(range) <= storage.length {
            storage.removeAttribute(.backgroundColor, range: range)
            storage.removeAttribute(.underlineStyle, range: range)
            storage.removeAttribute(.underlineColor, range: range)
            restoreInlineCodeBackgrounds(in: range, storage: storage)
        }
        for highlight in highlights {
            guard let range = ranges[highlight.id], NSMaxRange(range) <= storage.length else { continue }
            let marker = Palette.marker(highlight.color)
            storage.addAttributes([
                .backgroundColor: palette.highlightFill(highlight.color),
                .underlineStyle: NSUnderlineStyle.thick.rawValue,
                .underlineColor: marker.edge,
                .elephantHighlight: highlight.id,
            ], range: range)
        }
        storage.endEditing()
        self.highlights = highlights
        self.highlightRanges = ranges
    }

    private func restoreInlineCodeBackgrounds(in range: NSRange, storage: NSTextStorage) {
        storage.enumerateAttribute(.font, in: range) { value, sub, _ in
            if let font = value as? NSFont, font.isFixedPitch || font.familyName == Typography.monoFamily {
                storage.addAttribute(.backgroundColor, value: palette.surface, range: sub)
            }
        }
    }

    // MARK: Margin notes

    /// Notes sit beside their highlight in the right margin when there's
    /// room, nudged down so they never overlap, like the web reader's.
    private func layoutNotes() {
        needsNoteLayout = false
        let width = textContainer?.size.width ?? columnWidth
        let left = columnX + width + 28
        let available = bounds.width - left - 24
        let withNotes = highlights.filter { !$0.note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && highlightRanges[$0.id] != nil }
        let show = available >= 180
        let wanted = Set(show ? withNotes.map(\.id) : [])
        for (id, view) in noteViews where !wanted.contains(id) {
            view.removeFromSuperview()
            noteViews[id] = nil
        }
        guard show else { return }
        let noteWidth = min(260, available)
        var placed: [(top: CGFloat, view: MarginNoteView)] = []
        for highlight in withNotes {
            guard let range = highlightRanges[highlight.id], let line = rect(for: range) else { continue }
            let view = noteViews[highlight.id] ?? {
                let view = MarginNoteView { [weak self] in
                    guard let self, let range = self.highlightRanges[highlight.id], let rect = self.rect(for: range) else { return }
                    self.callbacks.editHighlight(highlight.id, rect)
                }
                addSubview(view)
                noteViews[highlight.id] = view
                return view
            }()
            view.update(note: highlight.note, color: highlight.color, palette: palette, width: noteWidth)
            placed.append((line.minY, view))
        }
        placed.sort { $0.top < $1.top }
        var lastBottom = -CGFloat.infinity
        for entry in placed {
            let top = max(entry.top, lastBottom + 10)
            entry.view.setFrameOrigin(NSPoint(x: left, y: top))
            lastBottom = top + entry.view.frame.height
        }
    }
}

/// A highlight's note in the margin: the color's edge, then the text.
final class MarginNoteView: NSView {
    private let label = NSTextField(wrappingLabelWithString: "")
    private let bar = NSView()
    private let onClick: () -> Void

    init(onClick: @escaping () -> Void) {
        self.onClick = onClick
        super.init(frame: .zero)
        bar.wantsLayer = true
        addSubview(bar)
        addSubview(label)
        label.isSelectable = false
        label.font = .systemFont(ofSize: 12)
        label.maximumNumberOfLines = 8
        label.lineBreakMode = .byTruncatingTail
        setAccessibilityRole(.button)
        toolTip = "Edit note"
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }

    func update(note: String, color: String, palette: Palette, width: CGFloat) {
        label.stringValue = note
        label.textColor = palette.secondary
        bar.layer?.backgroundColor = Palette.marker(color).edge.cgColor
        label.preferredMaxLayoutWidth = width - 10
        let size = label.sizeThatFits(NSSize(width: width - 10, height: 400))
        frame.size = NSSize(width: width, height: ceil(size.height))
        bar.frame = NSRect(x: 0, y: 1, width: 2, height: ceil(size.height) - 2)
        label.frame = NSRect(x: 10, y: 0, width: width - 10, height: ceil(size.height))
        setAccessibilityLabel("Note: \(note)")
    }

    func apply(_ palette: Palette) { label.textColor = palette.secondary }

    override func mouseDown(with event: NSEvent) { onClick() }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }
}
