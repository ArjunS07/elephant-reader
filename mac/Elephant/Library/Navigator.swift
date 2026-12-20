import ElephantKit
import Observation
import SwiftUI

/// What the sidebar can show.
enum SidebarItem: Hashable, Codable {
    case feed(folder: String)
    case later
    case read
    case favorites
    case trash
    case sources

    static let inbox = SidebarItem.feed(folder: Folder.inboxID)

    var title: String {
        switch self {
        case .feed: return "Feed"
        case .later: return "Later"
        case .read: return "Read"
        case .favorites: return "Favorites"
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
            Task { await load() }
        }
    }
    /// Selected rows. One selected row shows in the reader; several allow
    /// batch actions from the menu.
    var selection: Set<String> = []
    private(set) var rows: [ItemRow] = []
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
    var selectedRow: ItemRow? { selectedID.flatMap { id in rows.first { $0.id == id } } }
    var selectedRows: [ItemRow] { rows.filter { selection.contains($0.id) } }

    /// The rows the list shows: rows that left this list since it loaded
    /// (trashed, read from Later) drop out at once.
    var visibleRows: [ItemRow] {
        rows.filter { row in
            let state = library.state(for: row)
            switch sidebar {
            case .trash: return state.isTrashed
            case .later: return state.inLater && !state.isTrashed
            case .favorites: return state.isFavorite && !state.isTrashed
            default: return !state.isTrashed
            }
        }
    }

    /// The row `offset` places from the selected one, in list order.
    func neighbor(_ offset: Int) -> ItemRow? {
        let list = visibleRows
        guard !list.isEmpty else { return nil }
        guard let id = selectedID, let index = list.firstIndex(where: { $0.id == id }) else {
            return offset > 0 ? list.first : nil
        }
        let next = index + offset
        return list.indices.contains(next) ? list[next] : nil
    }

    func step(_ offset: Int) {
        if let row = neighbor(offset) { selection = [row.id] }
    }

    func select(id: String) { selection = [id] }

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
        default:
            let count = visibleRows.count
            return count == 0 ? "" : "\(count) \(count == 1 ? "item" : "items")"
        }
    }

    var canGoOlder: Bool { page?.prevDay != nil }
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
                    rows = cached.items
                }
            default:
                if rows.isEmpty, let cached = ResponseCache.load([ItemRow].self, key: key) { rows = cached }
            }
        }
        loading = true
        error = nil
        defer { if id == requestID { loading = false } }
        do {
            switch sidebar {
            case .feed(let folder):
                let next = try await client.feed(day: day, folder: folder, order: order)
                guard id == requestID else { return }
                page = next
                rows = next.items
                library.remember(next.items)
                if let key { ResponseCache.save(next, key: key) }
            case .later:
                let next = try await client.later()
                guard id == requestID else { return }
                rows = next
                library.remember(next)
                library.prefetch(next)
                if let key { ResponseCache.save(next, key: key) }
            case .read, .favorites, .trash:
                let scope: APIClient.ReadScope = sidebar == .read ? readScope : (sidebar.readScope ?? .read)
                let next = try await client.read(query: search, scope: scope)
                guard id == requestID else { return }
                rows = next
                library.remember(next)
                if let key { ResponseCache.save(next, key: key) }
            case .sources:
                break
            }
            // Keep the selection only for rows still in the list.
            selection = selection.filter { id in rows.contains { $0.id == id } }
        } catch is CancellationError {
        } catch {
            guard id == requestID else { return }
            if rows.isEmpty { self.error = error.localizedDescription } else { library.report(error) }
        }
    }
}
