import ElephantKit
import ElephantUI
import SwiftUI

/// The sources the feed is built from: pause, sync, delete or add one.
/// The web's Sources page, minus import and export.
struct SourcesView: View {
    @Environment(Library.self) private var library
    @Environment(Router.self) private var router
    @Environment(\.palette) private var palette
    @State private var adding = false
    @State private var busy: String?
    @State private var deleting: Source?

    private var folder: String { router.place.sourceFormat ?? Self.all }
    private var query: String { router.place.sourceQuery }

    private var visible: [Source] {
        let needle = query.trimmingCharacters(in: .whitespaces).lowercased()
        return library.sources
            .filter { folder == Self.all || Self.format($0) == folder }
            .filter { needle.isEmpty || [$0.name, $0.feedUrl ?? "", $0.folder].joined(separator: " ").lowercased().contains(needle) }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    private static let all = "All"

    /// src/lib/folders.ts FORMAT_LABELS, in the web's order.
    private static let formatLabels: KeyValuePairs<String, String> = ["papers": "Papers", "rss": "RSS", "newsletter": "Newsletters", "hn": "HN", "podcast": "Podcasts", "youtube": "Video", "snapshot": "Briefings", "manual": "Saved"]

    private static func format(_ source: Source) -> String {
        formatLabels.first { $0.key == source.sourceType }?.value ?? source.sourceType
    }

    /// The formats that have sources.
    private var formats: [String] {
        let present = Set(library.sources.map(Self.format))
        return [Self.all] + Self.formatLabels.map(\.value).filter(present.contains)
    }

    var body: some View {
        @Bindable var router = router
        List {
            // A row rather than a pinned inset: on iPad (iOS 26) the search
            // field's bar covers an inset completely.
            if query.isEmpty {
                FilterChips(options: formats.map { ($0, $0) }, selection: Binding(get: { folder }, set: { router.place.sourceFormat = $0 }))
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(palette.bg)
                    .listRowSeparator(.hidden, edges: .top)
            }
            ForEach(visible) { source in
                row(source)
                    .scrollMark(source.id)
                    .swipeActions(edge: .leading) {
                        Button { Task { await sync(source) } } label: { Label("Sync", systemImage: "arrow.triangle.2.circlepath") }
                            .tint(palette.accent)
                    }
                    .swipeActions(edge: .trailing) {
                        Button(role: .destructive) { deleting = source } label: { Label("Delete", systemImage: "trash") }
                        Button { Task { await toggle(source) } } label: {
                            Label(source.enabled ? "Pause" : "Resume", systemImage: source.enabled ? "pause" : "play")
                        }
                        .tint(palette.secondary)
                    }
                    .contextMenu {
                        Button { Task { await sync(source) } } label: { Label("Sync", systemImage: "arrow.triangle.2.circlepath") }
                        Button { Task { await toggle(source) } } label: {
                            Label(source.enabled ? "Pause" : "Resume", systemImage: source.enabled ? "pause" : "play")
                        }
                        Button(role: .destructive) { deleting = source } label: { Label("Delete", systemImage: "trash") }
                    }
            }
            .listRowBackground(palette.bg)
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(palette.bg)
        .keepsPlace(in: query.isEmpty ? "sources|\(folder)" : nil, ids: visible.map(\.id), keeper: router)
        .searchable(text: $router.place.sourceQuery)
        .navigationTitle("Sources")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { adding = true } label: { Image(systemName: "plus") }
                    .accessibilityLabel("Add Source")
            }
        }
        .refreshable { await library.refreshPreferences() }
        .task { if library.sources.isEmpty { await library.refreshPreferences() } }
        .sheet(isPresented: $adding) { AddSourceSheet() }
        .confirmationDialog("Delete \(deleting?.name ?? "")?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                if let source = deleting { Task { await delete(source) } }
            }
        }
    }

    private func row(_ source: Source) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(source.name)
                .font(.body)
                .foregroundStyle(source.enabled ? palette.fg : palette.muted)
            // Only what's worth knowing: a failure, or that it's paused.
            if let error = source.lastError?.trimmingCharacters(in: .whitespaces), !error.isEmpty {
                Text(error).font(Typography.mono(11)).foregroundStyle(palette.danger).lineLimit(2)
            } else if !source.enabled {
                Text("Paused").font(Typography.mono(11)).foregroundStyle(palette.muted)
            }
        }
        .padding(.vertical, 4)
        .opacity(busy == source.id ? 0.5 : 1)
    }

    private func sync(_ source: Source) async {
        guard let client = library.client else { return }
        busy = source.id
        defer { busy = nil }
        do {
            _ = try await client.syncSource(source.id)
            await library.refreshPreferences()
        } catch { library.report(error) }
    }

    private func toggle(_ source: Source) async {
        guard let client = library.client else { return }
        do {
            let updated = try await client.patchSource(source.id, ["enabled": .bool(!source.enabled)])
            if let index = library.sources.firstIndex(where: { $0.id == source.id }) { library.sources[index] = updated }
        } catch { library.report(error) }
    }

    private func delete(_ source: Source) async {
        guard let client = library.client else { return }
        deleting = nil
        do {
            try await client.deleteSource(source.id)
            library.sources.removeAll { $0.id == source.id }
        } catch { library.report(error) }
    }
}

/// Name, feed URL and kind; it syncs straight away.
private struct AddSourceSheet: View {
    @Environment(Library.self) private var library
    @Environment(\.palette) private var palette
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var url = ""
    @State private var kind = Kind.rss
    @State private var working = false

    /// The web's addTypes (src/views/SourcesView.vue) that take a feed URL.
    enum Kind: String, CaseIterable, Identifiable {
        case rss = "RSS", newsletters = "Newsletters", papers = "Papers", podcasts = "Podcasts", hn = "HN"
        var id: String { rawValue }
        var sourceType: String {
            switch self {
            case .rss: "rss"
            case .newsletters: "newsletter"
            case .papers: "papers"
            case .podcasts: "podcast"
            case .hn: "hn"
            }
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                TextField("Name", text: $name)
                TextField("Feed URL", text: $url)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Picker("Kind", selection: $kind) {
                    ForEach(Kind.allCases) { Text($0.rawValue).tag($0) }
                }
            }
            .scrollContentBackground(.hidden)
            .background(palette.bg)
            .navigationTitle("New Source")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add") { Task { await add() } }
                        .disabled(working || name.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
        .presentationDetents([.medium])
        .presentationBackground(palette.bg)
    }

    private func add() async {
        guard let client = library.client else { return }
        working = true
        defer { working = false }
        let feed = url.trimmingCharacters(in: .whitespaces)
        do {
            var body: [String: JSONValue] = [
                "name": .string(name.trimmingCharacters(in: .whitespaces)), "sourceType": .string(kind.sourceType),
                "folder": .string(kind.rawValue), "defaultOpenMode": .string("reader"), "defaultQueue": .string("feed"),
            ]
            if !feed.isEmpty { body["feedUrl"] = .string(feed) }
            let created = try await client.createSource(body)
            library.sources.append(created)
            dismiss()
            // Fetch it now rather than at the next scheduled sync.
            _ = try? await client.syncSource(created.id)
            await library.refreshPreferences()
        } catch { library.report(error) }
    }
}
