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
                ForEach(page.items) { row in
                    OpenItemButton(row: row) { ItemRowView(row: row, context: .feed) }
                        .itemActions(row, context: .feed)
                        .rowBackground(row)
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
        // Day links and folders stay put under the title, outside the list,
        // so there's no section-header gap above them.
        .safeAreaInset(edge: .top, spacing: 0) {
            if let page {
                VStack(spacing: 0) {
                    dayNav(page)
                    FolderFilter(folders: folders, selection: $folder)
                    Rectangle().fill(palette.border).frame(height: 0.5)
                }
                .background(palette.bg)
            }
        }
        .overlay {
            if loading && page == nil { ProgressView() }
        }
        .navigationTitle(page.map { Formatting.dayHeading($0.day) } ?? "Feed")
        .toolbar { toolbar }
        .refreshable { await load() }
        .task(id: "\(day ?? "")|\(folder)") { await load() }
    }

    private var folders: [String] { FolderFilter.names(for: library.sources) }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            Button { router.showSettings = true } label: { Image(systemName: "gearshape") }
                .accessibilityLabel("Settings")
                    .keyboardShortcut(",", modifiers: .command)
        }
        ToolbarItemGroup(placement: .topBarTrailing) {
            Button { showCalendar = true } label: { Image(systemName: "calendar") }
                .accessibilityLabel("Pick a day")
                // A sheet on iPhone, a popover from the button on iPad.
                .popover(isPresented: $showCalendar) {
                    DayPickerSheet(page: page, folder: folder) { picked in
                        day = picked
                        showCalendar = false
                    }
                }
            Menu {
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

    /// Previous and next day above the day's items, in the page's own
    /// background like the web app's DayNav.
    private func dayNav(_ page: FeedPage) -> some View {
        HStack {
            Button { day = page.prevDay } label: {
                HStack(spacing: 4) {
                    Image(systemName: "chevron.left")
                    Text(page.prevDay.map(Formatting.dayHeading) ?? "Older")
                }
            }
            .disabled(page.prevDay == nil)
            Spacer()
            Button { day = page.nextDay } label: {
                HStack(spacing: 4) {
                    Text(page.nextDay.map(Formatting.dayHeading) ?? "Newer")
                    Image(systemName: "chevron.right")
                }
            }
            .disabled(page.nextDay == nil)
        }
        .buttonStyle(.borderless)
        .font(.footnote)
        .tint(palette.secondary)
        .padding(.horizontal, 16)
        .padding(.top, 4)
        .background(palette.bg)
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
        // Only the newest day is cached: it's what the app opens on.
        let cacheKey = "feed-\(folder)"
        if page == nil, day == nil, let cached = ResponseCache.load(FeedPage.self, key: cacheKey) {
            library.remember(cached.items)
            page = cached
            router.setQueue(.feed, cached.items)
        }
        loading = true
        defer { loading = false }
        do {
            let next = try await client.feed(day: day, folder: folder)
            if day == nil { ResponseCache.save(next, key: cacheKey) }
            library.remember(next.items)
            withAnimation(.snappy(duration: 0.2)) { page = next }
            router.setQueue(.feed, next.items)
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
        ScrollViewReader { proxy in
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
                    .id(name)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
        .onChange(of: selection) { _, name in
            withAnimation { proxy.scrollTo(name, anchor: .center) }
        }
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
    @Environment(\.dismiss) private var dismiss
    @State private var date: Date

    init(page: FeedPage?, folder: String, onPick: @escaping (String) -> Void) {
        self.page = page
        self.folder = folder
        self.onPick = onPick
        _date = State(initialValue: page.flatMap { Formatting.day(fromKey: $0.day) } ?? .now)
    }

    /// Tapping a day goes straight to it.
    var body: some View {
        NavigationStack {
            DatePicker("Day", selection: $date, in: range, displayedComponents: .date)
                .datePickerStyle(.graphical)
                .environment(\.timeZone, Formatting.feedZone)
                .padding(.horizontal)
                .frame(maxHeight: .infinity, alignment: .top)
                .background(palette.bg)
                .navigationTitle("Go to Day")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { dismiss() }
                    }
                }
                .onChange(of: date) { _, picked in onPick(Formatting.dayKey(picked)) }
        }
        .frame(minWidth: 340, idealWidth: 380, minHeight: 440)
        .presentationDetents([.height(440)])
        .presentationBackground(palette.bg)
    }

    private var range: ClosedRange<Date> {
        let earliest = page?.earliest.flatMap(Formatting.day(fromKey:)) ?? .distantPast
        let latest = page?.latest.flatMap(Formatting.day(fromKey:)) ?? .now
        return min(earliest, latest)...max(earliest, latest)
    }
}
