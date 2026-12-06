import SwiftUI

/// The feed, one Pacific-time day at a time, newest day first. The title is
/// the day; chevrons step between days that have items and the calendar jumps.
struct FeedView: View {
    @Environment(Library.self) private var library
    @Environment(Router.self) private var router
    @Environment(\.palette) private var palette

    @State private var page: FeedPage?
    @State private var day: String?
    @State private var folder = "All"
    @State private var loading = false
    @State private var error: String?
    @State private var showCalendar = false
    @State private var syncing = false

    var body: some View {
        List {
            if let page {
                Section {
                    ForEach(page.items) { row in
                        OpenItemButton(row: row) { ItemRowView(row: row, context: .feed) }
                            .itemActions(row, context: .feed)
                            .listRowBackground(palette.bg)
                    }
                } header: {
                    FolderFilter(folders: folders, selection: $folder)
                        .textCase(nil)
                        .listRowInsets(EdgeInsets())
                }
                if page.items.isEmpty {
                    emptyRow("Nothing on this day.")
                }
            } else if let error {
                emptyRow(error)
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(palette.bg)
        .environment(\.defaultMinListRowHeight, 0)
        .overlay {
            if loading && page == nil { ProgressView() }
        }
        .navigationTitle(page.map { Formatting.dayHeading($0.day) } ?? "Feed")
        .toolbar { toolbar }
        .safeAreaInset(edge: .bottom) { dayBar }
        .refreshable { await load() }
        .task(id: "\(day ?? "")|\(folder)") { await load() }
        .sheet(isPresented: $showCalendar) {
            DayPickerSheet(page: page, folder: folder) { picked in
                day = picked
                showCalendar = false
            }
        }
    }

    private var folders: [String] { FolderFilter.names(for: library.sources) }

    private var unreadRows: [ItemRow] {
        (page?.items ?? []).filter { !library.state(for: $0).isRead && !library.state(for: $0).inLater }
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            Button { router.showSettings = true } label: {
                Text("Aa").font(Typography.display(17, weight: .regular, relativeTo: .body))
            }
            .accessibilityLabel("Settings")
        }
        ToolbarItemGroup(placement: .topBarTrailing) {
            Button { showCalendar = true } label: { Image(systemName: "calendar") }
                .accessibilityLabel("Pick a day")
            Menu {
                Button { library.markAllRead(unreadRows) } label: {
                    Label("Mark All Read", systemImage: "checkmark.circle")
                }
                .disabled(unreadRows.isEmpty)
                Button { Task { await syncAll() } } label: {
                    Label(syncing ? "Syncing…" : "Sync Feeds", systemImage: "arrow.triangle.2.circlepath")
                }
                .disabled(syncing)
                if let latest = page?.latest, page?.day != latest {
                    Button { day = latest } label: { Label("Jump to Latest", systemImage: "arrow.uturn.forward") }
                }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
        }
    }

    /// Previous and next day, like the web app's DayNav.
    private var dayBar: some View {
        HStack {
            Button { day = page?.prevDay } label: {
                Label(page?.prevDay.map(Formatting.dayHeading) ?? "Older", systemImage: "chevron.left")
            }
            .disabled(page?.prevDay == nil)
            Spacer()
            if let page {
                Text(Formatting.longDay(page.day))
                    .font(Typography.mono(11))
                    .foregroundStyle(palette.muted)
            }
            Spacer()
            Button { day = page?.nextDay } label: {
                HStack(spacing: 4) {
                    Text(page?.nextDay.map(Formatting.dayHeading) ?? "Newer")
                    Image(systemName: "chevron.right")
                }
            }
            .disabled(page?.nextDay == nil)
        }
        .labelStyle(.titleAndIcon)
        .font(.footnote)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(.bar)
        .overlay(alignment: .top) { Rectangle().fill(palette.border).frame(height: 0.5) }
    }

    private func emptyRow(_ text: String) -> some View {
        Text(text)
            .font(.subheadline)
            .foregroundStyle(palette.secondary)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 48)
            .listRowBackground(palette.bg)
            .listRowSeparator(.hidden)
    }

    private func load() async {
        guard let client = library.client else { return }
        loading = true
        defer { loading = false }
        do {
            let next = try await client.feed(day: day, folder: folder)
            library.remember(next.items)
            withAnimation(.snappy(duration: 0.2)) { page = next }
            error = nil
        } catch is CancellationError {
        } catch {
            self.error = error.localizedDescription
            library.report(error)
        }
    }

    private func syncAll() async {
        guard let client = library.client else { return }
        syncing = true
        defer { syncing = false }
        do {
            var status = try await client.syncAll()
            while status.running {
                try await Task.sleep(for: .seconds(2))
                status = try await client.syncStatus()
            }
            day = nil
            await load()
        } catch {
            library.report(error)
        }
    }
}

/// Folder chips, like the web app's filter row.
struct FolderFilter: View {
    let folders: [String]
    @Binding var selection: String
    @Environment(\.palette) private var palette

