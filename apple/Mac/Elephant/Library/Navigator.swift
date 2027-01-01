import ElephantKit
import Observation
import SwiftUI

/// What the sidebar can show.
enum SidebarItem: Hashable, Codable {
    case feed(folder: String)
    case later
    case read
    case favorites
    case highlights
    case trash
    case sources

    static let inbox = SidebarItem.feed(folder: Folder.inboxID)

    var title: String {
        switch self {
        case .feed: return "Feed"
        case .later: return "Later"
        case .read: return "Read"
        case .favorites: return "Favorites"
        case .highlights: return "Highlights"
        case .trash: return "Trash"
        case .sources: return "Sources"
        }
    }

    var systemImage: String {
        switch self {
        case .feed(let folder): return folder == Folder.inboxID ? "tray" : "folder"
        case .later: return "bookmark"
        case .read: return "checkmark.circle"
        case .favorites: return "star"
        case .highlights: return "highlighter"
        case .trash: return "trash"
        case .sources: return "dot.radiowaves.up.forward"
        }
    }

    var isList: Bool { self != .sources }

    var readScope: APIClient.ReadScope? {
        switch self {
        case .read: return .read
        case .favorites: return .favorites
        case .trash: return .trash
        default: return nil
        }
    }
}

/// One window's navigation: the sidebar selection, the list it shows, and
/// the selected item. Each window has its own, so two windows can show two
/// lists; reading state is shared through `Library`.
@MainActor
@Observable
final class Navigator {
    let library: Library

    var sidebar: SidebarItem = .inbox {
        didSet {
            guard sidebar != oldValue else { return }
            selection = []
            search = ""
            day = nil
            rows = []
            rowsKey = nil
            fetchedGroups = []
            Task { await load() }
        }
    }
    /// Selected rows. One selected row shows in the reader; several allow
    /// batch actions from the menu.
    var selection: Set<String> = []
    /// The rows as fetched, when they were requested, and for what list.
    /// Changes made here since show on top (visibleRows).
    private(set) var rows: [ItemRow] = []
    private var asked = Date.distantPast
    private var rowsKey: String?
    private(set) var loading = false
    private(set) var error: String?

    // Feed
    /// The day shown, or nil for the newest.
    var day: String?
    private(set) var page: FeedPage?
    var order: APIClient.FeedOrder = APIClient.FeedOrder(rawValue: UserDefaults.standard.string(forKey: "feedOrder") ?? "") ?? .mixed {
        didSet {
            UserDefaults.standard.set(order.rawValue, forKey: "feedOrder")
            Task { await load() }
        }
    }

    // Read, Favorites, Trash
    var search = ""
    var readScope: APIClient.ReadScope = .read

    // Later
    var downloadedOnly = false

    // Highlights. The list's selection holds highlight ids, not item ids.
    private var fetchedGroups: [HighlightGroup] = []
    var highlightGroups: [HighlightGroup] {
        library.changes.groups(fetchedGroups, color: highlightColor, asked: asked, whole: search.isEmpty)
    }
    /// Only highlights of this color, or all of them.
    var highlightColor: String? {
        didSet { if highlightColor != oldValue { Task { await load() } } }
    }
    /// Asks the reader to open a highlight's note editor (Edit Note… in
    /// the highlights list).
    var noteRequest: String?

    /// The source selected in Sources.
    var sourceSelection: Set<String> = []

    /// Whether the window shows the reader full width, with no list.
    var focusMode = false

    private var requestID = 0

    init(library: Library) {
        self.library = library
    }

    // MARK: Selection

    var selectedID: String? { selection.count == 1 ? selection.first : nil }
    var selectedRow: ItemRow? {
        if sidebar == .highlights { return selectedHighlight.flatMap { group(for: $0.id)?.row } }
        return selectedID.flatMap(row)
    }

    /// Every listed highlight, in list order.
    var allHighlights: [Highlight] { highlightGroups.flatMap(\.highlights) }
    var selectedHighlight: Highlight? { selectedID.flatMap { id in allHighlights.first { $0.id == id } } }
    var selectedHighlights: [Highlight] { allHighlights.filter { selection.contains($0.id) } }
    func group(for highlightID: String) -> HighlightGroup? {
        highlightGroups.first { $0.highlights.contains { $0.id == highlightID } }
    }
    var selectedRows: [ItemRow] { rows(selection) }

