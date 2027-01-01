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
    /// When the detail was requested.
    private var asked = Date.distantPast
    var highlights: [Highlight] {
        detail.map { library.changes.highlights(itemID, from: $0.highlights, asked: asked) } ?? []
    }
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
        if let cached = ResponseCache.detail(itemID) { show(cached.detail, asked: cached.asked) }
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
            let asked = Date.now
            let next = try await client.item(itemID)
            ResponseCache.save(next, asked: asked)
            // Don't rebuild an article you're reading for a copy that only
            // differs in state the library already tracks.
            if detail?.item != next.item || detail?.highlights != next.highlights {
                show(next, asked: asked)
            } else {
                library.remember([next.row], asked: asked)
            }
            error = nil
        } catch is CancellationError {
        } catch {
            // Offline with a saved copy: keep reading it.
            if detail == nil { self.error = error.localizedDescription }
        }
    }

    private func show(_ next: ItemDetail, asked: Date) {
        library.remember([next.row], asked: asked)
        self.asked = asked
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
            library.changes.setProgress(itemID, progress, from: detail.state, show: false)
        }
        // Reaching the end reads the article, like the web reader. Not in
        // Trash: Shelf leaves a trashed item as it is.
        if progress >= 0.995, state?.isRead == false, words > 30 {
            library.markRead(detail.row, undo: nil)
        }
    }

    func saveProgress() {
        guard let detail else { return }
        lastSent = savedProgress
        library.changes.setProgress(itemID, savedProgress, from: detail.state, show: true)
    }

    // MARK: Highlights

    @discardableResult
    func createHighlight(_ quote: AnchorText.Quote, color: String, openNote: Bool) -> Highlight? {
        guard let detail else { return nil }
        let highlight = Highlight(itemId: detail.item.id, quote: quote.quote, prefix: quote.prefix, suffix: quote.suffix, color: color)
        library.changes.add(highlight)
        if openNote { noteRequest = highlight.id }
        return highlight
    }

    func update(_ highlight: Highlight) {
        guard !highlights.contains(highlight) else { return }
        library.changes.edit(highlight, note: highlight.note, color: highlight.color)
    }

    func recolor(_ id: String, _ color: String) {
        guard let highlight = highlights.first(where: { $0.id == id }), highlight.color != color else { return }
        library.changes.edit(highlight, color: color)
    }

    func delete(_ id: String, undo: UndoManager?) {
        library.remove(highlights.filter { $0.id == id }, undo: undo)
    }

    func reveal(_ id: String) {
        revealSerial += 1
        revealRequest = (id, revealSerial)
    }
}
