import ElephantKit
import SwiftUI
import UIKit

/// An item in the reader, with the web app's reader actions in the top bar:
/// Later, appearance and a menu on iPhone, plus favorite and the original
/// page on iPad.
struct ReaderScreen: View {
    let route: ReaderRoute
    @Environment(Library.self) private var library
    @Environment(Router.self) private var router
    @Environment(\.palette) private var palette
    @Environment(\.scenePhase) private var scenePhase
    /// The system text size. The article scales with it, like the lists.
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    @State private var detail: ItemDetail?
    @State private var highlights: [Highlight] = []
    /// Addresses of the images this device has.
    @State private var images: [String] = []
    @State private var error: String?
    /// Scroll position from the page, several times a second. Kept out of
    /// SwiftUI state so scrolling doesn't re-render the screen.
    @State private var scroll = ScrollTracker()
    @State private var editing: Highlight?
    @State private var barsHidden = false
    /// Minutes of reading left, shown in the bar like Instapaper's. Only
    /// changes once a minute's worth of scrolling, so it doesn't re-render
    /// the screen while you scroll.
    @State private var minutesLeft: Int?

    private var state: ItemState? {
        detail.map { library.state(id: $0.item.id, fallback: $0.state) }
    }

    var body: some View {
        ZStack {
            palette.bg.ignoresSafeArea()
            if let detail, let state {
                // Full screen, so hiding the bar changes the scroll view's
                // insets instead of resizing the page (which reflowed it).
                ReaderWebView(payload: payload(detail, state), background: palette.bg, onEvent: handle)
                    .ignoresSafeArea()
                    // With the bar hidden, keep text out from under the status
                    // bar and Dynamic Island: a solid strip that fades out.
                    .overlay(alignment: .top) {
                        if barsHidden { statusBarScrim.transition(.opacity) }
                    }
            } else if let error {
                VStack(spacing: 12) {
                    Text(error).foregroundStyle(palette.secondary)
                    Button("Try Again") { Task { await load() } }
                }
            } else {
                ProgressView()
            }
        }
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { topBar }
        .toolbar(barsHidden ? .hidden : .visible, for: .navigationBar)
        .animation(.easeInOut(duration: 0.2), value: barsHidden)
        // The web view doesn't report its scroll position to the bars, so
        // they never fill in on their own; keep them solid.
        .toolbarBackground(palette.bg, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .task { await load() }
        .onDisappear(perform: saveProgress)
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { saveProgress() }
        }
        .sheet(item: $editing) { highlight in
            HighlightEditor(highlight: highlight, onSave: saveHighlight, onDelete: deleteHighlight)
                .presentationDetents([.medium])
        }
    }

    private var statusBarScrim: some View {
        GeometryReader { proxy in
            VStack(spacing: 0) {
                palette.bg.frame(height: proxy.safeAreaInsets.top)
                LinearGradient(colors: [palette.bg, palette.bg.opacity(0)], startPoint: .top, endPoint: .bottom)
                    .frame(height: 14)
            }
            .ignoresSafeArea(edges: .top)
        }
        .allowsHitTesting(false)
    }

    private func payload(_ detail: ItemDetail, _ state: ItemState) -> ReaderPayload {
        let prefs = library.preferences
        return ReaderPayload(
            item: detail.item, source: detail.source, state: state, highlights: highlights, images: images,
            // The resolved palette, so "auto" arrives as warm or dark.
            theme: library.palette.name, font: prefs.fontFamily,
            fontSize: Self.scaled(prefs.fontSize, for: dynamicTypeSize), lineHeight: prefs.lineHeight,
            letterSpacing: prefs.letterSpacing ?? 0, reveal: route.reveal)
    }