    /// Rows by id, in list order. Includes one that has just left the list,
    /// which the reader keeps open.
    func rows(_ ids: Set<String>) -> [ItemRow] {
        let listed = visibleRows.filter { ids.contains($0.id) }
        let shown = Set(listed.map(\.id))
        return listed + rows.filter { ids.contains($0.id) && !shown.contains($0.id) }
    }
    private func row(_ id: String) -> ItemRow? { rows([id]).first }

    /// The list on screen. Read searching everything is a search, which
    /// only exists with a query.
    var list: Shelf.List? {
        switch sidebar {
        case .feed: return .feed
        case .later: return .later
        case .read: return readScope == .all && !search.isEmpty ? .search : .read
        case .favorites: return .favorites
        case .highlights: return .highlights
        case .trash: return .trash
        case .sources: return nil
        }
    }

    /// The rows the list shows: what left this list since it loaded (trashed,
    /// read from Later, unread in Read) drops out at once, and what joined it
    /// (an undo, or saved from another window) appears.
    var visibleRows: [ItemRow] {
        guard let list else { return [] }
        let filtered = list == .later && downloadedOnly
        return library.changes.rows(rows, in: list, asked: asked, whole: search.isEmpty)
            .filter { !filtered || library.downloads.contains($0.id) }
    }

    var marksDownloads: Bool { list == .later && !downloadedOnly && library.downloads.marks(visibleRows) }

    /// Mark All as Read is the feed's: elsewhere it does nothing or empties
    /// a list. Only while something visible is unread.
    var canMarkAllRead: Bool {
        guard case .feed = sidebar else { return false }
        return visibleRows.contains { Shelf.can(library.state(for: $0), .read) }
    }

    /// The row `offset` places from the selected one, in list order.
    func neighbor(_ offset: Int) -> ItemRow? {
        // j and k step through quotes there, not articles.
        if sidebar == .highlights { return nil }
        let list = visibleRows
        guard !list.isEmpty else { return nil }
        guard let id = selectedID, let index = list.firstIndex(where: { $0.id == id }) else {
            return offset > 0 ? list.first : nil
        }
        let next = index + offset
        return list.indices.contains(next) ? list[next] : nil
    }

    func step(_ offset: Int) {
        if sidebar == .highlights {
            let ids = allHighlights.map(\.id)
            guard let first = ids.first else { return }
            guard let id = selectedID, let index = ids.firstIndex(of: id) else {
                if offset > 0 { selection = [first] }
                return
            }
            if ids.indices.contains(index + offset) { selection = [ids[index + offset]] }
            return
        }
        if let row = neighbor(offset) { selection = [row.id] }
    }

    func select(id: String) { selection = [id] }

    // MARK: Highlights

    func recolor(_ highlights: [Highlight], _ color: String) {
        for highlight in highlights where highlight.color != color { library.changes.edit(highlight, color: color) }
    }

    func delete(_ highlights: [Highlight], undo: UndoManager?) {
        guard !highlights.isEmpty else { return }
        let ids = Set(highlights.map(\.id))
        // Select the quote after the last one removed, so ⌫ can repeat.
        let list = allHighlights.map(\.id)
        let after = list.lastIndex { ids.contains($0) }.flatMap { index in list[(index + 1)...].first { !ids.contains($0) } }
        library.remove(highlights, undo: undo)
        selection = after.map { [$0] } ?? []
    }

    /// The highlights as Markdown, grouped by article, for Copy and drags.
    func markdown(_ highlights: [Highlight]) -> String {
        let ids = Set(highlights.map(\.id))
        return highlightGroups.compactMap { group -> String? in
            let picked = group.highlights.filter { ids.contains($0.id) }
            return picked.isEmpty ? nil : group.markdown(picked)
        }
        .joined(separator: "\n\n")
    }

    // MARK: Days

    var title: String {
        switch sidebar {
        case .feed(let folder):
            if folder == Folder.inboxID { return "Feed" }
            return library.folders.first { $0.id == folder }?.name ?? "Feed"
        default: return sidebar.title
        }
    }

    var subtitle: String {
        switch sidebar {
        case .feed:
            // The date control already names the day.
            guard page != nil else { return "" }
            let count = visibleRows.count
            return "\(count) \(count == 1 ? "item" : "items")"
        case .sources:
            return "\(library.sources.count)"
        case .highlights:
            let count = allHighlights.count
            guard count > 0 else { return "" }
            let articles = highlightGroups.count
            return "\(count) in \(articles) \(articles == 1 ? "article" : "articles")"
        default:
            let count = visibleRows.count
            return count == 0 ? "" : "\(count) \(count == 1 ? "item" : "items")"
        }
    }

