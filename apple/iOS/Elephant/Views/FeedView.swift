import ElephantKit
import SwiftUI

/// The feed, one Pacific-time day at a time. The days sit side by side in a
/// paging scroll view, older to the left: a sideways swipe follows the
/// finger, settles with the system's own paging physics, and bounces at
/// the newest day. The calendar jumps.
struct FeedView: View {
    @Environment(Library.self) private var library
    @Environment(Router.self) private var router
    @Environment(\.palette) private var palette

    /// A folder id; Inbox is the whole feed.
    @State private var folder = Folder.inboxID
    /// Mixed or newest first, kept on this device like the web's choice.
    @AppStorage("feedOrder") private var order = APIClient.FeedOrder.mixed
    @State private var loading = false
    @State private var error: String?
    @State private var showCalendar = false
    @State private var syncing = false

    /// Pages fetched this session, by "day|folder".
    @State private var pages: [String: FeedPage] = [:]
    /// The days laid out so far, oldest first. Grows by one at either end
    /// as you reach it, so the next swipe always has a page to show.
    @State private var days: [String] = []
    /// The day on screen, kept in step with the scroll view.
    @State private var visible: String?

    private func key(_ day: String) -> String { "\(day)|\(folder)|\(order.rawValue)" }
    private var diskKey: String { "feed-\(folder)-\(order.rawValue)" }
    private var page: FeedPage? { visible.flatMap { pages[key($0)] } }

    var body: some View {
        ScrollView(.horizontal) {
            LazyHStack(spacing: 0) {
                ForEach(days, id: \.self) { day in
                    dayList(day)
                        .containerRelativeFrame(.horizontal)
                }
            }
            .scrollTargetLayout()
        }
        .scrollTargetBehavior(.paging)
        .scrollPosition(id: $visible)
        .scrollIndicators(.hidden)
        .background(palette.bg)
        // Folders stay put under the title, outside the pages.
        .safeAreaInset(edge: .top, spacing: 0) {
            if !days.isEmpty, library.folders.count > 1 {
                VStack(spacing: 0) {
                    FilterChips(options: library.folders.map { ($0.id, $0.name) }, selection: $folder)
                    Rectangle().fill(palette.border).frame(height: 0.5)
                }
                .background(palette.bg)
            }
        }
        .overlay {
            if days.isEmpty {
                if let error {
                    emptyRow(error, action: "Try Again") { Task { await start(at: nil) } }
                } else if loading {
                    ProgressView()
                }
            }
        }
        // The day on screen, even before its page arrives, and nothing
        // before the first: a placeholder word would flash and be replaced.
        .navigationTitle(visible.map(Formatting.dayHeading) ?? "")
        // Inline: a large title collapsing over the folder chips (which sit
        // outside the list) slid across the bar's own text.
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { toolbar }
        // First load, and again for each folder, staying on the same day.
        .task(id: "\(folder)|\(order.rawValue)") { await start(at: visible) }
        .onChange(of: visible) { _, day in
            guard let day else { return }
            Task { await settle(on: day) }
        }
        .sensoryFeedback(.selection, trigger: visible) { old, new in old != nil && new != nil }
        .accessibilityAction(named: "Previous Day") { step(older: true) }
        .accessibilityAction(named: "Next Day") { step(older: false) }
    }

