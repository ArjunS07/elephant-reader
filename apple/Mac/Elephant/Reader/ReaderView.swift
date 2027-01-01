import AppKit
import ElephantKit
import SwiftUI

/// An item in the reader: the article, its toolbar, and the highlights
/// inspector. Used in the main window's detail column and in article
/// windows.
struct ReaderView: View {
    @Environment(Library.self) private var library
    @Environment(\.undoManager) private var undo
    @Environment(\.openURL) private var openURL
    @State private var model: ReaderModel
    /// The list this was opened from, for j/k and Up next. Nil in an
    /// article window.
    private let navigator: Navigator?
    private let row: ItemRow?
    /// A highlight to scroll to: the one selected in the highlights list.
    private let reveal: String?
    @AppStorage("showHighlightsInspector") private var showInspector = false
    @State private var showAppearance = false

    init(row: ItemRow, navigator: Navigator?, reveal: String? = nil) {
        self.row = row
        self.navigator = navigator
        self.reveal = reveal
        _model = State(initialValue: ReaderModel(itemID: row.id, library: Library.shared))
    }

    init(itemID: String) {
        self.row = nil
        self.navigator = nil
        self.reveal = nil
        _model = State(initialValue: ReaderModel(itemID: itemID, library: Library.shared))
    }

    private var current: ItemRow? { model.row ?? row }
    private var state: ItemState? { current.map { library.state(for: $0) } }

    var body: some View {
        let palette = library.palette
        content(palette)
            .background(Color(nsColor: palette.bg))
            .toolbar { toolbar }
            .inspector(isPresented: $showInspector) {
                HighlightsInspector(model: model)
                    .inspectorColumnWidth(min: 220, ideal: 280, max: 400)
            }
            .overlay(alignment: .bottomTrailing) {
                if let minutes = model.minutesLeft {
                    Text("\(minutes) min")
                        .font(Typography.mono(10.5))
                        .foregroundStyle(Color(nsColor: palette.muted).opacity(0.8))
                        .contentTransition(.numericText(countsDown: true))
                        .animation(.snappy, value: minutes)
                        .padding(.trailing, 22)
                        .padding(.bottom, 14)
                        .allowsHitTesting(false)
                }
            }
            .focusedSceneValue(\.readerItem, current)
            .modifier(WindowTitle(title: navigator == nil ? model.detail?.item.title : nil))
            // Again whenever a highlight changes elsewhere (the highlights
            // list, another window), so this one shows it.
            .task(id: library.highlightRevision) { await model.load() }
            .onChange(of: reveal, initial: true) { _, id in
                if let id { model.reveal(id) }
            }
            .onChange(of: navigator?.noteRequest) { _, id in
                guard let id, model.highlights.contains(where: { $0.id == id }) else { return }
                navigator?.noteRequest = nil
                model.noteRequest = id
            }
            .onDisappear { model.saveProgress() }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.willResignActiveNotification)) { _ in
                model.saveProgress()
            }
    }

    @ViewBuilder private func content(_ palette: Palette) -> some View {
        if let detail = model.detail, hasText(detail.item) {
            ArticleView(
                model: model, item: detail.item, source: detail.source, highlights: model.highlights,
                style: ArticleStyle(prefs: library.preferences, palette: palette),
                upNext: navigator?.neighbor(1)?.item.title,
                onStep: { navigator?.step($0) })
        } else if let detail = model.detail {
            LinkCard(row: detail.row)
        } else if let error = model.error {
            RetryView(message: error) { Task { await model.load() } }
        } else if let row {
            // The list already has the title; show it while the text loads.
            LinkCard(row: row, loading: true)
        } else {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func hasText(_ item: Item) -> Bool {
        // A Hacker News link's plain text is its title until its article is fetched.
        if item.kind == "hn" { return item.contentMarkdown?.isEmpty == false }
        return (item.contentMarkdown?.isEmpty == false) || !item.plainText.isEmpty || item.isPaper
    }

    // MARK: Toolbar

    /// Left to right, from inward to outward: the reader's own UI
    /// (highlights panel, appearance), then the item's state (Later,
    /// Favorite, Read), then actions that leave the app (Comments, Original,
    /// Share). Spacers keep the three groups apart.
    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItem {
            Button { showInspector.toggle() } label: {
                Label("Highlights", systemImage: "sidebar.trailing")
            }
            .help("Highlights (⌥⌘I)")
        }
        ToolbarItem {
            Button { showAppearance.toggle() } label: {
                Label("Appearance", systemImage: "textformat.size")
            }
            .help("Appearance")
            .popover(isPresented: $showAppearance, arrowEdge: .bottom) {
                AppearancePanel().padding(16).frame(width: 320)
            }
        }
        ToolbarSpacer(.fixed)
        if let current, let state, Shelf.can(state, .restore) {
            // A trashed article only restores.
            ToolbarItem {
                Button { library.restore(current, undo: undo) } label: {
                    Label("Restore", systemImage: "arrow.uturn.backward")
                }
                .help("Restore (⌘⌫)")
            }
        } else if let current, let state {
            ToolbarItemGroup {
                Button { library.toggleLater(current, undo: undo) } label: {
                    Label(state.inLater ? "Remove from Later" : "Read Later", systemImage: state.inLater ? "bookmark.fill" : "bookmark")
                }
                .help("Later (⌘L)")
                Button { library.toggleFavorite(current, undo: undo) } label: {
                    Label(state.isFavorite ? "Unfavorite" : "Favorite", systemImage: state.isFavorite ? "star.fill" : "star")
                }
                .help("Favorite (⌘D)")
                Button { library.toggleRead(current, undo: undo) } label: {
                    Label(state.isRead ? "Mark as Unread" : "Mark as Read", systemImage: state.isRead ? "checkmark.circle.fill" : "checkmark.circle")
                }
                .help("Read (⇧⌘U)")
            }
        }
        if let current, current.item.discussionURL != nil || current.item.originalURL != nil {
            ToolbarSpacer(.fixed)
            ToolbarItemGroup {
                if let url = current.item.discussionURL {
                    Button { openURL(url) } label: {
                        Label("Comments", systemImage: "bubble.left")
                    }
                    .help("Comments")
                }
                if let url = current.item.originalURL {
                    Button { openURL(url) } label: {
                        Label("Open Original", systemImage: "safari")
                    }
                    .help("Open Original (⇧⌘O)")
                    ShareLink(item: url, subject: Text(current.item.title)) {
                        Label("Share", systemImage: "square.and.arrow.up")
                    }
                }
            }
        }
    }
}

