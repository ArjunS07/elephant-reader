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
    private(set) var syncing = false
    /// Changes each time a page is loaded.
    private(set) var revision = 0

    private struct Day {
        /// As the server sent it.
        var page = Loaded<String, FeedPage>()
        /// Its rows, and those it lost to a change made here (an undo brings
        /// them back).
        var rows: [ItemRow] = []
    }

    /// Pages fetched this session, by "day|folder|order"; an empty day is
    /// the newest, until it says which that is.
    private var pages: [String: Day] = [:]
    /// The days laid out so far, oldest first. Grows by one at either end
    /// as you reach it, so the next swipe always has a page to show.
    private(set) var days: [String] = []
    @ObservationIgnored private var extending: Task<Void, Never>?
    @ObservationIgnored private var requests: [String: Task<FeedPage?, Never>] = [:]
    /// The day on screen, kept in step with the scroll view.
    var visible: String?

    init(library: Library, router: Router) {
        self.library = library
        self.router = router
    }

    var folder: String { router.place.feedFolder }

    func key(_ day: String) -> String { "\(day)|\(folder)|\(order.rawValue)" }
    func page(_ day: String) -> FeedPage? { pages[key(day)]?.page.value }
    /// The day's rows that belong in the feed now.
    func rows(_ day: String) -> [ItemRow] {
        pages[key(day)].map { library.changes.rows($0.rows, in: .feed, asked: $0.page.asked) } ?? []
    }
    /// What the day shows in place of rows; nil for the newest, before any
    /// day is laid out.
    func status(_ day: String?) -> ListStatus {
        let key = key(day ?? "")
        return pages[key]?.page.status(for: key, isEmpty: day.map { rows($0).isEmpty } ?? true) ?? .loading
    }
    var page: FeedPage? { visible.flatMap(page) }

    /// The newest day, and the older one on screen, are also kept on disk,
    /// so the app opens on them at once.
    private func diskKey(newest: Bool) -> String { "feed-\(folder)-\(order.rawValue)" + (newest ? "" : "-day") }

    /// The day to open on; nil for the newest.
    var opening: String? { visible ?? router.place.feedDay }

    /// Lays out the strip around the day you're on.
    func start() async { await start(at: opening) }

    /// Lays out the strip around a day (nil for the newest).
    func start(at day: String?) async {
        guard let first = await fetch(day) else { return }
        await layOut(first)
    }

    private func layOut(_ page: FeedPage) async {
        days = [page.day]
        visible = page.day
        await settle(on: page.day)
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
        if page.nextDay != nil, let asked = pages[key(day)]?.page.asked { ResponseCache.save(page, key: diskKey(newest: false), asked: asked) }
        moved()
        for neighbor in [page.prevDay, page.nextDay].compactMap({ $0 }) {
            _ = await fetch(neighbor)
        }
    }

    /// The strip scrolled. Its next days are laid out once it's still: a page
    /// added before the visible one in the middle of a swipe carries the
    /// swipe a day too far, while at rest the scroll view holds its place.
    func moved() {
        extending?.cancel()
        extending = Task {
            try? await Task.sleep(for: .milliseconds(150))
            if !Task.isCancelled { extend() }
        }
    }

    private func extend() {
        guard let page, days.contains(page.day) else { return }
        if let older = page.prevDay, !days.contains(older) { days.insert(older, at: 0) }
        if let newer = page.nextDay, !days.contains(newer) { days.append(newer) }
    }

    /// Starts a new strip at a far away day.
    func jump(to day: String) {
        days = [day]
        visible = day
    }

    /// A day's page from this session's pages, else the copy on disk while
    /// the server is asked again, else the server.
    @discardableResult
    func fetch(_ day: String?) async -> FeedPage? {
        if let day, let known = page(day) { return known }
        // The newest day first loads from disk, then always fresh.
        let first = !pages.keys.contains { $0.hasSuffix(key("")) && $0 != key("") }
        for newest in [true, false] where day != nil || (newest && first) {
            let file = diskKey(newest: newest)
            guard let saved = ResponseCache.load(FeedPage.self, key: file), day == nil || day == saved.day else { continue }
            store(saved, asked: ResponseCache.asked(key: file), saved: true)
            Task { await refresh(day) }
            return saved
        }
        return await request(day)
    }

    /// Asks the server for a day (nil for the newest). byUser: you asked for
    /// it, so a failure is worth interrupting for.
    private func request(_ day: String?, byUser: Bool = false) async -> FeedPage? {
        let key = key(day ?? "")
        // The strip and a day's own page both ask for the days around you.
        if !byUser, let going = requests[key] { return await going.value }
        let folder = folder, order = order
        let task = Task { await ask(day, folder: folder, order: order, byUser: byUser) }
        requests[key] = task
        let answer = await task.value
        if requests[key] == task { requests[key] = nil }
        return answer
    }

    private func ask(_ day: String?, folder: String, order: APIClient.FeedOrder, byUser: Bool) async -> FeedPage? {
        guard let client = library.client, folder == self.folder, order == self.order else { return nil }
        let key = key(day ?? "")
        pages[key, default: Day()].page.start(key)
        do {
            let asked = Date.now
            let next = try await client.feed(day: day, folder: folder, order: order)
            library.catalog.catchUp(client)
            // Another folder was picked meanwhile: this page isn't its.
            guard folder == self.folder, order == self.order else { return nil }
            if day == nil || day == next.latest { ResponseCache.save(next, key: diskKey(newest: true), asked: asked) }
            store(next, asked: asked)
            return next
        } catch is CancellationError {
            return nil
        } catch {
            pages[key, default: Day()].page.fail(error.localizedDescription, for: key)
            library.report(error, quietly: !byUser || status(day ?? visible).isFailed)
            return nil
        }
    }

    private func store(_ page: FeedPage, asked: Date, saved: Bool = false) {
        library.remember(page.items, asked: asked)
        let key = key(page.day)
        var day = pages[key] ?? Day()
        day.page.show(page, for: key, asked: asked, saved: saved)
        day.rows = library.changes.keeping(day.rows, in: page.items, asked: asked)
        pages[key] = day
        revision += 1
        if visible == page.day { router.setQueue(.feed, page.items) }
    }

    /// Fetches the day again, in place.
    func refresh(_ day: String?, byUser: Bool = false) async {
        guard let next = await request(day, byUser: byUser) else { return }
        if day == nil, !days.contains(next.day) {
            // A day began since the saved copy. Go to it, unless you're
            // already reading something from the old one.
            if router.current == nil { await layOut(next) } else { days.append(next.day) }
        }
        if let newer = next.nextDay, !days.contains(newer) { days.append(newer) }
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
        } catch {
            return library.report(error)
        }
        // What's on screen stays until the new page is here.
        guard let next = await request(nil, byUser: true) else { return }
        pages = pages.filter { $0.key == key(next.day) }
        await layOut(next)
    }

    func reset() {
        extending?.cancel()
        requests = [:]
        pages = [:]
        days = []
        visible = nil
    }
}

