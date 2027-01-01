import ElephantKit
import ElephantUI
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

/// Where a window is: what should be as you left it when you come back to a
/// section, or reopen the app.
struct Place: Codable, Equatable {
    struct Section: Codable, Equatable {
        /// nil follows the newest day.
        var day: String?
        var selection: Set<String> = []
    }

    var sidebar = SidebarItem.inbox
    /// Sections other than the one on screen keep theirs here too.
    var sections: [SidebarItem: Section] = [:]
    var downloadedOnly = false
    var highlightColor: String?
}

/// A place, and how far down each list is, on disk.
struct SavedPlace: Codable {
    var place: Place
    var scroll: ScrollAnchors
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
            if !restoring { sections[oldValue] = section }
            enter()
        }
    }
    /// Where the sections not on screen were left.
    private var sections: [SidebarItem: Place.Section] = [:]
    /// How far down each list is. Not observed: it changes as you scroll,
    /// and a list only reads it when it opens.
    @ObservationIgnored private var scroll = ScrollAnchors()
    @ObservationIgnored private var restoring = false
    @ObservationIgnored private var saving: Task<Void, Never>?
    /// Writes the place down for the next launch. The window sets it once
    /// it has put back the last one.
    @ObservationIgnored var save: ((SavedPlace) -> Void)?

    /// Selected rows. One selected row shows in the reader; several allow
    /// batch actions from the menu.
    var selection: Set<String> = []
    /// The list as fetched. Changes made here since show on top
    /// (visibleRows, highlightGroups).
    private var loaded = Loaded<Request, [ItemRow]>()
    /// What the list on screen asks the server for.
    private struct Request: Hashable {
        var sidebar: SidebarItem
        var day: String?
        var order = APIClient.FeedOrder.mixed
        var scope = APIClient.ReadScope.read
        var color: String?
        var search = ""
        /// Names the list on disk and for its scroll position. Searches have
        /// none.
        var key: String? {
            guard search.isEmpty else { return nil }
            switch sidebar {
            case .feed(let folder): return "feed-\(folder)-\(day ?? "latest")-\(order.rawValue)"
            case .later: return "later"
            case .read, .favorites, .trash: return "read-\(sidebar.readScope?.rawValue ?? "read")"
            case .highlights: return "highlights" + (color.map { "-\($0)" } ?? "")
            case .sources: return nil
            }
        }
    }
    private var request: Request {
        switch sidebar {
        case .feed: return Request(sidebar: sidebar, day: day, order: order)
        case .read: return Request(sidebar: sidebar, scope: readScope, search: search)
        case .favorites, .trash: return Request(sidebar: sidebar, search: search)
        case .highlights: return Request(sidebar: sidebar, color: highlightColor, search: search)
        case .later, .sources: return Request(sidebar: sidebar)
        }
    }

    /// The rows fetched for this list; until a search or a color answers,
    /// the same section's last ones.
    var rows: [ItemRow] {
        let request = request
        return loaded.shown(for: request, standIn: { $0.sidebar == request.sidebar && $0.day == request.day }) ?? []
    }
    private var asked: Date { loaded.asked }
    /// Names the list the rows belong to, for its scroll position; nil until
    /// they load, and for searches.
    var listKey: String? { loaded.answers(request) ? request.key : nil }
    /// Changes each time rows are loaded.
    var revision: Int { loaded.revision }
    var status: ListStatus {
        loaded.status(for: request, isEmpty: sidebar == .highlights ? highlightGroups.isEmpty : visibleRows.isEmpty)
    }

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
        let request = request
        guard loaded.shown(for: request, standIn: { $0.sidebar == request.sidebar }) != nil else { return [] }
        return library.changes.groups(fetchedGroups, color: highlightColor, asked: asked, whole: search.isEmpty)
    }
    /// Only highlights of this color, or all of them.
    var highlightColor: String? {
        didSet { if highlightColor != oldValue { Task { await load() } } }
    }
    /// Asks the reader to open a highlight's note editor (Edit Note… in
    /// the highlights list).
    var noteRequest: String?

    /// A row to scroll to: one selected by stepping or a link rather than
    /// by clicking it where it is.
    private(set) var reveal: Reveal?
    struct Reveal: Equatable {
        let id: String
        private let request = UUID()
        init(id: String) { self.id = id }
    }

    /// The source selected in Sources.
    var sourceSelection: Set<String> = []

    /// Whether the window shows the reader full width, with no list.
    var focusMode = false

    private var requestID = 0

    init(library: Library) {
        self.library = library
    }

    // MARK: Place

    private var section: Place.Section {
        // Kept by its date, the newest day would be an old one tomorrow.
        let newest = page?.day == day && page?.nextDay == nil
        return Place.Section(day: newest ? nil : day, selection: selection)
    }

    var place: Place {
        var all = sections
        all[sidebar] = section
        return Place(sidebar: sidebar, sections: all, downloadedOnly: downloadedOnly, highlightColor: highlightColor)
    }

    /// Goes back to a saved place. Opened by a link, the window stays where
    /// the link went and only the other sections return.
    func restore(_ saved: SavedPlace, staying: Bool) {
        sections = saved.place.sections
        scroll = saved.scroll
        guard !staying else { return }
        restoring = true
        defer { restoring = false }
        downloadedOnly = saved.place.downloadedOnly
        highlightColor = saved.place.highlightColor
        if sidebar == saved.place.sidebar { enter() } else { sidebar = saved.place.sidebar }
    }

    /// Opens the section the sidebar moved to, where it was left.
    private func enter() {
        let section = sections[sidebar] ?? .init()
        selection = section.selection
        day = section.day
        search = ""
        Task { await load() }
    }

    /// Once things settle, so nothing is written while a list scrolls.
    func setNeedsSave() {
        saving?.cancel()
        saving = Task {
            try? await Task.sleep(for: .milliseconds(500))
            if !Task.isCancelled { saveNow() }
        }
    }

    func saveNow() { save?(SavedPlace(place: place, scroll: scroll)) }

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
                if offset > 0 { select(id: first) }
                return
            }
            if ids.indices.contains(index + offset) { select(id: ids[index + offset]) }
            return
        }
        if let row = neighbor(offset) { select(id: row.id) }
    }

    func select(id: String) {
        selection = [id]
        reveal = Reveal(id: id)
    }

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
        if let after { select(id: after) } else { selection = [] }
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
            sections[.inbox] = .init(day: day)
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

    /// Fetches the current list. Shows the cached copy first, so the window
    /// fills at once while a sleeping server wakes.
    func load() async {
        requestID += 1
        let id = requestID
        guard let client = library.client, sidebar.isList else { return }
        let request = request
        if !loaded.answers(request) { showSaved(request) }
        loaded.start(request)
        let asked = Date.now
        do {
            switch request.sidebar {
            case .feed(let folder):
                let next = try await client.feed(day: request.day, folder: folder, order: request.order)
                guard id == requestID else { return }
                page = next
                show(next.items, for: request, asked: asked)
                if let key = request.key { ResponseCache.save(next, key: key, asked: asked) }
            case .later:
                let next = try await client.later()
                guard id == requestID else { return }
                show(next, for: request, asked: asked)
                library.downloads.sync(next, asked: asked)
                if let key = request.key { ResponseCache.save(next, key: key, asked: asked) }
            case .read, .favorites, .trash:
                let scope = request.sidebar == .read ? request.scope : (request.sidebar.readScope ?? .read)
                let next = try await client.read(query: request.search, scope: scope)
                guard id == requestID else { return }
                show(next, for: request, asked: asked)
                if let key = request.key { ResponseCache.save(next, key: key, asked: asked) }
            case .highlights:
                let next = try await client.highlights(query: request.search, color: request.color)
                guard id == requestID else { return }
                show(next, for: request, asked: asked)
                if let key = request.key { ResponseCache.save(next, key: key, asked: asked) }
                let ids = Set(allHighlights.map(\.id))
                selection = selection.filter { ids.contains($0) }
                library.catalog.catchUp(client)
                return
            case .sources:
                break
            }
            library.catalog.catchUp(client)
            // Keep the selection only for rows still in the list.
            selection = selection.filter { row($0) != nil }
        } catch is CancellationError {
        } catch {
            guard id == requestID else { return }
            loaded.fail(error.localizedDescription, for: request)
            // Refresh syncs too, which reports for both.
            library.report(error, quietly: true)
        }
    }

    private func showSaved(_ request: Request) {
        guard let key = request.key else { return }
        switch request.sidebar {
        case .feed:
            guard let saved = ResponseCache.load(FeedPage.self, key: key) else { return }
            page = saved
            show(saved.items, for: request, asked: ResponseCache.asked(key: key), saved: true)
        case .highlights:
            // A color never picked before is in the list of them all.
            for key in [key, "highlights"] {
                guard let saved = ResponseCache.load([HighlightGroup].self, key: key) else { continue }
                return show(saved, for: request, asked: ResponseCache.asked(key: key), saved: true)
            }
        default:
            if let saved = ResponseCache.load([ItemRow].self, key: key) {
                show(saved, for: request, asked: ResponseCache.asked(key: key), saved: true)
            } else if request.sidebar == .later, !library.downloads.ids.isEmpty {
                // The system can clear the saved list, but not the downloads.
                show(DownloadStore.shared.rows(), for: request, asked: .distantPast, saved: true)
            }
        }
    }

    private func show(_ next: [HighlightGroup], for request: Request, asked: Date, saved: Bool = false) {
        fetchedGroups = next
        show(next.map(\.row), for: request, asked: asked, saved: saved)
    }

    private func show(_ next: [ItemRow], for request: Request, asked: Date, saved: Bool = false) {
        library.remember(next, asked: asked)
        // The same list again: a row trashed here can still be undone.
        let rows = loaded.answers(request) ? library.changes.keeping(loaded.value ?? [], in: next, asked: asked) : next
        loaded.show(rows, for: request, asked: asked, saved: saved)
    }
}

extension Navigator: PlaceKeeper {
    func anchor(for list: String) -> ScrollAnchor? { scroll[list] }

    func remember(_ anchor: ScrollAnchor?, for list: String) {
        guard scroll[list] != anchor else { return }
        scroll[list] = anchor
        setNeedsSave()
    }
}
