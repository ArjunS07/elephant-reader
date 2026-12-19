import AppKit
import ElephantKit
import SwiftUI

/// Hosts the article's scroll view and text view in SwiftUI. Rebuilds the
/// text only when the article or the reading style changes; highlights are
/// painted into the existing text, so adding one doesn't move anything.
struct ArticleView: NSViewRepresentable {
    let model: ReaderModel
    let item: Item
    let source: Source
    let highlights: [Highlight]
    let style: ArticleStyle
    var upNext: String?
    var onStep: (Int) -> Void = { _ in }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = false
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        scroll.drawsBackground = true
        scroll.verticalScrollElasticity = .allowed
        let textView = ArticleTextView.make()
        textView.frame = NSRect(origin: .zero, size: scroll.contentSize)
        scroll.documentView = textView
        scroll.contentView.postsBoundsChangedNotifications = true
        context.coordinator.attach(textView: textView, scroll: scroll)
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.update(self, scroll: scroll)
    }

    static func dismantleNSView(_ scroll: NSScrollView, coordinator: Coordinator) {
        coordinator.detach()
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate, NSPopoverDelegate {
        private weak var textView: ArticleTextView?
        private weak var scroll: NSScrollView?
        private var parent: ArticleView?
        private var builtKey: BuildKey?
        private var content: ArticleContent?
        private var appliedHighlights: [Highlight] = []
        private var restored = false
        private var revealSerial = 0
        private var observer: NSObjectProtocol?
        private var popover: NSPopover?

        private struct BuildKey: Equatable {
            var item: Item
            var style: ArticleStyle
            var upNext: String?
        }

        func attach(textView: ArticleTextView, scroll: NSScrollView) {
            self.textView = textView
            self.scroll = scroll
            textView.delegate = self
            observer = NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification, object: scroll.contentView, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.didScroll() }
            }
        }

        func detach() {
            if let observer { NotificationCenter.default.removeObserver(observer) }
            popover?.close()
            parent?.model.saveProgress()
        }

        func update(_ view: ArticleView, scroll: NSScrollView) {
            parent = view
            guard let textView else { return }
            let palette = view.style.palette
            if textView.palette != palette || scroll.backgroundColor != palette.bg {
                scroll.backgroundColor = palette.bg
                textView.apply(palette)
            }
            textView.columnWidth = CGFloat(view.style.prefs.columnPoints)
            textView.callbacks = callbacks(for: view)

            let key = BuildKey(item: view.item, style: view.style, upNext: view.upNext)
            if key != builtKey {
                rebuild(view, key: key, textView: textView)
            }
            if view.highlights != appliedHighlights {
                paintHighlights(view.highlights, textView: textView)
            }
            if let request = view.model.revealRequest, request.serial != revealSerial {
                revealSerial = request.serial
                if let range = textView.highlightRanges[request.id] { textView.reveal(range) }
            }
            if let id = view.model.noteRequest {
                DispatchQueue.main.async { [weak self] in
                    view.model.noteRequest = nil
                    guard let self, let textView = self.textView, let range = textView.highlightRanges[id], let rect = textView.rect(for: range) else { return }
                    self.edit(id, at: rect)
                }
            }
        }

        private func callbacks(for view: ArticleView) -> ArticleTextView.Callbacks {
            let model = view.model
            var callbacks = ArticleTextView.Callbacks()
            callbacks.createHighlight = { quote, color, note in model.createHighlight(quote, color: color, openNote: note) }
            callbacks.editHighlight = { [weak self] id, rect in self?.edit(id, at: rect) }
            callbacks.recolorHighlight = { id, color in model.recolor(id, color) }
            callbacks.deleteHighlight = { [weak self] id in model.delete(id, undo: self?.textView?.window?.undoManager) }
            callbacks.step = view.onStep
            return callbacks
        }

        // MARK: Building

        private func rebuild(_ view: ArticleView, key: BuildKey, textView: ArticleTextView) {
            // Keep the paragraph you're reading at the top when only the
            // style changed (bigger text, another font).
            let sameItem = builtKey?.item.id == key.item.id
            let anchorIndex = sameItem ? topCharacterIndex() : nil
            let builder = ArticleBuilder(item: view.item, source: view.source, style: view.style, upNext: view.upNext)
            let built = builder.build()
            content = built
            builtKey = key
            textView.setContent(built)
            appliedHighlights = []
            paintHighlights(view.highlights, textView: textView)
            textView.layoutSubtreeIfNeeded()
            if let anchorIndex, let rect = textView.rect(for: NSRange(location: min(anchorIndex, max(0, built.text.length - 1)), length: 1)) {
                scrollInstantly(to: rect.minY - ArticleTextView.topInset)
            } else if !restored {
                restored = true
                restoreProgress(view.model.savedProgress)
            }
        }

        private func paintHighlights(_ highlights: [Highlight], textView: ArticleTextView) {
            guard let content else { return }
            var ranges: [String: NSRange] = [:]
            var missing: Set<String> = []
            for highlight in highlights {
                if let range = content.anchor.locate(quote: highlight.quote, prefix: highlight.prefix, suffix: highlight.suffix) {
                    ranges[highlight.id] = range
                } else {
                    missing.insert(highlight.id)
                }
            }
            textView.applyHighlights(highlights, ranges: ranges)
            appliedHighlights = highlights
            if let model = parent?.model, model.unplaced != missing {
                DispatchQueue.main.async { model.unplaced = missing }
            }
        }

        // MARK: Scrolling

        private func topCharacterIndex() -> Int? {
            guard let textView, let scroll else { return nil }
            let top = scroll.contentView.bounds.minY + ArticleTextView.topInset
            guard top > ArticleTextView.topInset + 4 else { return nil }
            let x = textView.textContainerOrigin.x + 4
            return textView.characterIndexForInsertion(at: NSPoint(x: x, y: top))
        }

        private func restoreProgress(_ progress: Double) {
            guard progress > 0.01, progress < 0.99, let textView, let scroll else { return }
            let maxY = max(0, textView.frame.height - scroll.contentView.bounds.height)
            scrollInstantly(to: maxY * progress)
        }

        private func scrollInstantly(to y: CGFloat) {
            guard let textView, let scroll else { return }
            let maxY = max(0, textView.frame.height - scroll.contentView.bounds.height)
            scroll.contentView.setBoundsOrigin(NSPoint(x: 0, y: min(maxY, max(0, y))))
            scroll.reflectScrolledClipView(scroll.contentView)
        }

        private func didScroll() {
            guard let textView, let scroll, let model = parent?.model, builtKey != nil else { return }
            let maxY = textView.frame.height - scroll.contentView.bounds.height
            let progress = maxY <= 1 ? 1 : min(1, max(0, scroll.contentView.bounds.minY / maxY))
            model.didScroll(to: progress)
        }

        // MARK: Links

        func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
            guard let url = (link as? URL) ?? (link as? String).flatMap(URL.init(string:)) else { return false }
            switch url.scheme {
            case "elephant-fragment":
                let id = String(url.absoluteString.dropFirst("elephant-fragment:".count))
                if let target = self.textView?.targets[id] {
                    self.textView?.reveal(NSRange(location: target, length: 1))
                }
                return true
            case "elephant-next":
                parent?.onStep(1)
                return true
            default:
                NSWorkspace.shared.open(url)
                return true
            }
        }

        // MARK: Highlight editor

        private func edit(_ id: String, at rect: NSRect) {
            guard let textView, let model = parent?.model, let highlight = model.highlights.first(where: { $0.id == id }) else { return }
            popover?.close()
            let popover = NSPopover()
            popover.behavior = .transient
            popover.animates = true
            popover.delegate = self
            let editor = HighlightEditor(highlight: highlight, palette: parent?.style.palette ?? .warm) { updated in
                model.update(updated)
            } onDelete: { [weak textView, weak popover] in
                model.delete(id, undo: textView?.window?.undoManager)
                popover?.close()
            } onDone: { [weak popover] in
                popover?.close()
            }
            popover.contentViewController = NSHostingController(rootView: editor)
            popover.show(relativeTo: rect, of: textView, preferredEdge: .maxY)
            self.popover = popover
        }

        func popoverDidClose(_ notification: Notification) {
            popover = nil
        }
    }
}
