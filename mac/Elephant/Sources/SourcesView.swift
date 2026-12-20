import AppKit
import ElephantKit
import SwiftUI
import UniformTypeIdentifiers

/// Every source in a sortable table, with the selected one's settings in
/// the detail column. Import and export OPML from the toolbar.
struct SourcesView: View {
    @Environment(Library.self) private var library
    @Environment(Navigator.self) private var navigator
    @State private var sortOrder = [KeyPathComparator(\Source.name, comparator: .localizedStandard)]
    @State private var filter = ""
    @State private var importing = false
    @State private var exporting: OPMLFile?
    @State private var adding = false
    @State private var confirmDelete: [Source] = []
    @State private var notice: String?

    private var rows: [Source] {
        let query = filter.trimmingCharacters(in: .whitespaces).lowercased()
        let list = query.isEmpty ? library.sources : library.sources.filter {
            $0.name.lowercased().contains(query) || $0.folder.lowercased().contains(query) || ($0.feedUrl ?? "").lowercased().contains(query)
        }
        return list.sorted(using: sortOrder)
    }

    var body: some View {
        @Bindable var navigator = navigator
        Table(rows, selection: $navigator.sourceSelection, sortOrder: $sortOrder) {
            TableColumn("Name", value: \.name, comparator: .localizedStandard) { source in
                HStack(spacing: 6) {
                    Image(systemName: Self.icon(source.sourceType))
                        .foregroundStyle(.secondary)
                        .frame(width: 16)
                    Text(source.name)
                        .foregroundStyle(source.enabled ? .primary : .tertiary)
                    if source.lastError?.isEmpty == false {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                            .help(source.lastError ?? "")
                    }
                }
            }
            TableColumn("Folder", value: \.folder) { Text($0.folder).foregroundStyle(.secondary) }
                .width(min: 60, ideal: 90)
            TableColumn("Fetched", value: \.lastFetchedSort) { source in
                Text(Formatting.relative(source.lastFetchedAt))
                    .font(Typography.mono(11))
                    .foregroundStyle(.secondary)
            }
            .width(min: 60, ideal: 80)
        }
        .contextMenu(forSelectionType: String.self) { ids in
            let selected = library.sources.filter { ids.contains($0.id) }
            if !selected.isEmpty {
                Button("Sync Now") { for source in selected { sync(source) } }
                let enabled = selected.allSatisfy(\.enabled)
                Button(enabled ? "Disable" : "Enable") { for source in selected { setEnabled(source, !enabled) } }
                if selected.count == 1, let url = selected.first?.feedUrl.flatMap(URL.init(string:)) {
                    Button("Copy Feed URL") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(url.absoluteString, forType: .string)
                    }
                }
                Divider()
                Button("Delete…", role: .destructive) { confirmDelete = selected }
            }
        }
        .scrollContentBackground(.hidden)
        .background(Color(nsColor: library.palette.list).ignoresSafeArea())
        .onDeleteCommand {
            confirmDelete = library.sources.filter { navigator.sourceSelection.contains($0.id) }
        }
        .searchable(text: $filter, placement: .toolbar)
        .toolbar {
            ToolbarItemGroup {
                Button { adding = true } label: { Label("Add Feed", systemImage: "plus") }
                    .help("Add feed")
                Menu {
                    Button("Import OPML or Takeout…") { importing = true }
                    Button("Export OPML…") { Task { await export() } }
                } label: {
                    Label("Import and Export", systemImage: "square.and.arrow.down.on.square")
                }
                .help("Import and export")
            }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.xml, .commaSeparatedText, .data]) { result in
            if case .success(let url) = result { Task { await importFile(url) } }
        }
        .fileExporter(isPresented: Binding(get: { exporting != nil }, set: { if !$0 { exporting = nil } }),
                      document: exporting, contentType: .xml, defaultFilename: "elephant-subscriptions.opml") { _ in }
        .sheet(isPresented: $adding) { AddFeedSheet() }
        .confirmationDialog(deleteTitle, isPresented: Binding(get: { !confirmDelete.isEmpty }, set: { if !$0 { confirmDelete = [] } })) {
            Button("Delete", role: .destructive) {
                for source in confirmDelete { delete(source) }
                confirmDelete = []
            }
        }
        .overlay(alignment: .bottom) {
            if let notice {
                Text(notice)
                    .font(.callout)
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    .glassEffect(.regular, in: .capsule)
                    .padding(.bottom, 14)
                    .task(id: notice) {
                        try? await Task.sleep(for: .seconds(4))
                        withAnimation { self.notice = nil }
                    }
            }
        }
        .task { await library.reloadSources() }
    }

    private var deleteTitle: String {
        confirmDelete.count == 1 ? "Delete “\(confirmDelete[0].name)”?" : "Delete \(confirmDelete.count) sources?"
    }

    static func icon(_ type: String) -> String {
        switch type {
        case "rss": return "dot.radiowaves.up.forward"
        case "newsletter": return "envelope"
        case "youtube": return "play.rectangle"
        case "hn": return "flame"
        case "papers": return "doc.richtext"
        case "podcast": return "headphones"
        case "snapshot", "manual": return "bookmark"
        default: return "circle"
        }
    }

    // MARK: Actions

    private func sync(_ source: Source) {
        guard let client = library.client else { return }
        Task {
            do {
                let result = try await client.syncSource(source.id)
                notice = result.itemsAdded == 1 ? "1 new item from \(source.name)" : "\(result.itemsAdded) new items from \(source.name)"
                await library.reloadSources()
                library.setNeedsRefresh()
            } catch { library.report(error) }
        }
    }

    private func setEnabled(_ source: Source, _ enabled: Bool) {
        guard let client = library.client else { return }
        Task {
            do {
                _ = try await client.patchSource(source.id, ["enabled": .bool(enabled)])
                await library.reloadSources()
            } catch { library.report(error) }
        }
    }

    private func delete(_ source: Source) {
        guard let client = library.client else { return }
        Task {
            do {
                try await client.deleteSource(source.id)
                navigator.sourceSelection.remove(source.id)
                await library.reloadSources()
            } catch { library.report(error) }
        }
    }

    private func importFile(_ url: URL) async {
        guard let client = library.client else { return }
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        do {
            let data = try Data(contentsOf: url)
            let result = try await client.importSources(data)
            notice = "Added \(result.added) of \(result.total); \(result.skipped) already here"
            await library.reloadSources()
            library.setNeedsRefresh()
        } catch { library.report(error) }
    }

    private func export() async {
        guard let client = library.client else { return }
        do { exporting = OPMLFile(data: try await client.exportSources()) } catch { library.report(error) }
    }
}