    /// src/lib/folders.ts feedFilterNames: the core folders that have
    /// sources, then any custom folders.
    static func names(for sources: [Source]) -> [String] {
        let core = ["Papers", "ML Digest", "RSS", "Newsletters", "HN", "Podcasts", "Video", "Briefings"]
        func contains(_ source: Source, _ folder: String) -> Bool {
            switch folder {
            case "Papers": return source.sourceType == "papers" || source.folder == "Papers"
            case "RSS": return source.sourceType == "rss"
            case "Newsletters": return source.sourceType == "newsletter" || source.folder == "Newsletters"
            case "HN": return source.sourceType == "hn" || source.folder == "HN"
            case "Podcasts": return source.sourceType == "podcast" || source.folder == "Podcasts"
            case "Video": return source.sourceType == "youtube" || source.folder == "Video"
            default: return source.folder == folder
            }
        }
        let populated = sources.isEmpty ? core : core.filter { name in sources.contains { contains($0, name) } }
        let extra = Set(sources.map { $0.folder.trimmingCharacters(in: .whitespaces) })
            .filter { !$0.isEmpty && !core.contains($0) && $0 != "Blogs" }
            .sorted()
        return ["All"] + populated + extra
    }

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 4) {
                ForEach(folders, id: \.self) { name in
                    let on = name == selection
                    Button { selection = name } label: {
                        Text(name)
                            .font(.footnote.weight(on ? .medium : .regular))
                            .foregroundStyle(on ? palette.accent : palette.secondary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(on ? palette.accentSoft : .clear, in: RoundedRectangle(cornerRadius: 4))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
        .background(palette.bg)
        .sensoryFeedback(.selection, trigger: selection)
    }
}

/// A calendar for jumping to a day. Days with items are tinted by how many
/// they have, like the web app's calendar popover.
struct DayPickerSheet: View {
    let page: FeedPage?
    let folder: String
    let onPick: (String) -> Void
    @Environment(\.palette) private var palette
    @State private var date = Date()

    var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                DatePicker("Day", selection: $date, in: range, displayedComponents: .date)
                    .datePickerStyle(.graphical)
                    .environment(\.timeZone, Formatting.feedZone)
                if let count = page?.counts[Formatting.dayKey(date)] {
                    Text(count == 1 ? "1 item" : "\(count) items")
                        .font(Typography.mono(12))
                        .foregroundStyle(palette.muted)
                } else {
                    Text("No items").font(Typography.mono(12)).foregroundStyle(palette.muted)
                }
                Spacer()
            }
            .padding()
            .background(palette.bg)
            .navigationTitle("Go to Day")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Go") { onPick(Formatting.dayKey(date)) }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .onAppear {
            if let key = page?.day, let current = Formatting.day(fromKey: key) { date = current }
        }
    }

    private var range: ClosedRange<Date> {
        let earliest = page?.earliest.flatMap(Formatting.day(fromKey:)) ?? .distantPast
        let latest = page?.latest.flatMap(Formatting.day(fromKey:)) ?? .now
        return min(earliest, latest)...max(earliest, latest)
    }
}
