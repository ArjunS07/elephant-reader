import ElephantKit
import Foundation
import Observation

/// What each list has loaded. Kept apart from the views that show them, so a
/// list is still there when its view comes back, and an article reopened at
/// launch has its next and previous before its list is ever on screen.
@MainActor
@Observable
final class Lists {
    let feed: FeedList
    let later: LaterList
    let read: ReadList

    init(library: Library, router: Router) {
        feed = FeedList(library: library, router: router)
        later = LaterList(library: library, router: router)
        read = ReadList(library: library, router: router)
    }

    func load(_ tab: AppTab) async {
        switch tab {
        case .feed: await feed.start()
        case .later: await later.load()
        case .read: await read.load()
        case .sources: break
        }
    }

    /// Signed out: nothing of the last account's stays.
    func reset() {
        feed.reset()
        later.reset()
        read.reset()
    }
}

/// The feed's days: a strip of them around the one on screen, and the pages
/// fetched this session.
@MainActor
@Observable
final class FeedList {
    private let library: Library
    private let router: Router

    /// Mixed or newest first, kept on this device like the web's choice.
    var order = APIClient.FeedOrder(rawValue: UserDefaults.standard.string(forKey: "feedOrder") ?? "") ?? .mixed {
        didSet { UserDefaults.standard.set(order.rawValue, forKey: "feedOrder") }
    }
    private(set) var loading = false
    private(set) var error: String?
    private(set) var syncing = false
    /// Changes each time a page is loaded.
    private(set) var revision = 0

    private struct Loaded {
        /// As the server sent it.
        var page: FeedPage
        var asked: Date
        /// Its rows, and those it lost to a change made here (an undo brings
        /// them back).
        var rows: [ItemRow]
    }

    /// Pages fetched this session, by "day|folder|order".
    private var pages: [String: Loaded] = [:]
    /// The days laid out so far, oldest first. Grows by one at either end
    /// as you reach it, so the next swipe always has a page to show.
    private(set) var days: [String] = []
    /// The day on screen, kept in step with the scroll view.
    var visible: String?

    init(library: Library, router: Router) {
        self.library = library
        self.router = router
    }

    var folder: String { router.place.feedFolder }

    func key(_ day: String) -> String { "\(day)|\(folder)|\(order.rawValue)" }
    func page(_ day: String) -> FeedPage? { pages[key(day)]?.page }
    /// The day's rows that belong in the feed now.
    func rows(_ day: String) -> [ItemRow] {
        pages[key(day)].map { library.changes.rows($0.rows, in: .feed, asked: $0.asked) } ?? []
    }
    var page: FeedPage? { visible.flatMap(page) }

    /// The newest day, and the older one on screen, are also kept on disk,
    /// so the app opens on them at once.
    private func diskKey(newest: Bool) -> String { "feed-\(folder)-\(order.rawValue)" + (newest ? "" : "-day") }

    /// Lays out the strip around the day you're on.
    func start() async { await start(at: visible ?? router.place.feedDay) }

    /// Lays out the strip around a day (nil for the newest).
    func start(at day: String?) async {
        loading = true
        defer { loading = false }
        guard let first = await fetch(day) else { return }
        days = [first.day]
        visible = first.day
        await settle(on: first.day)
    }

    /// Just the day on screen. A strip that comes back on screen with days
    /// before this one would open on the oldest.
    func recenter() {
        if let visible, days.count > 1 { days = [visible] }
    }

    /// A day came on screen: make it the reader's queue and lay out its
    /// neighbors, so the next swipe in either direction lands on a page.
    func settle(on day: String) async {
        guard let page = await fetch(day), visible == day else { return }
        router.setQueue(.feed, page.items)
        router.place.feedDay = page.nextDay == nil ? nil : page.day
        if page.nextDay != nil, let asked = pages[key(day)]?.asked { ResponseCache.save(page, key: diskKey(newest: false), asked: asked) }
        // Adding a page before the visible one keeps the visible one in
        // place: the scroll view holds its position by id.
        if let older = page.prevDay, !days.contains(older) { days.insert(older, at: 0) }
        if let newer = page.nextDay, !days.contains(newer) { days.append(newer) }
        for neighbor in [page.prevDay, page.nextDay].compactMap({ $0 }) {
            _ = await fetch(neighbor)
        }
    }

