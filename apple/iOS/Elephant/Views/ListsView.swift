import ElephantKit
import SwiftUI

struct LaterView: View {
    @Environment(Library.self) private var library
    @Environment(Router.self) private var router
    @Environment(\.palette) private var palette
    @State private var rows: [ItemRow] = []
    /// When the rows were requested. Changes made since show on top.
    @State private var asked = Date.distantPast
    @State private var loaded = false
    @State private var downloadedOnly = false

    /// Items leave and join the list as soon as they change.
    private var visible: [ItemRow] {
        library.changes.rows(rows, in: .later, asked: asked).filter { !downloadedOnly || library.downloads.contains($0.id) }
    }

    private var marksDownloads: Bool { !downloadedOnly && library.downloads.marks(visible) }

    var body: some View {
        List {
            let marks = marksDownloads
            ForEach(visible) { row in
                ItemListRow(row: row, context: .later, marksDownload: marks)
            }
            if loaded && visible.isEmpty {
                Text("Empty")
                    .font(.subheadline)
                    .foregroundStyle(palette.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 48)
                    .listRowBackground(palette.bg)
                    .listRowSeparator(.hidden)
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(palette.bg)
        .scrollsToTop(on: .later, firstID: visible.first?.id)
        .navigationTitle("Later")
        .navigationBarTitleDisplayMode(.inline)
        .overlay {
            if !loaded { ProgressView() }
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
                Button { downloadedOnly.toggle() } label: {
                    Image(systemName: downloadedOnly ? "arrow.down.circle.fill" : "arrow.down.circle")
                }
                .accessibilityLabel("Downloaded")
                .accessibilityAddTraits(downloadedOnly ? .isSelected : [])
            }
        }
        .refreshable { await load() }
        .task { await load() }
        // Next Article follows the list as filtered.
        .onChange(of: downloadedOnly) { router.setQueue(.later, visible) }
        .onChange(of: router.tab) { _, tab in
            if tab == .later { Task { await load() } }
        }
        .animation(.snappy(duration: 0.2), value: visible.map(\.id))
    }

    /// The system can clear the saved list, but not the downloads.
    private var downloadedRows: [ItemRow]? {
        library.downloads.ids.isEmpty ? nil : DownloadStore.shared.rows()
    }

    private func load() async {
        guard let client = library.client else { return }
        if !loaded, let cached = ResponseCache.load([ItemRow].self, key: "later") ?? downloadedRows {
            asked = ResponseCache.asked(key: "later")
            library.remember(cached, asked: asked)
            rows = cached
            router.setQueue(.later, visible)
            loaded = true
        }
        do {
            let asked = Date.now
            let next = try await client.later()
            ResponseCache.save(next, key: "later", asked: asked)
            library.remember(next, asked: asked)
            rows = next
            self.asked = asked
            router.setQueue(.later, visible)
            loaded = true
            library.downloads.sync(next, asked: asked)
        } catch {
            loaded = true
            library.report(error)
        }
    }
}

struct ReadView: View {
    @Environment(Library.self) private var library
    @Environment(Router.self) private var router
    @Environment(\.palette) private var palette
    @State private var rows: [ItemRow] = []
    @State private var asked = Date.distantPast
    @State private var fetchedGroups: [HighlightGroup] = []
    @State private var groupsAsked = Date.distantPast
    @State private var query = ""
    @State private var scope: ReadScope = .read
    @State private var loaded = false
    @State private var color: String?

    /// The server's read scopes, plus Highlights, which lists quotes rather
    /// than items.
    enum ReadScope: String, Hashable {
        case read, all, favorites, highlights, trash
        var server: APIClient.ReadScope { APIClient.ReadScope(rawValue: rawValue) ?? .read }
    }

    /// The list the scope shows. Everything is a search, so it needs a query.
    private var list: Shelf.List {
        switch scope {
        case .read: return .read
        case .all: return query.isEmpty ? .read : .search
        case .favorites: return .favorites
        case .highlights: return .highlights
        case .trash: return .trash
        }
    }