    /// One day's list, or a spinner while it loads.
    @ViewBuilder private func dayList(_ day: String) -> some View {
        if let page = pages[key(day)] {
            List {
                ForEach(page.items.filter { !library.state(for: $0).isTrashed }) { row in
                    ItemListRow(row: row, context: .feed)
                }
                if page.items.isEmpty {
                    // Empty in a folder: the way out is the whole message.
                    if folder != Folder.inboxID {
                        emptyRow(nil, action: "Show All") { folder = Folder.inboxID }
                    } else {
                        emptyRow("Empty")
                    }
                }
                dayFooter(page)
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .background(palette.bg)
            .environment(\.defaultMinListRowHeight, 0)
            .scrollsToTop(on: .feed, firstID: page.items.first?.id)
            .refreshable { await refresh(day) }
        } else {
            ProgressView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .task(id: key(day)) { _ = await fetch(day) }
        }
    }

    /// Scrolls to the day before or after, as the footer buttons and
    /// VoiceOver do.
    private func step(older: Bool) {
        guard let page, let target = older ? page.prevDay : page.nextDay else { return }
        go(to: target)
    }

    private func go(to day: String) {
        if days.contains(day) {
            withAnimation(.snappy(duration: 0.35)) { visible = day }
        } else {
            // Far away (the calendar): start a new strip there.
            days = [day]
            visible = day
        }
    }

    /// Lays out the strip around a day (nil for the newest).
    private func start(at day: String?) async {
        loading = true
        defer { loading = false }
        guard let first = await fetch(day) else { return }
        days = [first.day]
        visible = first.day
        await settle(on: first.day)
    }

    /// A day came on screen: make it the reader's queue and lay out its
    /// neighbors, so the next swipe in either direction lands on a page.
    private func settle(on day: String) async {
        guard let page = await fetch(day), visible == day else { return }
        router.setQueue(.feed, page.items)
        // Adding a page before the visible one keeps the visible one in
        // place: the scroll view holds its position by id.
        if let older = page.prevDay, !days.contains(older) { days.insert(older, at: 0) }
        if let newer = page.nextDay, !days.contains(newer) { days.append(newer) }
        for neighbor in [page.prevDay, page.nextDay].compactMap({ $0 }) {
            _ = await fetch(neighbor)
        }
    }

    /// A day's page from this session's pages, else the server. The newest
    /// day is also kept on disk, so the app opens on it at once.
    @discardableResult
    private func fetch(_ day: String?) async -> FeedPage? {
        if let day, let cached = pages[key(day)] { return cached }
        guard let client = library.client else { return nil }
        if day == nil, pages.isEmpty, let cached = ResponseCache.load(FeedPage.self, key: diskKey) {
            store(cached, asked: ResponseCache.asked(key: diskKey))
            Task { await refresh(nil) }
            return cached
        }
        do {
            let asked = Date.now
            let next = try await client.feed(day: day, folder: folder, order: order)
            if day == nil { ResponseCache.save(next, key: diskKey, asked: asked) }
            store(next, asked: asked)
            error = nil
            return next
        } catch is CancellationError {
            return nil
        } catch {
            self.error = error.localizedDescription
            library.report(error)
            return nil
        }
    }

    private func store(_ page: FeedPage, asked: Date) {
        library.remember(page.items, asked: asked)
        var page = page
        page.items = library.changes.keeping(pages[key(page.day)]?.items ?? [], in: page.items, asked: asked)
        pages[key(page.day)] = page
        if visible == page.day { router.setQueue(.feed, page.items) }
    }

    /// Pull to refresh: fetch the day again, in place.
    private func refresh(_ day: String?) async {
        guard let client = library.client else { return }
        do {
            let asked = Date.now
            let next = try await client.feed(day: day, folder: folder, order: order)
            if day == nil || day == next.latest { ResponseCache.save(next, key: diskKey, asked: asked) }
            store(next, asked: asked)
            if let newer = next.nextDay, !days.contains(newer) { days.append(newer) }
        } catch is CancellationError {
        } catch {
            library.report(error)
        }
    }

    /// Settings, the day, and one menu. The day is the calendar's button;
    /// order, sync and Jump to Latest wait in the menu.
    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            Button { router.showSettings = true } label: { Image(systemName: "gearshape") }
                .accessibilityLabel("Settings")
                .keyboardShortcut(",", modifiers: .command)
        }
        ToolbarItem(placement: .principal) {
            Button { showCalendar = true } label: {
                HStack(spacing: 4) {
                    Text(visible.map(Formatting.dayHeading) ?? "")
                        .font(Typography.display(17, relativeTo: .headline))
                        .foregroundStyle(palette.fg)
                        .lineLimit(1)
                    Image(systemName: "chevron.down")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(palette.muted)
                }
            }
            .buttonStyle(.plain)
            .disabled(page == nil)
            .accessibilityHint("Pick a day")
            // A sheet on iPhone, a popover from the title on iPad.
            .popover(isPresented: $showCalendar) {
                DayPickerSheet(page: page, folder: folder) { picked in
                    showCalendar = false
                    go(to: picked)
                }
            }
        }
        ToolbarItem(placement: .topBarTrailing) {
            Menu {
                Picker("Order", selection: $order) {
                    Label("Mixed", systemImage: "shuffle").tag(APIClient.FeedOrder.mixed)
                    Label("Newest", systemImage: "arrow.down").tag(APIClient.FeedOrder.newest)
                }
                Divider()
                if let latest = page?.latest, page?.day != latest {
                    Button { go(to: latest) } label: { Label("Jump to Latest", systemImage: "arrow.uturn.forward") }
                }
                Button { Task { await syncAll() } } label: {
                    Label(syncing ? "Syncing…" : "Sync Feeds", systemImage: "arrow.triangle.2.circlepath")
                }
                .disabled(syncing)
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .accessibilityLabel("More")
        }
    }