    /// The chosen size at the default text size, scaled like body text for
    /// larger or smaller Dynamic Type settings, accessibility sizes included.
    static func scaled(_ size: Double, for dynamicType: DynamicTypeSize) -> Double {
        let traits = UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(dynamicType))
        return Double(UIFontMetrics(forTextStyle: .body).scaledValue(for: CGFloat(size), compatibleWith: traits))
    }

    /// The article's page on the web. Newsletters without a web copy have a
    /// placeholder address, which has nothing to open.
    private func originalURL(_ item: Item) -> URL? {
        guard let url = URL(string: item.actionUrl), url.scheme == "http" || url.scheme == "https",
              url.host() != "newsletter.local" else { return nil }
        return url
    }

    /// Everything sits in the top bar, which slides away while you read
    /// down and comes back when you scroll up, like Safari.
    @ToolbarContentBuilder private var topBar: some ToolbarContent {
        ToolbarItem(placement: .principal) {
            if let minutesLeft {
                Text("\(minutesLeft) min left")
                    .font(Typography.mono(11))
                    .foregroundStyle(palette.muted)
                    .contentTransition(.numericText(countsDown: true))
                    .animation(.snappy, value: minutesLeft)
            }
        }
        // The app's own controls, then the article's buttons in the order
        // every screen uses ("Order" in docs/library-model.md).
        ToolbarItemGroup(placement: .topBarTrailing) {
            if let detail, let state {
                let id = detail.item.id
                let original = originalURL(detail.item)
                let comments = detail.item.discussionURL
                AppearanceButton()
                if router.split {
                    // iPad: give the article the whole window, or put the
                    // list back beside it.
                    Button {
                        withAnimation(.snappy(duration: 0.3)) { router.readerFullScreen.toggle() }
                    } label: {
                        Image(systemName: router.readerFullScreen
                              ? "arrow.down.right.and.arrow.up.left"
                              : "arrow.up.left.and.arrow.down.right")
                    }
                    .accessibilityLabel(router.readerFullScreen ? "Exit Full Screen" : "Full Screen")
                    .keyboardShortcut("f", modifiers: [.command, .control])
                }
                if Shelf.can(state, .restore) {
                    // A trashed article only restores.
                    Button { library.restore(id, from: detail.state) } label: { Image(systemName: "arrow.uturn.backward") }
                        .accessibilityLabel("Restore")
                } else {
                    Button {
                        if state.inLater { library.removeLater(id, from: detail.state) } else { library.saveLater(id, from: detail.state) }
                    } label: {
                        Image(systemName: state.inLater ? "bookmark.fill" : "bookmark")
                    }
                    .accessibilityLabel(state.inLater ? "Remove from Later" : "Read Later")
                    if router.split {
                        Button { library.toggleFavorite(id, from: detail.state) } label: {
                            Image(systemName: state.isFavorite ? "star.fill" : "star")
                        }
                        .accessibilityLabel(state.isFavorite ? "Unfavorite" : "Favorite")
                    }
                }
                if router.split {
                    if let comments {
                        Button { ExternalOpener.openWeb(comments) } label: { Image(systemName: "bubble.left") }
                            .accessibilityLabel("Comments")
                    }
                    if let original {
                        Button { ExternalOpener.openWeb(original) } label: { Image(systemName: "safari") }
                            .accessibilityLabel("Open Original")
                    }
                }
                Menu {
                    // iPhone: Aa, Later and this menu fit beside the time
                    // left; the menu goes on from Later in the same order,
                    // starting with Download, which goes right after Later.
                    DownloadButton(item: detail.item, state: state)
                    if !router.split, !Shelf.can(state, .restore) {
                        Button { library.toggleFavorite(id, from: detail.state) } label: {
                            Label(state.isFavorite ? "Unfavorite" : "Favorite", systemImage: state.isFavorite ? "star.slash" : "star")
                        }
                    }
                    if let action = Shelf.toggle(state, .read, .unread) {
                        if action == .unread {
                            Button { library.markUnread(id, from: detail.state) } label: { Label("Mark Unread", systemImage: "circle") }
                        } else {
                            Button {
                                library.markRead(id, from: detail.state)
                                router.closeReader()
                            } label: { Label("Mark Read", systemImage: "checkmark.circle") }
                        }
                    }
                    Divider()
                    if !router.split {
                        if let comments {
                            Button { ExternalOpener.openWeb(comments) } label: { Label("Comments", systemImage: "bubble.left") }
                        }
                        if let original {
                            Button { ExternalOpener.openWeb(original) } label: { Label("Open Original", systemImage: "safari") }
                        }
                    }
                    if let original {
                        ShareLink(item: original, subject: Text(detail.item.title)) { Label("Share", systemImage: "square.and.arrow.up") }
                    }
                    Divider()
                    if router.neighbor(-1) != nil || router.neighbor(1) != nil {
                        Button { router.step(1) } label: { Label("Next Article", systemImage: "chevron.down") }
                            .disabled(router.neighbor(1) == nil)
                        Button { router.step(-1) } label: { Label("Previous Article", systemImage: "chevron.up") }
                            .disabled(router.neighbor(-1) == nil)
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
            }
        }
    }

    private func load() async {
        guard let client = library.client else {
            error = "Not signed in"
            return
        }
        // An article downloaded, or opened before, opens at once and
        // offline; the server's copy replaces it when it arrives.
        let key = ResponseCache.detailKey(route.id)
        if detail == nil, let cached = DownloadStore.shared.detail(route.id) ?? ResponseCache.load(ItemDetail.self, key: key) {
            show(cached)
        }
        do {
            let next = try await client.item(route.id)
            // A Hacker News link whose page has no article opens on the web.
            if next.item.kind == "hn", next.item.contentMarkdown?.isEmpty != false, let url = originalURL(next.item) {
                router.closeReader()
                ExternalOpener.openWeb(url)
                return
            }
            ResponseCache.save(next, key: key)
            DownloadStore.shared.update(next)
            // Don't re-render an article you're already reading for a copy
            // that only differs in state the library already tracks.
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
        let progress = library.state(id: next.item.id, fallback: next.state).readProgress
        images = DownloadStore.shared.images(next.item.id)
        scroll.words = next.item.wordCount
        minutesLeft = Formatting.minutesLeft(words: scroll.words, progress: progress)
        highlights = next.highlights
        if detail == nil { scroll.saved = progress }
        detail = next
        error = nil
    }

    private func handle(_ event: ReaderEvent) {
        guard let detail else { return }
        switch event {
        case .progress(let value):
            scroll.progress = value
            let left = Formatting.minutesLeft(words: scroll.words, progress: value)
            if left != minutesLeft { minutesLeft = left }
            if value >= 0.99, barsHidden { barsHidden = false }
            // Save reading position as you go, not only on leaving, so it
            // survives the app being closed mid-article.
            if abs(value - scroll.saved) >= 0.05 {
                scroll.saved = value
                library.saveProgressQuietly(detail.item.id, value)
            }
        case .scrolled(let up):
            // Hide the bar while reading down; any scroll up brings it back.
            if barsHidden == up { barsHidden = !up }
        case .finished:
            // Reaching the end reads the article, like the web reader. Not
            // in Trash: Shelf leaves a trashed item as it is.
            library.markRead(detail.item.id, from: detail.state)
        case .highlight(let quote, let prefix, let suffix):
            let highlight = Highlight(id: UUID().uuidString.lowercased(), itemId: detail.item.id, quote: quote, prefix: prefix, suffix: suffix, note: "", color: "amber")
            highlights.append(highlight)
            Task {
                do { _ = try await library.client?.createHighlight(highlight) } catch {
                    highlights.removeAll { $0.id == highlight.id }
                    library.report(error)
                }
            }
        case .tapHighlight(let id):
            editing = highlights.first { $0.id == id }
        case .tap:
            barsHidden.toggle()
        }
    }

    private func saveProgress() {
        guard let detail, let progress = scroll.progress else { return }
        library.setProgress(detail.item.id, progress, from: detail.state)
    }

    private func saveHighlight(_ highlight: Highlight) {
        guard let index = highlights.firstIndex(where: { $0.id == highlight.id }) else { return }
        let previous = highlights[index]
        highlights[index] = highlight
        Task {
            do { _ = try await library.client?.patchHighlight(highlight.id, note: highlight.note, color: highlight.color) } catch {
                if let at = highlights.firstIndex(where: { $0.id == highlight.id }) { highlights[at] = previous }
                library.report(error)
            }
        }
    }

    private func deleteHighlight(_ highlight: Highlight) {
        highlights.removeAll { $0.id == highlight.id }
        Task {
            do { try await library.client?.deleteHighlight(highlight.id) } catch {
                highlights.append(highlight)
                library.report(error)
            }
        }
    }
}

/// Edit a highlight's note and color, or remove it.
struct HighlightEditor: View {
    @State var highlight: Highlight
    let onSave: (Highlight) -> Void
    let onDelete: (Highlight) -> Void
    @Environment(\.palette) private var palette
    @Environment(\.dismiss) private var dismiss

    struct Swatch: Identifiable {
        var name: String
        var fill: Color
        var edge: Color
        var id: String { name }
    }

    /// The web app's highlight colors (src/styles.css).
    static let colors: [Swatch] = [
        Swatch(name: "amber", fill: Color(hex: 0xF3D38A), edge: Color(hex: 0xC28A32)),
        Swatch(name: "coral", fill: Color(hex: 0xEFB0A1), edge: Color(hex: 0xBD705F)),
        Swatch(name: "sage", fill: Color(hex: 0xB9D2B3), edge: Color(hex: 0x789B70)),
        Swatch(name: "lavender", fill: Color(hex: 0xC9B9DD), edge: Color(hex: 0x9279AE)),
        Swatch(name: "plum", fill: Color(hex: 0xD8A8BD), edge: Color(hex: 0xA76483)),
    ]

    /// The swatch for a color name; amber for one it doesn't know.
    static func swatch(_ name: String) -> Swatch {
        colors.first { $0.name == name } ?? colors[0]
    }

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 16) {
                Text(highlight.quote)
                    .font(.system(.callout, design: .serif))
                    .foregroundStyle(palette.secondary)
                    .lineLimit(4)
                    .padding(.leading, 10)
                    .overlay(alignment: .leading) {
                        Rectangle().fill(color.edge).frame(width: 2)
                    }
                HStack(spacing: 10) {
                    ForEach(Self.colors) { option in
                        Button { highlight.color = option.name } label: {
                            Circle()
                                .fill(option.fill)
                                .frame(width: 28, height: 28)
                                .overlay(Circle().strokeBorder(option.edge, lineWidth: highlight.color == option.name ? 2 : 0))
                        }
                        .accessibilityLabel(option.name)
                    }
                }
                TextField("Note", text: $highlight.note, axis: .vertical)
                    .lineLimit(3...8)
                    .padding(10)
                    .background(palette.surface, in: RoundedRectangle(cornerRadius: 4))
                Button("Remove Highlight", role: .destructive) {
                    onDelete(highlight)
                    dismiss()
                }
                .font(.footnote)
                Spacer()
            }
            .padding()
            .background(palette.raised)
            .navigationTitle("Highlight")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        onSave(highlight)
                        dismiss()
                    }
                }
            }
        }
    }

    private var color: Swatch {
        Self.colors.first { $0.name == highlight.color } ?? Self.colors[0]
    }
}

