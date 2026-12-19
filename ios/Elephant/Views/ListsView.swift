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
                Text("Nothing saved for later. Use Share → elephant in Safari to add pages.")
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
    @State private var scope: APIClient.ReadScope = .read
    @State private var loaded = false

    /// Trash shows trashed items until they are restored; every other scope
    /// drops an item as soon as it is trashed.
    private var visible: [ItemRow] {
        rows.filter { library.state(for: $0).isTrashed == (scope == .trash) }
    }

    private static let chips: [(String, APIClient.ReadScope)] = [("All Read", .read), ("Favorites", .favorites), ("Trash", .trash)]

    var body: some View {
        List {
            ForEach(visible) { row in
                ItemListRow(row: row, context: .read)
            }
            if loaded && visible.isEmpty {
                Text(query.isEmpty ? (scope == .trash ? "Trash is empty." : "Nothing here yet.") : "No matches.")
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
        .scrollsToTop(on: .read, firstID: visible.first?.id)
        .animation(.snappy(duration: 0.2), value: visible.map(\.id))
        .navigationTitle("Read")
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .top, spacing: 0) {
            if query.isEmpty {
                // The feed's chips rather than a system segmented control,
                // so filters look the same everywhere.
                VStack(spacing: 0) {
                    FolderFilter(folders: Self.chips.map { $0.0 }, selection: Binding(
                        get: { Self.chips.first { $0.1 == scope }?.0 ?? "All Read" },
                        set: { name in scope = Self.chips.first { $0.0 == name }?.1 ?? .read }))
                    Rectangle().fill(palette.border).frame(height: 0.5)
                }
            }
        }
        .searchable(text: $query, prompt: scope == .favorites ? "Search favorites" : scope == .trash ? "Search trash" : "Search")
        .searchScopes($scope, activation: .onSearchPresentation) {
            Text("Read").tag(APIClient.ReadScope.read)
            Text("Everything").tag(APIClient.ReadScope.all)
            Text("Favorites").tag(APIClient.ReadScope.favorites)
            Text("Trash").tag(APIClient.ReadScope.trash)
        }
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button { router.showSettings = true } label: { Image(systemName: "gearshape") }
                    .accessibilityLabel("Settings")
                    .keyboardShortcut(",", modifiers: .command)
            }
        }
        .refreshable { await load() }
        .task(id: "\(scope.rawValue)|\(query)") {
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
            let next = try await client.read(query: query, scope: scope)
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