    /// The neighboring days at the end of the list: somewhere to go once
    /// you've read the day, and a visible hint that sideways swipes move
    /// between days.
    private func dayFooter(_ page: FeedPage) -> some View {
        HStack {
            if let older = page.prevDay {
                Button { go(to: older) } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "chevron.left")
                        Text(Formatting.dayHeading(older))
                    }
                }
            }
            Spacer()
            if let newer = page.nextDay {
                Button { go(to: newer) } label: {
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

    private func emptyRow(_ text: String?, action: String? = nil, perform: @escaping () -> Void = {}) -> some View {
        VStack(spacing: 10) {
            if let text {
                Text(text)
                    .font(.subheadline)
                    .foregroundStyle(palette.secondary)
                    .multilineTextAlignment(.center)
            }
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
            pages = [:]
            await start(at: nil)
        } catch {
            library.report(error)
        }
    }
}

/// A row of filter chips, like the web app's: folders in the feed, formats
/// in Sources, scopes in Read. Each option is an id and its label.
struct FilterChips: View {
    let options: [(id: String, label: String)]
    @Binding var selection: String
    @Environment(\.palette) private var palette

    var body: some View {
        ScrollViewReader { proxy in
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 4) {
                ForEach(options, id: \.id) { option in
                    let on = option.id == selection
                    Button { selection = option.id } label: {
                        Text(option.label)
                            .font(.footnote.weight(on ? .medium : .regular))
                            .foregroundStyle(on ? palette.accent : palette.secondary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(on ? palette.accentSoft : .clear, in: RoundedRectangle(cornerRadius: 4))
                    }
                    .buttonStyle(.plain)
                    .id(option.id)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
        .onChange(of: selection) { _, id in
            withAnimation { proxy.scrollTo(id, anchor: .center) }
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

    /// Just the calendar: tapping a day goes straight to it, and a tap
    /// outside or a swipe down closes it, so it needs no title or Cancel.
    var body: some View {
        DatePicker("Day", selection: $date, in: range, displayedComponents: .date)
            .datePickerStyle(.graphical)
            .labelsHidden()
            .environment(\.timeZone, Formatting.feedZone)
            .padding(.horizontal, 12)
            .padding(.top, 8)
            .frame(maxHeight: .infinity, alignment: .top)
            .background(palette.bg)
            .onChange(of: date) { _, picked in onPick(Formatting.dayKey(picked)) }
        .frame(minWidth: 320, idealWidth: 340, minHeight: 340)
        .presentationDetents([.height(380)])
        .presentationDragIndicator(.visible)
        .presentationBackground(palette.bg)
    }

    private var range: ClosedRange<Date> {
        let earliest = page?.earliest.flatMap(Formatting.day(fromKey:)) ?? .distantPast
        let latest = page?.latest.flatMap(Formatting.day(fromKey:)) ?? .now
        return min(earliest, latest)...max(earliest, latest)
    }
}