extension Source {
    /// Never-fetched sources sort first.
    var lastFetchedSort: String { lastFetchedAt ?? "" }
}

struct OPMLFile: FileDocument {
    static var readableContentTypes: [UTType] { [.xml] }
    var data: Data

    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws { data = configuration.file.regularFileContents ?? Data() }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: data) }
}

/// The selected source's settings, in the detail column.
struct SourceDetail: View {
    @Environment(Library.self) private var library
    @Environment(Navigator.self) private var navigator

    var body: some View {
        if navigator.sourceSelection.count == 1, let id = navigator.sourceSelection.first,
           let source = library.sources.first(where: { $0.id == id }) {
            SourceForm(source: source).id(source.id)
        } else {
            Color.clear
        }
    }
}

private struct SourceForm: View {
    let source: Source
    @Environment(Library.self) private var library
    @State private var name: String
    @State private var folder: String

    init(source: Source) {
        self.source = source
        _name = State(initialValue: source.name)
        _folder = State(initialValue: source.folder)
    }

    var body: some View {
        Form {
            Section {
                TextField("Name", text: $name).onSubmit { save(["name": .string(name)]) }
                TextField("Folder", text: $folder).onSubmit { save(["folder": .string(folder)]) }
                Toggle("Enabled", isOn: Binding(get: { source.enabled }, set: { save(["enabled": .bool($0)]) }))
            }
            Section("Items") {
                Picker("Open in", selection: Binding(get: { source.defaultOpenMode }, set: { save(["defaultOpenMode": .string($0)]) })) {
                    Text("Reader").tag("reader")
                    Text("Browser").tag("external")
                    Text("App").tag("deeplink")
                }
                Picker("New items go to", selection: Binding(get: { source.defaultQueue }, set: { save(["defaultQueue": .string($0)]) })) {
                    Text("Feed").tag("feed")
                    Text("Later").tag("later")
                }
            }
            Section("Feed") {
                LabeledContent("Type", value: source.sourceType)
                if let feed = source.feedUrl, !feed.isEmpty {
                    LabeledContent("URL") {
                        Text(feed).textSelection(.enabled).lineLimit(2).truncationMode(.middle)
                    }
                }
                LabeledContent("Last fetched", value: source.lastFetchedAt.map { Formatting.relative($0) } ?? "Never")
                if let error = source.lastError, !error.isEmpty {
                    LabeledContent("Last error") { Text(error).foregroundStyle(.orange).textSelection(.enabled) }
                }
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .background(Color(nsColor: library.palette.bg).ignoresSafeArea())
        .navigationTitle(source.name)
    }

    private func save(_ patch: [String: JSONValue]) {
        guard let client = library.client else { return }
        Task {
            do {
                _ = try await client.patchSource(source.id, patch)
                await library.reloadSources()
            } catch { library.report(error) }
        }
    }
}

/// Add an RSS or Atom feed by URL.
private struct AddFeedSheet: View {
    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var url = ""
    @State private var name = ""
    @State private var folder = "RSS"
    @State private var saving = false
    @State private var error: String?

    var body: some View {
        Form {
            TextField("Feed URL", text: $url, prompt: Text("https://example.com/feed.xml"))
            TextField("Name", text: $name)
            TextField("Folder", text: $folder)
            if let error { Text(error).foregroundStyle(.red).font(.callout) }
        }
        .formStyle(.grouped)
        .frame(width: 420)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button("Add") { Task { await add() } }
                    .disabled(saving || URL(string: url)?.host() == nil)
            }
        }
        .onAppear {
            if let text = NSPasteboard.general.string(forType: .string), let link = LinkParser.firstURL(in: text) { url = link.absoluteString }
        }
    }

    private func add() async {
        guard let client = library.client, let feed = URL(string: url.trimmingCharacters(in: .whitespaces)) else { return }
        saving = true
        defer { saving = false }
        let title = name.trimmingCharacters(in: .whitespaces).isEmpty ? (feed.host() ?? feed.absoluteString) : name
        do {
            _ = try await client.createSource([
                "name": .string(title), "sourceType": .string("rss"), "folder": .string(folder.isEmpty ? "RSS" : folder),
                "feedUrl": .string(feed.absoluteString), "defaultOpenMode": .string("reader"), "defaultQueue": .string("feed"),
            ])
            await library.reloadSources()
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }
}
