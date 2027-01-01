import AppKit
import ElephantKit
import Observation

/// One open article: its detail, highlights and reading position.
@MainActor
@Observable
final class ReaderModel {
    let itemID: String
    let library: Library
    private(set) var detail: ItemDetail?
    private(set) var highlights: [Highlight] = []
    private(set) var error: String?
    /// Highlight ids the article no longer contains, so the inspector can
    /// say they couldn't be placed.
    var unplaced: Set<String> = []
    /// Minutes left at about 230 words a minute; changes at most once a
    /// minute's worth of scrolling, so scrolling doesn't re-render SwiftUI.
    private(set) var minutesLeft: Int?
    /// Asks the text view to scroll to a highlight (set by the inspector).
    var revealRequest: (id: String, serial: Int)?
    /// A highlight just made with "Add Note", to open its editor.
    var noteRequest: String?

    @ObservationIgnored private(set) var savedProgress: Double = 0
    @ObservationIgnored private var lastSent: Double = 0
    @ObservationIgnored private var revealSerial = 0
    /// Counted once per article, not on every scroll event.
    @ObservationIgnored private var words = 0

    init(itemID: String, library: Library) {
        self.itemID = itemID
        self.library = library
        if let cached = DownloadStore.shared.detail(itemID) ?? ResponseCache.load(ItemDetail.self, key: ResponseCache.detailKey(itemID)) {
            show(cached)
        }
    }

    var row: ItemRow? { detail?.row }
    var state: ItemState? { detail.map { library.state(id: $0.item.id, fallback: $0.state) } }

    // MARK: Loading

    func load() async {
        guard let client = library.client else {
            error = "Sign in to elephant to read this."
            return
        }
        do {
            let next = try await client.item(itemID)
            ResponseCache.save(next, key: ResponseCache.detailKey(itemID))
            DownloadStore.shared.update(next)
            // Don't rebuild an article you're reading for a copy that only
            // differs in state the library already tracks.
            if detail?.item != next.item || detail?.highlights != next.highlights { show(next) }
            library.remember(id: next.item.id, state: next.state)
            error = nil
        } catch is CancellationError {
        } catch {
            // Offline with a saved copy: keep reading it.
            if detail == nil { self.error = error.localizedDescription }
        }
    }

    private func show(_ next: ItemDetail) {
        // A saved copy's state is from when it was saved; the lists know better.
        if library.states[next.item.id] == nil { library.remember(id: next.item.id, state: next.state) }
        highlights = next.highlights
        if detail == nil {
            savedProgress = library.state(id: next.item.id, fallback: next.state).readProgress
            lastSent = savedProgress
        }
        detail = next
        words = next.item.wordCount
        minutesLeft = Formatting.minutesLeft(words: words, progress: savedProgress)
        error = nil
    }

    // MARK: Reading position

    func didScroll(to progress: Double) {
        guard let detail else { return }
        savedProgress = progress
        let left = Formatting.minutesLeft(words: words, progress: progress)
        if left != minutesLeft { minutesLeft = left }
        // Save as you go, not only on leaving, so it survives quitting.
        if abs(progress - lastSent) >= 0.05 {
            lastSent = progress
            library.setProgress(detail.item.id, progress, from: detail.state)
        }
        // Reaching the end reads the article, like the web reader. Not in
        // Trash: Shelf leaves a trashed item as it is.
        if progress >= 0.995, state?.isRead == false, words > 30 {
            library.markRead(detail.row, undo: nil)
        }
    }

    func saveProgress() {
        guard let detail, abs(savedProgress - lastSent) >= 0.004 else { return }
        lastSent = savedProgress
        library.setProgress(detail.item.id, savedProgress, from: detail.state)
    }

    // MARK: Highlights

    @discardableResult
    func createHighlight(_ quote: AnchorText.Quote, color: String, openNote: Bool) -> Highlight? {
        guard let detail else { return nil }
        let highlight = Highlight(itemId: detail.item.id, quote: quote.quote, prefix: quote.prefix, suffix: quote.suffix, color: color)
        highlights.append(highlight)
        if openNote { noteRequest = highlight.id }
        Task {
            do {
                _ = try await library.client?.createHighlight(highlight)
                library.highlightsChanged()
            } catch {
                highlights.removeAll { $0.id == highlight.id }
                library.report(error)
            }
        }
        return highlight
    }

    func update(_ highlight: Highlight) {
        guard let index = highlights.firstIndex(where: { $0.id == highlight.id }) else { return }
        let previous = highlights[index]
        guard previous != highlight else { return }
        highlights[index] = highlight
        Task {
            do {
                _ = try await library.client?.patchHighlight(highlight.id, note: highlight.note, color: highlight.color)
                library.highlightsChanged()
            } catch {
                if let at = highlights.firstIndex(where: { $0.id == highlight.id }) { highlights[at] = previous }
                library.report(error)
            }
        }
    }

    func recolor(_ id: String, _ color: String) {
        guard var highlight = highlights.first(where: { $0.id == id }) else { return }
        highlight.color = color
        update(highlight)
    }

    /// Removes a highlight. Undo puts it back (as a new highlight with the
    /// same passage, note and color).
    func delete(_ id: String, undo: UndoManager?) {
        guard let highlight = highlights.first(where: { $0.id == id }) else { return }
        highlights.removeAll { $0.id == id }
        Task {
            do {
                try await library.client?.deleteHighlight(id)
                library.highlightsChanged()
            } catch {
                highlights.append(highlight)
                library.report(error)
            }
        }
        undo?.registerUndo(withTarget: self) { model in
            model.restore(highlight, undo: undo)
        }
        undo?.setActionName("Remove Highlight")
    }

    private func restore(_ highlight: Highlight, undo: UndoManager?) {
        var copy = highlight
        copy.id = UUID().uuidString.lowercased()
        highlights.append(copy)
        Task {
            do {
                _ = try await library.client?.createHighlight(copy)
                library.highlightsChanged()
            } catch {
                highlights.removeAll { $0.id == copy.id }
                library.report(error)
            }
        }
        undo?.registerUndo(withTarget: self) { model in model.delete(copy.id, undo: undo) }
        undo?.setActionName("Remove Highlight")
    }

    func reveal(_ id: String) {
        revealSerial += 1
        revealRequest = (id, revealSerial)
    }
}