    var canGoOlder: Bool { page?.prevDay != nil }
    /// The feed's newest day is on screen, so Today has nowhere to go.
    var onNewestDay: Bool {
        guard case .feed = sidebar else { return false }
        return day == nil || page?.nextDay == nil
    }
    var canGoNewer: Bool { page?.nextDay != nil }

    func older() { if let previous = page?.prevDay { go(to: previous) } }
    func newer() { if let next = page?.nextDay { go(to: next) } }
    func newest() { go(to: nil) }

    func go(to day: String?) {
        guard case .feed = sidebar else {
            sidebar = .inbox
            return
        }
        self.day = day
        selection = []
        Task { await load() }
    }

    /// Days with items, for the calendar.
    var daysWithItems: Set<String> { Set(page?.counts.keys.map { $0 } ?? []) }

    // MARK: Loading

    private func cacheKey() -> String? {
        switch sidebar {
        case .feed(let folder): return "feed-\(folder)-\(day ?? "latest")-\(order.rawValue)"
        case .later: return "later"
        case .read, .favorites, .trash:
            return search.isEmpty ? "read-\(sidebar.readScope?.rawValue ?? "read")" : nil
        case .highlights: return search.isEmpty && highlightColor == nil ? "highlights" : nil
        case .sources: return nil
        }
    }

    /// Fetches the current list. Shows the cached copy first, so the window
    /// fills at once while a sleeping server wakes.
    func load() async {
        requestID += 1
        let id = requestID
        guard let client = library.client, sidebar.isList else { return }
        let key = cacheKey()
        if let key {
            switch sidebar {
            case .feed:
                if let cached = ResponseCache.load(FeedPage.self, key: key), page == nil || rows.isEmpty {
                    page = cached
                    show(cached.items, asked: ResponseCache.asked(key: key), key: key)
                }
            case .highlights:
                if fetchedGroups.isEmpty, let cached = ResponseCache.load([HighlightGroup].self, key: key) {
                    fetchedGroups = cached
                    show(cached.map(\.row), asked: ResponseCache.asked(key: key), key: key)
                }
            default:
                if rows.isEmpty, let cached = ResponseCache.load([ItemRow].self, key: key) {
                    show(cached, asked: ResponseCache.asked(key: key), key: key)
                }
                // The system can clear the saved list, but not the downloads.
                if rows.isEmpty, sidebar == .later { rows = DownloadStore.shared.rows() }
            }
        }
        loading = true
        error = nil
        defer { if id == requestID { loading = false } }
        let asked = Date.now
        do {
            switch sidebar {
            case .feed(let folder):
                let next = try await client.feed(day: day, folder: folder, order: order)
                guard id == requestID else { return }
                page = next
                show(next.items, asked: asked, key: key)
                if let key { ResponseCache.save(next, key: key, asked: asked) }
            case .later:
                let next = try await client.later()
                guard id == requestID else { return }
                show(next, asked: asked, key: key)
                library.downloads.sync(next, asked: asked)
                if let key { ResponseCache.save(next, key: key, asked: asked) }
            case .read, .favorites, .trash:
                let scope: APIClient.ReadScope = sidebar == .read ? readScope : (sidebar.readScope ?? .read)
                let next = try await client.read(query: search, scope: scope)
                guard id == requestID else { return }
                show(next, asked: asked, key: key ?? "\(scope.rawValue)?\(search)")
                if let key { ResponseCache.save(next, key: key, asked: asked) }
            case .highlights:
                let next = try await client.highlights(query: search, color: highlightColor)
                guard id == requestID else { return }
                fetchedGroups = next
                show(next.map(\.row), asked: asked, key: key)
                if let key { ResponseCache.save(next, key: key, asked: asked) }
                let ids = Set(allHighlights.map(\.id))
                selection = selection.filter { ids.contains($0) }
                return
            case .sources:
                break
            }
            // Keep the selection only for rows still in the list.
            selection = selection.filter { row($0) != nil }
        } catch is CancellationError {
        } catch {
            guard id == requestID else { return }
            if rows.isEmpty { self.error = error.localizedDescription } else { library.report(error) }
        }
    }

    private func show(_ next: [ItemRow], asked: Date, key: String?) {
        library.remember(next, asked: asked)
        // The same list again: a row this window trashed can still be undone.
        rows = key == rowsKey ? library.changes.keeping(rows, in: next, asked: asked) : next
        rowsKey = key
        self.asked = asked
    }
}
