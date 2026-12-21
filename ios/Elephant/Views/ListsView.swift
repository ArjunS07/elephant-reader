import ElephantKit
import SwiftUI

struct LaterView: View {
    @Environment(Library.self) private var library
    @Environment(Router.self) private var router
    @Environment(\.palette) private var palette
    @State private var rows: [ItemRow] = []
    @State private var loaded = false

    /// Items leave the list as soon as they are read, removed or trashed.
    private var visible: [ItemRow] {
        rows.filter { let state = library.state(for: $0); return state.inLater && !state.isTrashed }
    }

    var body: some View {
        List {
            ForEach(visible) { row in
                ItemListRow(row: row, context: .later)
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
                Text(visible.count == 1 ? "1 saved" : "\(visible.count) saved")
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
        }
        .refreshable { await load() }
        .task { await load() }
        .onChange(of: router.tab) { _, tab in
            if tab == .later { Task { await load() } }
        }
        .animation(.snappy(duration: 0.2), value: visible.map(\.id))
    }

    private func load() async {
        guard let client = library.client else { return }
        if !loaded, let cached = ResponseCache.load([ItemRow].self, key: "later") {
            library.remember(cached)
            rows = cached
            router.setQueue(.later, cached)
            loaded = true
        }
        do {
            let next = try await client.later()
            ResponseCache.save(next, key: "later")
            library.remember(next)
            rows = next
            router.setQueue(.later, next)
            loaded = true
            library.prefetch(next)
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
    @State private var query = ""
    @State private var scope: ReadScope = .read
    @State private var loaded = false
    @State private var groups: [HighlightGroup] = []
    @State private var color: String?

    /// The server's read scopes, plus Highlights, which lists quotes rather
    /// than items.
    enum ReadScope: String, Hashable {
        case read, all, favorites, highlights, trash
        var server: APIClient.ReadScope { APIClient.ReadScope(rawValue: rawValue) ?? .read }
    }

    /// Trash shows trashed items until they are restored; every other scope
    /// drops an item as soon as it is trashed.
    private var visible: [ItemRow] {
        rows.filter { library.state(for: $0).isTrashed == (scope == .trash) }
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
                HighlightSections(groups: $groups)
            } else {
                ForEach(visible) { row in
                    ItemListRow(row: row, context: .read, dimsRead: scope == .all)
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
        .searchScopes($scope, activation: .onSearchPresentation) {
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
            if scope == .highlights {
                groups = try await client.highlights(query: query, color: color)
                router.setQueue(.read, groups.map(\.row))
                loaded = true
                return
            }
            let next = try await client.read(query: query, scope: scope.server)
            library.remember(next)
            rows = next
            router.setQueue(.read, next)
            loaded = true
        } catch {
            loaded = true
            library.report(error)
        }
    }
}