/// Theme, font and size, synced with the web app's Aa menu.
struct ReaderAppearanceSheet: View {
    /// false when embedded in Settings, which supplies its own edges.
    var inset = true
    @Environment(Library.self) private var library
    @Environment(\.palette) private var palette

    private let fonts = ["charter", "newsreader", "lora", "bitter", "inter", "atkinson"]

    static func label(_ id: String) -> String { id.prefix(1).uppercased() + id.dropFirst() }

    /// Each chip in its own typeface where iOS has it, else the closest
    /// system design.
    static func sample(_ id: String) -> Font {
        let names = ["charter": "Charter", "newsreader": "Newsreader", "lora": "Lora", "bitter": "Bitter", "inter": "Inter", "atkinson": "Atkinson Hyperlegible"]
        if let family = names[id], !UIFont.fontNames(forFamilyName: family).isEmpty {
            return .custom(family, size: 14, relativeTo: .footnote)
        }
        return .system(.footnote, design: id == "inter" || id == "atkinson" ? .default : .serif)
    }

    var body: some View {
        let prefs = library.preferences
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 10) {
                ForEach(["light", "warm", "dark", "auto"], id: \.self) { name in
                    let option = Palette.named(name, systemDark: library.systemDark)
                    Button { Task { await library.setPreference("theme", .string(name)) } } label: {
                        Text(name.capitalized)
                            .font(.footnote)
                            .foregroundStyle(option.fg)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                            .background(option.bg, in: RoundedRectangle(cornerRadius: 6))
                            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(prefs.theme == name ? option.accent : option.border, lineWidth: prefs.theme == name ? 2 : 1))
                    }
                }
            }
            // Two rows of three, so every font is visible without scrolling.
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 3), spacing: 6) {
                ForEach(fonts, id: \.self) { id in
                    let on = prefs.fontFamily == id
                    Button { Task { await library.setPreference("fontFamily", .string(id)) } } label: {
                        Text(Self.label(id))
                            .font(Self.sample(id))
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                            .foregroundStyle(on ? palette.accent : palette.secondary)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 7)
                            .background(on ? palette.accentSoft : palette.surface, in: RoundedRectangle(cornerRadius: 4))
                            .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(on ? palette.accent : .clear, lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                }
            }
            HStack {
                Image(systemName: "textformat.size.smaller")
                Slider(value: Binding(
                    get: { prefs.fontSize },
                    set: { value in library.preferences.fontSize = value }
                ), in: 15...26, step: 1, onEditingChanged: { editing in
                    if !editing { Task { await library.setPreference("fontSize", .number(library.preferences.fontSize)) } }
                })
                Image(systemName: "textformat.size.larger")
            }
            .foregroundStyle(palette.secondary)
            HStack {
                Image(systemName: "line.3.horizontal")
                Slider(value: Binding(
                    get: { prefs.lineHeight },
                    set: { value in library.preferences.lineHeight = value }
                ), in: 1.5...1.85, step: 0.05, onEditingChanged: { editing in
                    if !editing { Task { await library.setPreference("lineHeight", .number(library.preferences.lineHeight)) } }
                })
                Text(String(format: "%.2f", prefs.lineHeight)).font(Typography.mono(11))
            }
            .foregroundStyle(palette.secondary)
            .accessibilityLabel("Line spacing")
            HStack {
                Image(systemName: "arrow.left.and.right")
                Slider(value: Binding(
                    get: { prefs.letterSpacing ?? 0 },
                    set: { value in library.preferences.letterSpacing = value }
                ), in: -0.02...0.08, step: 0.01, onEditingChanged: { editing in
                    if !editing { Task { await library.setPreference("letterSpacing", .number(library.preferences.letterSpacing ?? 0)) } }
                })
                Text(String(format: "%+.2f", prefs.letterSpacing ?? 0)).font(Typography.mono(11))
            }
            .foregroundStyle(palette.secondary)
            .accessibilityLabel("Letter spacing")
        }
        .padding(.vertical, inset ? 20 : 14)
        .padding(.horizontal, inset ? 20 : 0)
        .frame(maxHeight: inset ? .infinity : nil, alignment: .top)
        .background(inset ? palette.raised : .clear)
    }
}

/// "Aa" in the reader: theme, font and size, like the web app's Aa menu.
struct AppearanceButton: View {
    @State private var showing = false

    var body: some View {
        Button { showing = true } label: {
            Text("Aa").font(Typography.display(17, weight: .regular, relativeTo: .body))
        }
        .accessibilityLabel("Reading appearance")
        // A popover, like the web app's Aa menu. A sheet over the reader
        // also brought the hidden tab bar back when it closed.
        .popover(isPresented: $showing, arrowEdge: .top) {
            ReaderAppearanceSheet()
                .frame(width: 330)
                .presentationCompactAdaptation(.popover)
        }
    }
}

/// A plain reference the reader writes scroll position into.
final class ScrollTracker {
    var progress: Double?
    var saved: Double = 0
    /// The article's word count, counted once rather than on every scroll.
    var words = 0
}
