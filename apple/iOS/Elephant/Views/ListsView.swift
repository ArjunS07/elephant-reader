import ElephantKit
import ElephantUI
import SwiftUI

struct LaterView: View {
    @Environment(Library.self) private var library
    @Environment(Router.self) private var router
    @Environment(Lists.self) private var lists
    @Environment(\.palette) private var palette

    private var later: LaterList { lists.later }
    private var visible: [ItemRow] { later.visible }
    private var downloadedOnly: Bool { router.place.laterDownloadedOnly }

    private var marksDownloads: Bool { !downloadedOnly && library.downloads.marks(visible) }

    var body: some View {
        List {
            let marks = marksDownloads
            ForEach(visible) { row in
                ItemListRow(row: row, context: .later, marksDownload: marks)
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(palette.bg)
        .scrollsToTop(on: .later, firstID: visible.first?.id)
        .keepsPlace(in: later.key, revision: later.revision, ids: visible.map(\.id), keeper: router)
        .navigationTitle("Later")
        .navigationBarTitleDisplayMode(.inline)
        .overlay {
            ListStatusView(later.status, symbol: downloadedOnly ? "arrow.down.circle" : "bookmark", color: palette.secondary) { Task { await later.load() } }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            if !visible.isEmpty {
                Text("\(visible.count)")
                    .font(Typography.mono())
                    .foregroundStyle(palette.muted)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 20)
                    .padding(.bottom, 6)
                    .background(palette.bg)
            }
        }
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button { router.showSettings = true } label: { Image(systemName: "gearshape") }
                    .accessibilityLabel("Settings")
                    .keyboardShortcut(",", modifiers: .command)
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button { router.place.laterDownloadedOnly.toggle() } label: {
                    Image(systemName: downloadedOnly ? "arrow.down.circle.fill" : "arrow.down.circle")
                }
                .accessibilityLabel("Downloaded")
                .accessibilityAddTraits(downloadedOnly ? .isSelected : [])
            }
        }
        .refreshable { await later.load(byUser: true) }
        .task { await later.load() }
        // Next Article follows the list as filtered.
        .onChange(of: downloadedOnly) { later.queue() }
        .onChange(of: router.tab) { _, tab in
            if tab == .later { Task { await later.load() } }
        }
        .animation(.snappy(duration: 0.2), value: visible.map(\.id))
    }
}

struct ReadView: View {
    @Environment(Library.self) private var library
    @Environment(Router.self) private var router
    @Environment(Lists.self) private var lists
    @Environment(\.palette) private var palette

    private var read: ReadList { lists.read }

    private static let chips: [(String, ReadList.Scope)] = [("All Read", .read), ("Favorites", .favorites), ("Highlights", .highlights), ("Trash", .trash)]

    /// The colors go beside the scopes where both fit whole, else below them:
    /// squeezed into one line, they hid the scope you're in.
    @ViewBuilder private var filters: some View {
        @Bindable var router = router
        let scopes = FilterChips(options: Self.chips.map { ($0.1.rawValue, $0.0) }, selection: Binding(
            get: { router.place.readScope.rawValue },
            set: { router.place.readScope = ReadList.Scope(rawValue: $0) ?? .read }))
        if router.place.readScope == .highlights {
            let colors = HighlightColorFilter(selection: $router.place.highlightColor)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 0) {
                    scopes
                    colors.padding(.trailing, 8)
                }
                VStack(alignment: .leading, spacing: 0) {
                    scopes
                    // The first dot lines up with the first chip's text.
                    colors.padding(.leading, 14).padding(.bottom, 4)
                }
            }
        } else {
            scopes
        }
    }

    var body: some View {
        @Bindable var router = router
        let scope = router.place.readScope
        let query = router.place.readQuery
        let visible = read.visible
        List {
            // The feed's chips rather than a system segmented control, so
            // filters look the same everywhere. A row rather than a pinned
            // inset: on iPad (iOS 26) the search field's bar covers an inset
            // completely.
            if query.isEmpty {
                filters
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(palette.bg)
                    .listRowSeparator(.hidden, edges: .top)
            }
            if scope == .highlights {
                HighlightSections(groups: read.groups)
            } else {
                ForEach(visible) { row in
                    ItemListRow(row: row, context: read.list)
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(palette.bg)
        .overlay {
            ListStatusView(read.status, symbol: read.symbol, color: palette.secondary) { Task { await read.load() } }
        }
        .scrollsToTop(on: .read, firstID: read.ids.first)
        .keepsPlace(in: read.key, revision: read.revision, ids: read.ids, keeper: router)
        .animation(.snappy(duration: 0.2), value: visible.map(\.id))
        .animation(.snappy(duration: 0.2), value: read.groups.flatMap(\.highlights).map(\.id))
        .navigationTitle("Read")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $router.place.readQuery)
        // The scope bar appears once you type, which is when the chips go
        // away, so one control picks the scope at a time, and Everything
        // only shows when there's something to search for.
        .searchScopes($router.place.readScope, activation: .onTextEntry) {
            Text("Read").tag(ReadList.Scope.read)
            Text("Everything").tag(ReadList.Scope.all)
            Text("Favorites").tag(ReadList.Scope.favorites)
            Text("Highlights").tag(ReadList.Scope.highlights)
            Text("Trash").tag(ReadList.Scope.trash)
        }
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button { router.showSettings = true } label: { Image(systemName: "gearshape") }
                    .accessibilityLabel("Settings")
                    .keyboardShortcut(",", modifiers: .command)
            }
        }
        .refreshable { await read.load(byUser: true) }
        .task(id: read.request) {
            // Debounce typing.
            if !query.isEmpty { try? await Task.sleep(for: .milliseconds(250)) }
            guard !Task.isCancelled else { return }
            await read.load()
        }
        .onChange(of: router.tab) { _, tab in
            if tab == .read { Task { await read.load() } }
        }
    }
}