/// An article window takes the article's title; in the main window the
/// list's title stays.
private struct WindowTitle: ViewModifier {
    let title: String?

    func body(content: Content) -> some View {
        if let title {
            content.navigationTitle(title)
        } else {
            content
        }
    }
}

/// For items that don't open in the reader (podcasts, videos, links with
/// no saved text): what it is, and where to open it.
private struct LinkCard: View {
    let row: ItemRow
    var loading = false
    @Environment(\.openURL) private var openURL
    @Environment(\.palette) private var palette

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text(row.bylineParts.joined(separator: " · "))
                    .font(Typography.mono(11.5))
                    .foregroundStyle(Color(palette, \.secondary))
                Text(row.item.title)
                    .font(Typography.display(28, weight: .bold))
                    .foregroundStyle(Color(palette, \.fg))
                    .textSelection(.enabled)
                if !row.metaParts.isEmpty {
                    Text(row.metaParts.joined(separator: ", "))
                        .font(Typography.mono(11))
                        .foregroundStyle(Color(palette, \.muted))
                }
                if let excerpt = row.item.excerpt, !excerpt.isEmpty {
                    Text(excerpt)
                        .font(.system(size: 15))
                        .lineSpacing(4)
                        .foregroundStyle(Color(palette, \.fg))
                        .textSelection(.enabled)
                }
                if loading {
                    ProgressView().controlSize(.small).padding(.top, 8)
                } else {
                    HStack(spacing: 10) {
                        if row.item.isPodcast, let overcast = row.overcastURL {
                            Button { openURL(overcast) } label: { Label("Open in Overcast", systemImage: "headphones") }
                                .buttonStyle(.glassProminent)
                        }
                        if let url = row.item.originalURL {
                            let open = Button { openURL(url) } label: {
                                Label(row.item.isVideo ? "Watch" : "Open Original", systemImage: row.item.isVideo ? "play.fill" : "safari")
                            }
                            // The two glass styles are distinct types, so they can't share a ternary.
                            if row.item.isPodcast {
                                open.buttonStyle(.glass)
                            } else {
                                open.buttonStyle(.glassProminent)
                            }
                        }
                        if let url = row.item.discussionURL {
                            Button { openURL(url) } label: { Label("Comments", systemImage: "bubble.left") }
                                .buttonStyle(.glass)
                        }
                    }
                    .controlSize(.large)
                    .padding(.top, 6)
                }
            }
            .frame(maxWidth: 640, alignment: .leading)
            .padding(.horizontal, 40)
            .padding(.vertical, 48)
            .frame(maxWidth: .infinity)
        }
    }
}

/// An article in a window of its own.
struct ReaderWindow: View {
    let itemID: String
    @Environment(Library.self) private var library

    var body: some View {
        ReaderView(itemID: itemID)
            .environment(\.palette, library.palette)
            .frame(minWidth: 480, minHeight: 400)
    }
}
