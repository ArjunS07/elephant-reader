import AppKit
import ElephantKit
import ElephantUI
import SwiftUI

/// The middle column: the feed's day, Later, Read, Favorites or Trash.
/// Arrow keys and j/k move through it, Return or a double-click opens the
/// selection in its own window, and rows drag onto the sidebar.
struct ItemListColumn: View {
    @Environment(Library.self) private var library
    @Environment(Navigator.self) private var navigator
    @Environment(\.openWindow) private var openWindow
    @Environment(\.undoManager) private var undo

    var body: some View {
        @Bindable var navigator = navigator
        let rows = navigator.visibleRows
        let marks = navigator.marksDownloads
        let key = navigator.listKey.map { navigator.sidebar == .later && navigator.downloadedOnly ? $0 + "-downloaded" : $0 }
        ScrollViewReader { proxy in
            List(selection: $navigator.selection) {
                ForEach(rows) { row in
                    ItemRowView(row: row, state: library.state(for: row), list: navigator.list ?? .feed, marksDownload: marks)
                        .scrollMark(row.id)
                        .tag(row.id)
                        .draggable(row.id) {
                            Label(row.item.title, systemImage: "doc.text").padding(6)
                        }
                        .swipeActions(edge: .leading, allowsFullSwipe: true) { leadingSwipe(row) }
                        .swipeActions(edge: .trailing, allowsFullSwipe: true) { trailingSwipe(row) }
                }
            }
            .listStyle(.inset)
            .alternatingRowBackgrounds(.disabled)
            .scrollContentBackground(.hidden)
            .background(Color(nsColor: library.palette.list).ignoresSafeArea())
            .contextMenu(forSelectionType: String.self) { ids in
                ItemMenu(rows: navigator.rows.filter { ids.contains($0.id) })
            } primaryAction: { ids in
                for id in ids { openWindow(id: "reader", value: id) }
            }
            .onKeyPress(characters: .init(charactersIn: "jk")) { press in
                navigator.step(press.characters == "j" ? 1 : -1)
                return .handled
            }
            .onChange(of: navigator.reveal) { _, reveal in
                guard let id = reveal?.id else { return }
                // After the table finishes its own selection change; scrolling
                // inside it is a reentrant table operation.
                DispatchQueue.main.async { withAnimation { proxy.scrollTo(id) } }
            }
        }
        .keepsPlace(in: key, revision: navigator.revision, ids: rows.map(\.id), keeper: navigator)
        .overlay { emptyState(rows.isEmpty) }
        .toolbar { toolbar }
        .modifier(SearchModifier(enabled: navigator.sidebar.readScope != nil))
    }

    @ViewBuilder private func emptyState(_ empty: Bool) -> some View {
        if empty {
            if navigator.loading {
                ProgressView()
            } else if let error = navigator.error {
                RetryView(message: error) { Task { await navigator.load() } }
            } else {
                Image(systemName: navigator.search.isEmpty ? navigator.sidebar.systemImage : "magnifyingglass")
                    .font(.system(size: 28))
                    .foregroundStyle(.quaternary)
            }
        }
    }


    // MARK: Swipes

    // Swipes offer only what the row takes (Shelf.available): a trashed
    // row swipes to Restore and nothing else.

    // The same sides as on iOS: Read leading, Later and Trash trailing.

    @ViewBuilder private func leadingSwipe(_ row: ItemRow) -> some View {
        if let action = Shelf.toggle(library.state(for: row), .read, .unread) {
            Button { library.perform(row, action, undo: undo) } label: {
                Label(action == .read ? "Read" : "Unread", systemImage: action == .read ? "checkmark.circle" : "circle")
            }
            .tint(.accentColor)
        }
    }

    @ViewBuilder private func trailingSwipe(_ row: ItemRow) -> some View {
        let state = library.state(for: row)
        if Shelf.can(state, .restore) {
            Button { library.restore(row, undo: undo) } label: { Label("Restore", systemImage: "arrow.uturn.backward") }
                .tint(.blue)
        } else {
            if let action = Shelf.toggle(state, .later, .unlater) {
                Button { library.perform(row, action, undo: undo) } label: {
                    Label(action == .later ? "Later" : "Remove", systemImage: action == .later ? "bookmark" : "bookmark.slash")
                }
                .tint(.orange)
            }
            Button(role: .destructive) { library.trash(row, undo: undo) } label: { Label("Trash", systemImage: "trash") }
        }
    }