    /// Starts a new strip at a far away day.
    func jump(to day: String) {
        days = [day]
        visible = day
    }

    /// A day's page from this session's pages, else the server.
    @discardableResult
    func fetch(_ day: String?) async -> FeedPage? {
        if let day, let cached = page(day) { return cached }
        guard let client = library.client else { return nil }
        if pages.isEmpty, let cached = ResponseCache.load(FeedPage.self, key: diskKey(newest: day == nil)), day == nil || day == cached.day {
            store(cached, asked: ResponseCache.asked(key: diskKey(newest: day == nil)))
            Task { await refresh(day) }
            return cached
        }
        do {
            let asked = Date.now
            let next = try await client.feed(day: day, folder: folder, order: order)
            if day == nil { ResponseCache.save(next, key: diskKey(newest: true), asked: asked) }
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
        let rows = library.changes.keeping(pages[key(page.day)]?.rows ?? [], in: page.items, asked: asked)
        pages[key(page.day)] = Loaded(page: page, asked: asked, rows: rows)
        revision += 1
        if visible == page.day { router.setQueue(.feed, page.items) }
    }

    /// Pull to refresh: fetch the day again, in place.
    func refresh(_ day: String?) async {
        guard let client = library.client else { return }
        do {
            let asked = Date.now
            let next = try await client.feed(day: day, folder: folder, order: order)
            if day == nil || day == next.latest { ResponseCache.save(next, key: diskKey(newest: true), asked: asked) }
            store(next, asked: asked)
            if let newer = next.nextDay, !days.contains(newer) { days.append(newer) }
        } catch is CancellationError {
        } catch {
            library.report(error)
        }
    }

    func syncAll() async {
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

    func reset() {
        pages = [:]
        days = []
        visible = nil
        error = nil
    }
}

@MainActor
@Observable
final class LaterList {
    private let library: Library
    private let router: Router
    private var rows: [ItemRow] = []
    /// When the rows were requested. Changes made since show on top.
    private var asked = Date.distantPast
    private(set) var loaded = false
    private(set) var revision = 0

    init(library: Library, router: Router) {
        self.library = library
        self.router = router
    }

    private var downloadedOnly: Bool { router.place.laterDownloadedOnly }

    /// Names the list for its scroll position; nil until it has loaded.
    var key: String? { loaded ? (downloadedOnly ? "later|downloaded" : "later") : nil }

    /// Items leave and join the list as soon as they change.
    var visible: [ItemRow] {
        library.changes.rows(rows, in: .later, asked: asked).filter { !downloadedOnly || library.downloads.contains($0.id) }
    }

    /// The system can clear the saved list, but not the downloads.
    private var downloadedRows: [ItemRow]? {
        library.downloads.ids.isEmpty ? nil : DownloadStore.shared.rows()
    }

    private func show(_ next: [ItemRow], asked: Date) {
        library.remember(next, asked: asked)
        rows = next
        self.asked = asked
        queue()
        loaded = true
        revision += 1
    }

    /// Next Article follows the list as filtered.
    func queue() { router.setQueue(.later, visible) }

    func load() async {
        guard let client = library.client else { return }
        if !loaded {
            if let cached = ResponseCache.load([ItemRow].self, key: "later") {
                show(cached, asked: ResponseCache.asked(key: "later"))
            } else if let downloadedRows {
                show(downloadedRows, asked: .distantPast)
            }
        }
        do {
            let asked = Date.now
            let next = try await client.later()
            ResponseCache.save(next, key: "later", asked: asked)
            show(next, asked: asked)
            library.downloads.sync(next, asked: asked)
        } catch {
            loaded = true
            library.report(error)
        }
    }

    func reset() {
        rows = []
        loaded = false
    }
}

@MainActor
@Observable
final class ReadList {
    /// The server's read scopes, plus Highlights, which lists quotes rather
    /// than items.
    enum Scope: String, Hashable, Codable {
        case read, all, favorites, highlights, trash
        var server: APIClient.ReadScope { APIClient.ReadScope(rawValue: rawValue) ?? .read }
    }

    /// What a load asks for.
    struct Request: Hashable {
        var scope: Scope
        var color: String?
        var query: String
        /// Names the list on disk and for its scroll position. Searches have
        /// none.
        var key: String? {
            guard query.isEmpty else { return nil }
            return scope == .highlights ? "highlights" + (color.map { "-\($0)" } ?? "") : "read-\(scope.rawValue)"
        }
    }

    private let library: Library
    private let router: Router
    private var rows: [ItemRow] = []
    private var rowsAsked = Date.distantPast
    private var fetchedGroups: [HighlightGroup] = []
    private var groupsAsked = Date.distantPast
    /// The request the rows answer, and the one that last finished, rows or
    /// not.
    private var shown: Request?
    private var finished: Request?
    private(set) var revision = 0

    init(library: Library, router: Router) {
        self.library = library
        self.router = router
    }

    var request: Request {
        let place = router.place
        return Request(scope: place.readScope, color: place.readScope == .highlights ? place.highlightColor : nil, query: place.readQuery)
    }

    /// Names the list for its scroll position; nil while another's rows are
    /// still showing.
    var key: String? { shown == request ? request.key : nil }
    /// Whether an empty list really is empty.
    var loaded: Bool { finished == request }

    /// The list the scope shows. Everything is a search, so it needs a query.
    var list: Shelf.List {
        switch request.scope {
        case .read: return .read
        case .all: return request.query.isEmpty ? .read : .search
        case .favorites: return .favorites
        case .highlights: return .highlights
        case .trash: return .trash
        }
    }

    /// Rows leave and join the list as soon as they change: marked unread in
    /// Read, unfavorited in Favorites, restored from Trash.
    var visible: [ItemRow] {
        library.changes.rows(rows, in: list, asked: rowsAsked, whole: request.query.isEmpty)
    }

    var groups: [HighlightGroup] {
        library.changes.groups(fetchedGroups, color: request.color, asked: groupsAsked, whole: request.query.isEmpty)
    }

    /// What the list's rows are called: quotes in Highlights, else items.
    var ids: [String] {
        request.scope == .highlights ? groups.flatMap(\.highlights).map(\.id) : visible.map(\.id)
    }

    var isEmpty: Bool { request.scope == .highlights ? groups.isEmpty : visible.isEmpty }

    private func show(_ next: [ItemRow], for request: Request, asked: Date) {
        library.remember(next, asked: asked)
        rows = next
        rowsAsked = asked
        finish(next, request)
    }

    private func show(_ next: [HighlightGroup], for request: Request, asked: Date) {
        library.remember(next.map(\.row), asked: asked)
        fetchedGroups = next
        groupsAsked = asked
        finish(next.map(\.row), request)
    }

    private func finish(_ rows: [ItemRow], _ request: Request) {
        router.setQueue(.read, rows)
        shown = request
        finished = request
        revision += 1
    }

    /// The copy on disk, read off the main thread: it holds whole articles.
    private func saved<T: Decodable & Sendable>(_ type: T.Type, _ key: String) async -> T? {
        await Task.detached(priority: .userInitiated) { ResponseCache.load(type, key: key) }.value
    }

    func load() async {
        guard let client = library.client else { return }
        let current = request
        let cached = shown == current ? nil : current.key
        do {
            if current.scope == .highlights {
                if let cached, let saved = await saved([HighlightGroup].self, cached), current == request {
                    show(saved, for: current, asked: ResponseCache.asked(key: cached))
                }
                let asked = Date.now
                let next = try await client.highlights(query: current.query, color: current.color)
                if let key = current.key { ResponseCache.save(next, key: key, asked: asked) }
                if current == request { show(next, for: current, asked: asked) }
            } else {
                if let cached, let saved = await saved([ItemRow].self, cached), current == request {
                    show(saved, for: current, asked: ResponseCache.asked(key: cached))
                }
                let asked = Date.now
                let next = try await client.read(query: current.query, scope: current.scope.server)
                if let key = current.key { ResponseCache.save(next, key: key, asked: asked) }
                if current == request { show(next, for: current, asked: asked) }
            }
        } catch {
            guard current == request else { return }
            finished = current
            library.report(error)
        }
    }

    func reset() {
        rows = []
        fetchedGroups = []
        shown = nil
        finished = nil
    }
}
