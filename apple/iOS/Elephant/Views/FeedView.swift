import ElephantKit
import ElephantUI
import SwiftUI

/// The feed, one Pacific-time day at a time. The days sit side by side in a
/// paging scroll view, older to the left: a sideways swipe follows the
/// finger, settles with the system's own paging physics, and bounces at
/// the newest day. The calendar jumps.
struct FeedView: View {
    @Environment(Library.self) private var library
    @Environment(Router.self) private var router
    @Environment(Lists.self) private var lists
    @Environment(\.palette) private var palette
    @State private var showCalendar = false

    private var feed: FeedList { lists.feed }
    private var folder: String { feed.folder }
    private var page: FeedPage? { feed.page }

    /// The strip's size, and the margins that keep the page on screen clear
    /// of the camera in landscape.
    private struct StripLayout: Equatable {
        var width: CGFloat
        var margins: CGFloat
    }
    @State private var layout = StripLayout(width: 0, margins: 0)

    var body: some View {
        strip
            // Folders stay put under the title, outside the pages.
            .safeAreaInset(edge: .top, spacing: 0) { folderChips }
            .overlay {
                if feed.days.isEmpty {
                    if let error = feed.error {
                        emptyRow(error, action: "Try Again") { Task { await feed.start(at: nil) } }
                    } else if feed.loading {
                        ProgressView()
                    }
                }
            }
            // The day on screen, even before its page arrives, and nothing
            // before the first: a placeholder word would flash and be replaced.
            .navigationTitle(feed.visible.map(Formatting.dayHeading) ?? "")
            // Inline: a large title collapsing over the folder chips (which sit
            // outside the list) slid across the bar's own text.
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { toolbar }
            // First load, and again for each folder, staying on the same day.
            .task(id: "\(folder)|\(feed.order.rawValue)") { await feed.start() }
            .onChange(of: feed.visible) { _, day in
                guard let day else { return }
                Task { await feed.settle(on: day) }
            }
            // A folder deleted since.
            .onChange(of: library.folders, initial: true) { _, folders in
                if !folders.isEmpty, !folders.contains(where: { $0.id == folder }) { router.place.feedFolder = Folder.inboxID }
            }
            .sensoryFeedback(.selection, trigger: feed.visible) { old, new in old != nil && new != nil }
            .accessibilityAction(named: "Previous Day") { step(older: true) }
            .accessibilityAction(named: "Next Day") { step(older: false) }
    }

    /// The days, side by side.
    private var strip: some View {
        @Bindable var feed = feed
        return ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                // Paging moves by the whole width, margins included, so the
                // gap between pages makes up for them.
                LazyHStack(spacing: layout.margins) {
                    ForEach(feed.days, id: \.self) { day in
                        dayList(day)
                            .containerRelativeFrame(.horizontal)
                    }
                }
                .scrollTargetLayout()
            }
            .scrollTargetBehavior(.paging)
            .scrollPosition(id: $feed.visible)
            // The binding moves the strip when the day changes, not when the
            // strip is new or a new size around the same day.
            .onAppear { hold(proxy) }
            .onChange(of: layout) { hold(proxy) }
            .id(feed.strip)
        }
        .scrollIndicators(.hidden)
        .background(palette.bg)
        .onGeometryChange(for: StripLayout.self) { proxy in
            StripLayout(width: proxy.size.width, margins: proxy.safeAreaInsets.leading + proxy.safeAreaInsets.trailing)
        } action: { layout = $0 }
    }

    /// Puts the strip on the day in the title, now and once it's laid out.
    private func hold(_ proxy: ScrollViewProxy) {
        guard let day = feed.visible else { return }
        proxy.scrollTo(day, anchor: .leading)
        Task { if feed.visible == day { proxy.scrollTo(day, anchor: .leading) } }
    }

    @ViewBuilder private var folderChips: some View {
        @Bindable var router = router
        if !feed.days.isEmpty, library.folders.count > 1 {
            VStack(spacing: 0) {
                FilterChips(options: library.folders.map { ($0.id, $0.name) }, selection: $router.place.feedFolder)
                Rectangle().fill(palette.border).frame(height: 0.5)
            }
            .background(palette.bg)
        }
    }

    /// One day's list, or a spinner while it loads.
    @ViewBuilder private func dayList(_ day: String) -> some View {
        if let page = feed.page(day) {
            let rows = page.items.filter { !library.state(for: $0).isTrashed }
            List {
                ForEach(rows) { row in
                    ItemListRow(row: row, context: .feed)
                }
                if page.items.isEmpty {
                    // Empty in a folder: the way out is the whole message.
                    if folder != Folder.inboxID {
                        emptyRow(nil, action: "Show All") { router.place.feedFolder = Folder.inboxID }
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
            .keepsPlace(in: "feed|\(feed.key(day))", revision: feed.revision, ids: rows.map(\.id), keeper: router)
            .refreshable { await feed.refresh(day) }
        } else {
            ProgressView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .task(id: feed.key(day)) { await feed.fetch(day) }
        }
    }

    /// Scrolls to the day before or after, as the footer buttons and
    /// VoiceOver do.
    private func step(older: Bool) {
        guard let page, let target = older ? page.prevDay : page.nextDay else { return }
        go(to: target)
    }

    private func go(to day: String) {
        if day == page?.prevDay || day == page?.nextDay {
            withAnimation(.snappy(duration: 0.35)) { feed.visible = day }
        } else {
            // Far away (the calendar).
            feed.jump(to: day)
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
                    Text(feed.visible.map(Formatting.dayHeading) ?? "")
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
                Picker("Order", selection: Binding(get: { feed.order }, set: { feed.order = $0 })) {
                    Label("Mixed", systemImage: "shuffle").tag(APIClient.FeedOrder.mixed)
                    Label("Newest", systemImage: "arrow.down").tag(APIClient.FeedOrder.newest)
                }
                Divider()
                if let latest = page?.latest, page?.day != latest {
                    Button { go(to: latest) } label: { Label("Jump to Latest", systemImage: "arrow.uturn.forward") }
                }
                Button { Task { await feed.syncAll() } } label: {
                    Label(feed.syncing ? "Syncing…" : "Sync Feeds", systemImage: "arrow.triangle.2.circlepath")
                }
                .disabled(feed.syncing)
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