    // MARK: Toolbar

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        if case .feed = navigator.sidebar {
            ToolbarItemGroup(placement: .navigation) {
                DayNavigator()
            }
            ToolbarItem {
                Menu {
                    Picker("Order", selection: Binding(get: { navigator.order }, set: { navigator.order = $0 })) {
                        Text("Mixed").tag(APIClient.FeedOrder.mixed)
                        Text("Newest First").tag(APIClient.FeedOrder.newest)
                    }
                    .pickerStyle(.inline)
                } label: {
                    Label("Order", systemImage: "arrow.up.arrow.down")
                }
                .toolbarMenuMargins()
                .help("Order")
            }
        }
        if navigator.sidebar == .later {
            ToolbarItem {
                Button { navigator.downloadedOnly.toggle() } label: {
                    Label("Downloaded", systemImage: navigator.downloadedOnly ? "arrow.down.circle.fill" : "arrow.down.circle")
                }
                .help("Downloaded")
                .accessibilityAddTraits(navigator.downloadedOnly ? .isSelected : [])
            }
        }
        // Everything is a search, so it only appears with a query.
        if navigator.sidebar == .read, !navigator.search.isEmpty {
            ToolbarItem {
                Picker("Scope", selection: Binding(get: { navigator.readScope }, set: {
                    navigator.readScope = $0
                    Task { await navigator.load() }
                })) {
                    Text("Read").tag(APIClient.ReadScope.read)
                    Text("Everything").tag(APIClient.ReadScope.all)
                }
                .pickerStyle(.segmented)
                
            }
        }
        ToolbarItem {
            Button {
                library.syncAll()
                Task { await navigator.load() }
            } label: {
                // Spins while syncing; one fixed-size icon either way.
                Label("Refresh", systemImage: "arrow.clockwise")
                    .symbolEffect(.rotate, options: .repeating, isActive: library.isSyncing)
            }
            .help("Refresh (⌘R)")
        }
    }
}

/// .searchable only for the lists the server can search.
struct SearchModifier: ViewModifier {
    let enabled: Bool
    @Environment(Navigator.self) private var navigator

    func body(content: Content) -> some View {
        @Bindable var navigator = navigator
        if enabled {
            content
                .searchable(text: $navigator.search, placement: .toolbar)
                .task(id: navigator.search) {
                    // Debounce typing; the server runs a full-text query.
                    try? await Task.sleep(for: .milliseconds(navigator.search.isEmpty ? 0 : 250))
                    guard !Task.isCancelled else { return }
                    await navigator.load()
                }
        } else {
            content
        }
    }
}

/// ‹ Today › with a calendar popover, in the toolbar.
private struct DayNavigator: View {
    @Environment(Navigator.self) private var navigator
    @State private var showCalendar = false

    var body: some View {
        ControlGroup {
            Button { navigator.older() } label: { Label("Previous Day", systemImage: "chevron.left") }
                .disabled(!navigator.canGoOlder)
                .help("Previous day (⌘[)")
            Button { showCalendar.toggle() } label: {
                Text(navigator.page.map { Formatting.dayHeading($0.day) } ?? "Today")
                    .frame(minWidth: 82)
            }
            
            Button { navigator.newer() } label: { Label("Next Day", systemImage: "chevron.right") }
                .disabled(!navigator.canGoNewer)
                .help("Next day (⌘])")
        }
        .controlGroupStyle(.navigation)
        // On the group: a toolbar control group draws as one segmented
        // control, so a popover on one of its buttons never shows.
        .popover(isPresented: $showCalendar, arrowEdge: .bottom) {
            DayCalendar(selection: navigator.page?.day, days: navigator.daysWithItems) { day in
                showCalendar = false
                navigator.go(to: day)
            }
        }
    }
}

/// A graphical date picker limited to the days the feed has.
private struct DayCalendar: View {
    let selection: String?
    let days: Set<String>
    let onPick: (String) -> Void
    @State private var date = Date()

    var body: some View {
        let sorted = days.sorted()
        let first = sorted.first.flatMap(Formatting.day(fromKey:)) ?? .distantPast
        let last = sorted.last.flatMap(Formatting.day(fromKey:)) ?? .now
        VStack(alignment: .leading, spacing: 8) {
            DatePicker("Day", selection: $date, in: first...max(first, last), displayedComponents: .date)
                .datePickerStyle(.graphical)
                .labelsHidden()
                .environment(\.timeZone, Formatting.feedZone)
            HStack {
                Button("Today") { if let latest = sorted.last { onPick(latest) } }
                Spacer()
                Button("Go") { onPick(Formatting.dayKey(date)) }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(12)
        .frame(width: 260)
        .onAppear {
            if let selection, let day = Formatting.day(fromKey: selection) { date = day }
        }
        .onChange(of: date) { _, next in
            let key = Formatting.dayKey(next)
            if days.contains(key), key != selection { onPick(key) }
        }
    }
}