    /// Rows leave and join the list as soon as they change: marked unread in
    /// Read, unfavorited in Favorites, restored from Trash.
    private var visible: [ItemRow] {
        library.changes.rows(rows, in: list, asked: asked, whole: query.isEmpty)
    }

    private var groups: [HighlightGroup] {
        library.changes.groups(fetchedGroups, color: color, asked: groupsAsked, whole: query.isEmpty)
    }

    private var isEmpty: Bool { scope == .highlights ? groups.isEmpty : visible.isEmpty }

    private static let chips: [(String, ReadScope)] = [("All Read", .read), ("Favorites", .favorites), ("Highlights", .highlights), ("Trash", .trash)]

    var body: some View {
        List {
            // The feed's chips rather than a system segmented control, so
            // filters look the same everywhere. A row rather than a pinned
            // inset: on iPad (iOS 26) the search field's bar covers an inset
            // completely.
            if query.isEmpty {
                HStack(spacing: 0) {
                    FilterChips(options: Self.chips.map { ($0.1.rawValue, $0.0) }, selection: Binding(
                        get: { scope.rawValue },
                        set: { scope = ReadScope(rawValue: $0) ?? .read }))
                    if scope == .highlights {
                        HighlightColorFilter(selection: $color)
                            .padding(.trailing, 8)
                    }
                }
                .listRowInsets(EdgeInsets())
                .listRowBackground(palette.bg)
                .listRowSeparator(.hidden, edges: .top)
            }
            if scope == .highlights {
                HighlightSections(groups: groups)
            } else {
                ForEach(visible) { row in
                    ItemListRow(row: row, context: list)
                }
            }
            if loaded && isEmpty {
                Text(query.isEmpty ? "Empty" : "No matches")
                    .font(.subheadline)
                    .foregroundStyle(palette.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 48)
                    .listRowBackground(palette.bg)
                    .listRowSeparator(.hidden)
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(palette.bg)
        .scrollsToTop(on: .read, firstID: scope == .highlights ? groups.first?.highlights.first?.id : visible.first?.id)
        .animation(.snappy(duration: 0.2), value: visible.map(\.id))
        .animation(.snappy(duration: 0.2), value: groups.flatMap(\.highlights).map(\.id))
        .navigationTitle("Read")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query)
        // The scope bar appears once you type, which is when the chips go
        // away, so one control picks the scope at a time, and Everything
        // only shows when there's something to search for.
        .searchScopes($scope, activation: .onTextEntry) {
            Text("Read").tag(ReadScope.read)
            Text("Everything").tag(ReadScope.all)
            Text("Favorites").tag(ReadScope.favorites)
            Text("Highlights").tag(ReadScope.highlights)
            Text("Trash").tag(ReadScope.trash)
        }
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button { router.showSettings = true } label: { Image(systemName: "gearshape") }
                    .accessibilityLabel("Settings")
                    .keyboardShortcut(",", modifiers: .command)
            }
        }
        .refreshable { await load() }
        .task(id: "\(scope.rawValue)|\(color ?? "")|\(query)") {
            // Debounce typing.
            if !query.isEmpty { try? await Task.sleep(for: .milliseconds(250)) }
            guard !Task.isCancelled else { return }
            await load()
        }
        .onChange(of: router.tab) { _, tab in
            if tab == .read { Task { await load() } }
        }
    }

    private func load() async {
        guard let client = library.client else { return }
        do {
            let asked = Date.now
            if scope == .highlights {
                fetchedGroups = try await client.highlights(query: query, color: color)
                library.remember(fetchedGroups.map(\.row), asked: asked)
                groupsAsked = asked
                router.setQueue(.read, groups.map(\.row))
                loaded = true
                return
            }
            let next = try await client.read(query: query, scope: scope.server)
            library.remember(next, asked: asked)
            rows = next
            self.asked = asked
            router.setQueue(.read, next)
            loaded = true
        } catch {
            loaded = true
            library.report(error)
        }
    }
}