@MainActor
@Observable
final class LaterList {
    private let library: Library
    private let router: Router
    private static let name = "later"
    private var loaded = Loaded<String, [ItemRow]>()
    var revision: Int { loaded.revision }

    init(library: Library, router: Router) {
        self.library = library
        self.router = router
    }

    private var downloadedOnly: Bool { router.place.laterDownloadedOnly }

    /// Names the list for its scroll position; nil until it has loaded.
    var key: String? { loaded.answers(Self.name) ? (downloadedOnly ? "later|downloaded" : "later") : nil }

    /// Items leave and join the list as soon as they change.
    var visible: [ItemRow] {
        library.changes.rows(loaded.value ?? [], in: .later, asked: loaded.asked).filter { !downloadedOnly || library.downloads.contains($0.id) }
    }

    var status: ListStatus { loaded.status(for: Self.name, isEmpty: visible.isEmpty) }

    /// The system can clear the saved list, but not the downloads.
    private var downloadedRows: [ItemRow]? {
        library.downloads.ids.isEmpty ? nil : DownloadStore.shared.rows()
    }

    private func show(_ next: [ItemRow], asked: Date, saved: Bool = false) {
        library.remember(next, asked: asked)
        loaded.show(next, for: Self.name, asked: asked, saved: saved)
        queue()
    }

    /// Next Article follows the list as filtered.
    func queue() { router.setQueue(.later, visible) }

    func load(byUser: Bool = false) async {
        guard let client = library.client else { return }
        if loaded.value == nil {
            if let cached = ResponseCache.load([ItemRow].self, key: Self.name) {
                show(cached, asked: ResponseCache.asked(key: Self.name), saved: true)
            } else if let downloadedRows {
                show(downloadedRows, asked: .distantPast, saved: true)
            }
        }
        loaded.start(Self.name)
        do {
            let asked = Date.now
            let next = try await client.later()
            library.catalog.catchUp(client)
            ResponseCache.save(next, key: Self.name, asked: asked)
            show(next, asked: asked)
            library.downloads.sync(next, asked: asked)
        } catch is CancellationError {
        } catch {
            loaded.fail(error.localizedDescription, for: Self.name)
            library.report(error, quietly: !byUser || status.isFailed)
        }
    }

