import SwiftUI

/// The feed, one Pacific-time day at a time, newest day first. The title is
/// the day; swiping from either edge steps between days that have items and
/// the calendar jumps.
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

    /// Pages already fetched this session, by "day|folder", so swiping
    /// between days shows the next one at once.
    @State private var pages: [String: FeedPage] = [:]
    /// Which way the last day change went: older days come in from the
    /// left, newer from the right, like turning pages.
    @State private var travel: Edge = .trailing
    /// The list's live horizontal offset while a day swipe is under way.
    @State private var drag: CGFloat = 0
    @State private var bounced = 0

    var body: some View {
        ZStack {
            list
                .id(page.map { "\($0.day)|\(folder)" } ?? "")
                .transition(.asymmetric(
                    insertion: .move(edge: travel),
                    removal: .move(edge: travel == .leading ? .trailing : .leading)))
        }
        .offset(x: drag)
        .clipped()
        .background(palette.bg)
        .simultaneousGesture(daySwipe)
        // Folders stay put under the title, outside the list, so there's no
        // section-header gap above them.
        .safeAreaInset(edge: .top, spacing: 0) {
            if page != nil {
                VStack(spacing: 0) {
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
        // Inline: a large title collapsing over the folder chips (which sit
        // outside the list) slid across the bar's own text.
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { toolbar }
        .task(id: "\(day ?? "")|\(folder)") { await load() }
        .sensoryFeedback(.impact(weight: .light), trigger: bounced)
        .sensoryFeedback(.selection, trigger: page?.day) { old, new in old != nil && new != nil }
        .accessibilityAction(named: "Previous Day") { step(older: true) }
        .accessibilityAction(named: "Next Day") { step(older: false) }
    }

    private var list: some View {
        List {
            if let page {
                ForEach(page.items.filter { !library.state(for: $0).isTrashed }) { row in
                    ItemListRow(row: row, context: .feed)
                }
                dayFooter(page)
                if page.items.isEmpty {
                    // An empty state says why and offers the way out.
                    if folder != "All" {
                        emptyRow("Nothing in \(folder) on this day.", action: "Show All") { folder = "All" }
                    } else {
                        emptyRow("Nothing on this day.")
                    }
                }
            } else if let error {
                emptyRow(error, action: "Try Again") { Task { await load() } }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(palette.bg)
        .environment(\.defaultMinListRowHeight, 0)
        .scrollsToTop(on: .feed, firstID: page?.items.first?.id)
        .refreshable { await load() }
    }

    /// Swipe sideways anywhere to change days: right for the day before,
    /// left for the day after. A mostly vertical drag is left to the list.
    @State private var horizontal: Bool?

    private var daySwipe: some Gesture {
        DragGesture(minimumDistance: 14)
            .onChanged { value in
                let dx = value.translation.width, dy = value.translation.height
                if horizontal == nil { horizontal = abs(dx) > abs(dy) * 1.5 }
                guard horizontal == true else { return }
                let blocked = dx > 0 ? page?.prevDay == nil : page?.nextDay == nil
                // Nowhere to go: stretch a little and resist.
                drag = blocked ? dx * 0.2 : dx
            }
            .onEnded { value in
                defer { horizontal = nil }
                guard horizontal == true else { return }
                let dx = value.predictedEndTranslation.width
                let older = dx > 0
                let target = older ? page?.prevDay : page?.nextDay
                if abs(dx) > 110, target != nil {
                    drag = 0
                    step(older: older)
                } else {
                    if abs(value.translation.width) > 30, target == nil { bounced += 1 }
                    withAnimation(.spring(response: 0.35, dampingFraction: 0.7)) { drag = 0 }
                }
            }
    }

    private func step(older: Bool) {
        guard let page, let target = older ? page.prevDay : page.nextDay else {
            bounced += 1
            return
        }
        travel = older ? .leading : .trailing
        if let cached = pages["\(target)|\(folder)"] {
            show(cached, animated: true)
        }
        day = target
    }

    private func show(_ next: FeedPage, animated: Bool) {
        library.remember(next.items)
        if animated {
            withAnimation(.snappy(duration: 0.3)) { page = next }
        } else {
            page = next
        }
        router.setQueue(.feed, next.items)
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

    /// The neighboring days at the end of the list: somewhere to go once
    /// you've read the day, and a visible hint that sideways swipes move
    /// between days.
    private func dayFooter(_ page: FeedPage) -> some View {
        HStack {
            if let older = page.prevDay {
                Button { step(older: true) } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "chevron.left")
                        Text(Formatting.dayHeading(older))
                    }
                }
            }
            Spacer()
            if let newer = page.nextDay {
                Button { step(older: false) } label: {
                    HStack(spacing: 4) {
                        Text(Formatting.dayHeading(newer))
                        Image(systemName: "chevron.right")
                    }
                }
            }
        }
        .buttonStyle(.borderless)
        .font(Typography.mono(12, relativeTo: .footnote))
        .foregroundStyle(palette.muted)
        .padding(.vertical, 14)
        .listRowBackground(palette.bg)
        .listRowSeparator(.hidden)
    }

    private func emptyRow(_ text: String, action: String? = nil, perform: @escaping () -> Void = {}) -> some View {
        VStack(spacing: 10) {
            Text(text)
                .font(.subheadline)
                .foregroundStyle(palette.secondary)
                .multilineTextAlignment(.center)
            if let action {
                Button(action, action: perform)
                    .font(.subheadline.weight(.medium))
                    .buttonStyle(.borderless)
            }
        }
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
            pages["\(next.day)|\(folder)"] = next
            // Only slide when the day changed; a refresh of the same day
            // updates in place.
            show(next, animated: page?.day != next.day)
            error = nil
            await prefetch(next)
        } catch is CancellationError {
        } catch {
            self.error = error.localizedDescription
            library.report(error)
        }
    }

    /// The days either side, so a swipe has something to show at once.
    private func prefetch(_ page: FeedPage) async {
        guard let client = library.client else { return }
        for neighbor in [page.prevDay, page.nextDay].compactMap({ $0 }) where pages["\(neighbor)|\(folder)"] == nil {
            if let fetched = try? await client.feed(day: neighbor, folder: folder) {
                pages["\(neighbor)|\(folder)"] = fetched
            }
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
