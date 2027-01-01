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

/// The feed's days: a strip of them all, the one on screen, and the pages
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

    /// Pages fetched this session, by "day|folder|order".
    private var pages: [String: FeedPage] = [:]
    /// Every day with items, oldest first.
    private(set) var days: [String] = []
    /// The strip's identity: changes when it has to open at its day afresh.
    private(set) var strip = 0
    /// The day on screen, kept in step with the scroll view.
    var visible: String?

    init(library: Library, router: Router) {
        self.library = library
        self.router = router
    }

    var folder: String { router.place.feedFolder }

    func key(_ day: String) -> String { "\(day)|\(folder)|\(order.rawValue)" }
    func page(_ day: String) -> FeedPage? { pages[key(day)] }
    var page: FeedPage? { visible.flatMap(page) }

    /// The newest day, and the older one on screen, are also kept on disk,
    /// so the app opens on them at once.
    private func diskKey(newest: Bool) -> String { "feed-\(folder)-\(order.rawValue)" + (newest ? "" : "-day") }

    /// Opens the day you're on.
    func start() async { await start(at: visible ?? router.place.feedDay) }

    /// Opens a day (nil for the newest).
    func start(at day: String?) async {
        loading = true
        defer { loading = false }
        guard let first = await fetch(day) else { return }
        layOut(first)
        visible = first.day
        await settle(on: first.day)
    }

    /// Every day is in the strip from the start, loaded or not, so the ones
    /// before the day on screen never arrive later and push it along: the
    /// scroll view keeps its distance, not its page. When the days do change
    /// other than at the end (another folder), the strip is made anew.
    private func layOut(_ page: FeedPage) {
        let next = Set(page.counts.keys).union([page.day, visible ?? page.day]).sorted()
        guard next != days else { return }
        if days.isEmpty || !next.starts(with: days) { strip += 1 }
        days = next
    }

    /// A day came on screen: make it the reader's queue and load its
    /// neighbors, so the next swipe in either direction lands on a page.
    func settle(on day: String) async {
        guard let page = await fetch(day), visible == day else { return }
        router.setQueue(.feed, page.items)
        router.place.feedDay = page.nextDay == nil ? nil : page.day
        if page.nextDay != nil { ResponseCache.save(page, key: diskKey(newest: false)) }
        layOut(page)
        for neighbor in [page.prevDay, page.nextDay].compactMap({ $0 }) {
            _ = await fetch(neighbor)
        }
    }

    /// Goes straight to a far away day, which may have no items.
    func jump(to day: String) {
        if !days.contains(day) {
            days = (days + [day]).sorted()
            strip += 1
        }
        visible = day
    }

    /// A day's page from this session's pages, else the server.
    @discardableResult
    func fetch(_ day: String?) async -> FeedPage? {
        if let day, let cached = page(day) { return cached }
        guard let client = library.client else { return nil }
        if pages.isEmpty, let cached = ResponseCache.load(FeedPage.self, key: diskKey(newest: day == nil)), day == nil || day == cached.day {
            store(cached)
            Task { await refresh(day) }
            return cached
        }
        do {
            let next = try await client.feed(day: day, folder: folder, order: order)
            if day == nil { ResponseCache.save(next, key: diskKey(newest: true)) }
            store(next)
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

    private func store(_ page: FeedPage) {
        library.remember(page.items)
        pages[key(page.day)] = page
        revision += 1
        if visible == page.day { router.setQueue(.feed, page.items) }
    }

    /// Pull to refresh: fetch the day again, in place.
    func refresh(_ day: String?) async {
        guard let client = library.client else { return }
        do {
            let next = try await client.feed(day: day, folder: folder, order: order)
            if day == nil || day == next.latest { ResponseCache.save(next, key: diskKey(newest: true)) }
            store(next)
            layOut(next)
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
    private(set) var loaded = false
    private(set) var revision = 0

    init(library: Library, router: Router) {
        self.library = library
        self.router = router
    }

    private var downloadedOnly: Bool { router.place.laterDownloadedOnly }

    /// Names the list for its scroll position; nil until it has loaded.
    var key: String? { loaded ? (downloadedOnly ? "later|downloaded" : "later") : nil }

    /// Items leave the list as soon as they no longer belong in it.
    var visible: [ItemRow] {
        rows.filter { Shelf.List.later.contains(library.state(for: $0)) && (!downloadedOnly || library.downloads.contains($0.id)) }
    }

    /// The system can clear the saved list, but not the downloads.
    private var downloadedRows: [ItemRow]? {
        library.downloads.ids.isEmpty ? nil : DownloadStore.shared.rows()
    }

    private func show(_ next: [ItemRow]) {
        library.remember(next)
        rows = next
        queue()
        loaded = true
        revision += 1
    }

    /// Next Article follows the list as filtered.
    func queue() { router.setQueue(.later, visible) }

    func load() async {
        guard let client = library.client else { return }
        if !loaded, let cached = ResponseCache.load([ItemRow].self, key: "later") ?? downloadedRows { show(cached) }
        do {
            let asked = Date.now
            let next = try await client.later()
            ResponseCache.save(next, key: "later")
            show(next)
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
    var groups: [HighlightGroup] = []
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

    /// Rows leave the list as soon as they no longer belong in it: marked
    /// unread in Read, unfavorited in Favorites, restored from Trash.
    var visible: [ItemRow] {
        let list = list
        return rows.filter { list.contains(library.state(for: $0)) }
    }

    /// What the list's rows are called: quotes in Highlights, else items.
    var ids: [String] {
        request.scope == .highlights ? groups.flatMap(\.highlights).map(\.id) : visible.map(\.id)
    }

    var isEmpty: Bool { request.scope == .highlights ? groups.isEmpty : visible.isEmpty }

    private func show(_ next: [ItemRow], for asked: Request) {
        library.remember(next)
        rows = next
        finish(next, asked)
    }

    private func show(_ next: [HighlightGroup], for asked: Request) {
        groups = next
        finish(next.map(\.row), asked)
    }

    private func finish(_ rows: [ItemRow], _ asked: Request) {
        router.setQueue(.read, rows)
        shown = asked
        finished = asked
        revision += 1
    }

    /// The copy on disk, read off the main thread: it holds whole articles.
    private func saved<T: Decodable & Sendable>(_ type: T.Type, _ key: String) async -> T? {
        await Task.detached(priority: .userInitiated) { ResponseCache.load(type, key: key) }.value
    }

    func load() async {
        guard let client = library.client else { return }
        let asked = request
        let cached = shown == asked ? nil : asked.key
        do {
            if asked.scope == .highlights {
                if let cached, let saved = await saved([HighlightGroup].self, cached), asked == request { show(saved, for: asked) }
                let next = try await client.highlights(query: asked.query, color: asked.color)
                if let key = asked.key { ResponseCache.save(next, key: key) }
                if asked == request { show(next, for: asked) }
            } else {
                if let cached, let saved = await saved([ItemRow].self, cached), asked == request { show(saved, for: asked) }
                let next = try await client.read(query: asked.query, scope: asked.scope.server)
                if let key = asked.key { ResponseCache.save(next, key: key) }
                if asked == request { show(next, for: asked) }
            }
        } catch {
            guard asked == request else { return }
            finished = asked
            library.report(error)
        }
    }

    func reset() {
        rows = []
        groups = []
        shown = nil
        finished = nil
    }
}