    func reset() { loaded = Loaded() }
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
    private var rows = Loaded<Request, [ItemRow]>()
    private var quotes = Loaded<Request, [HighlightGroup]>()
    var revision: Int { rows.revision + quotes.revision }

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
    var key: String? {
        let request = request
        return (request.scope == .highlights ? quotes.answers(request) : rows.answers(request)) ? request.key : nil
    }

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
    /// Read, unfavorited in Favorites, restored from Trash. Until a search
    /// answers, the last one's results stay.
    var visible: [ItemRow] {
        let request = request
        guard let fetched = rows.shown(for: request, standIn: { $0.scope == request.scope }) else { return [] }
        return library.changes.rows(fetched, in: list, asked: rows.asked, whole: request.query.isEmpty)
    }

    /// Until a color's own answer comes, the quotes here in that color.
    var groups: [HighlightGroup] {
        let request = request
        guard let fetched = quotes.shown(for: request, standIn: { _ in true }) else { return [] }
        return library.changes.groups(fetched, color: request.color, asked: quotes.asked, whole: request.query.isEmpty)
    }

    /// What the list's rows are called: quotes in Highlights, else items.
    var ids: [String] {
        request.scope == .highlights ? groups.flatMap(\.highlights).map(\.id) : visible.map(\.id)
    }

    var status: ListStatus {
        let request = request
        return request.scope == .highlights
            ? quotes.status(for: request, isEmpty: groups.isEmpty)
            : rows.status(for: request, isEmpty: visible.isEmpty)
    }

    private func show(_ next: [ItemRow], for request: Request, asked: Date, saved: Bool = false) {
        library.remember(next, asked: asked)
        rows.show(next, for: request, asked: asked, saved: saved)
        router.setQueue(.read, next)
    }

    private func show(_ next: [HighlightGroup], for request: Request, asked: Date, saved: Bool = false) {
        library.remember(next.map(\.row), asked: asked)
        quotes.show(next, for: request, asked: asked, saved: saved)
        router.setQueue(.read, next.map(\.row))
    }

    var symbol: String {
        if !request.query.isEmpty { return "magnifyingglass" }
        switch request.scope {
        case .read, .all: return "checkmark.circle"
        case .favorites: return "star"
        case .highlights: return "highlighter"
        case .trash: return "trash"
        }
    }

    /// The copy on disk, read off the main thread: it holds whole articles.
    private func saved<T: Decodable & Sendable>(_ type: T.Type, _ key: String) async -> T? {
        await Task.detached(priority: .userInitiated) { ResponseCache.load(type, key: key) }.value
    }

    func load(byUser: Bool = false) async {
        guard let client = library.client else { return }
        let current = request
        let file = key == nil ? current.key : nil
        rows.start(current)
        quotes.start(current)
        do {
            if current.scope == .highlights {
                // A color never picked before is in the list of them all.
                for file in [file, "highlights"].compactMap({ $0 }) where self.key == nil && current.key != nil {
                    guard let saved = await saved([HighlightGroup].self, file), current == request else { continue }
                    show(saved, for: current, asked: ResponseCache.asked(key: file), saved: true)
                }
                let asked = Date.now
                let next = try await client.highlights(query: current.query, color: current.color)
                if let key = current.key { ResponseCache.save(next, key: key, asked: asked) }
                if current == request { show(next, for: current, asked: asked) }
            } else {
                if let file, let saved = await saved([ItemRow].self, file), current == request {
                    show(saved, for: current, asked: ResponseCache.asked(key: file), saved: true)
                }
                let asked = Date.now
                let next = try await client.read(query: current.query, scope: current.scope.server)
                if let key = current.key { ResponseCache.save(next, key: key, asked: asked) }
                if current == request { show(next, for: current, asked: asked) }
            }
            library.catalog.catchUp(client)
        } catch is CancellationError {
        } catch {
            guard current == request else { return }
            if current.scope == .highlights {
                quotes.fail(error.localizedDescription, for: current)
            } else {
                rows.fail(error.localizedDescription, for: current)
            }
            library.report(error, quietly: !byUser || status.isFailed)
        }
    }

    func reset() {
        rows = Loaded()
        quotes = Loaded()
    }
}
