import Foundation
import Observation

/// What an app's Library does for its downloads.
@MainActor
public protocol DownloadsHost: AnyObject {
    /// Whether the item is in Later, as far as this device knows.
    func inLater(_ id: String) -> Bool?
    /// Whether the item changed here since a list was requested, which
    /// that list may not know yet.
    func movedHere(_ id: String, since asked: Date) -> Bool
    func remember(_ rows: [ItemRow], asked: Date)
    func report(_ error: Error)
    /// Downloading started: asks the system for time to finish. Calls
    /// expired if it runs out; the returned closure gives the time back.
    func holdAwake(_ expired: @escaping @MainActor () -> Void) -> @MainActor () -> Void
}

extension DownloadsHost {
    public func holdAwake(_ expired: @escaping @MainActor () -> Void) -> @MainActor () -> Void { {} }
}

/// The Later articles on this device, images included, and the queue that
/// fetches them. DownloadStore holds the files.
@MainActor
@Observable
public final class Downloads {
    public struct Pending: Equatable, Sendable {
        let id: String
        /// Asked for by name, rather than by the setting: it may use Low
        /// Data Mode's connection, and says so if it fails.
        let asked: Bool
    }

    public private(set) var ids = DownloadStore.shared.ids()
    /// Waiting to download, the one in flight first.
    public private(set) var queue: [Pending] = []

    /// Download everything in Later as it arrives. On by default: Later is
    /// what you meant to read, often somewhere without a connection.
    public var everything = AccountStore.defaults.object(forKey: "downloadsLater") as? Bool ?? true {
        didSet {
            AccountStore.defaults.set(everything, forKey: "downloadsLater")
            if everything {
                Task { await refresh() }
            } else {
                // Stop after the article in flight.
                queue = queue.enumerated().filter { $0.offset == 0 || $0.element.asked }.map(\.element)
            }
        }
    }

    @ObservationIgnored public weak var host: DownloadsHost?
    @ObservationIgnored private var worker: Task<Void, Never>?
    @ObservationIgnored private var refreshedAt = Date.distantPast
    /// When this device last saved something to Later, including a new page,
    /// which isn't a change to an item: a list requested before then doesn't
    /// know about it yet.
    @ObservationIgnored private var savedHere: [String: Date] = [:]

    public init() {}

    public func contains(_ id: String) -> Bool { ids.contains(id) }
    public func isWaiting(_ id: String) -> Bool { queue.contains { $0.id == id } }

    /// Whether Later's rows mark their downloads: only where they can
    /// differ, not when the setting has made them all the same.
    public func marks(_ rows: [ItemRow]) -> Bool {
        !everything || rows.contains { $0.item.readsInApp && !ids.contains($0.id) }
    }

    // MARK: Changes

    public func download(_ id: String) {
        guard !ids.contains(id), queue.first?.id != id else { return }
        queue.removeAll { $0.id == id }
        // Next, after the one in flight.
        queue.insert(Pending(id: id, asked: true), at: min(1, queue.count))
        start()
    }

    public func remove(_ id: String) {
        DownloadStore.shared.remove(id)
        ids.remove(id)
    }

    /// An item was just put in Later here.
    public func saved(_ id: String) {
        savedHere[id] = .now
        guard everything, !ids.contains(id), !isWaiting(id) else { return }
        queue.append(Pending(id: id, asked: false))
        start()
    }

    /// On signing out.
    public func clear() {
        worker?.cancel()
        queue = []
        DownloadStore.shared.clear()
        ids = []
    }

    /// Catches up with Later without its list being open: pages saved
    /// elsewhere since. Skipped if it ran less than `interval` seconds ago.
    public func refresh(every interval: TimeInterval = 0) async {
        let asked = Date.now
        guard everything, asked.timeIntervalSince(refreshedAt) >= interval,
              let client = APIClient.current, let rows = try? await client.later() else { return }
        ResponseCache.save(rows, key: "later", asked: asked)
        host?.remember(rows, asked: asked)
        sync(rows, asked: asked)
    }

    /// Matches the downloads to the server's Later list: what left it goes,
    /// and with the setting on, what joined it downloads. asked is when the
    /// list was requested.
    public func sync(_ rows: [ItemRow], asked: Date) {
        refreshedAt = asked
        let listed = Set(rows.map(\.id))
        for id in ids where !listed.contains(id) && host?.movedHere(id, since: asked) != true && (savedHere[id] ?? .distantPast) < asked { remove(id) }
        guard everything else { return }
        let next = rows.filter { $0.item.readsInApp && !ids.contains($0.id) && !isWaiting($0.id) }
        guard !next.isEmpty else { return }
        queue += next.map { Pending(id: $0.id, asked: false) }
        start()
    }

    // MARK: Queue

    /// One article at a time, so it never competes with what you're reading.
    private func start() {
        guard worker == nil else { return }
        worker = Task {
            let release = host?.holdAwake { [weak self] in self?.worker?.cancel() }
            defer {
                worker = nil
                release?()
            }
            while let next = queue.first {
                do {
                    guard let client = APIClient.current else { throw APIError.unauthorized }
                    try await fetch(next, client)
                    if queue.first == next { queue.removeFirst() }
                } catch {
                    // Offline or out of time: the next sync starts over. Any
                    // other failure is this article's own.
                    let stop = error is URLError || error is CancellationError || (error as? APIError)?.isOffline == true || (error as? APIError)?.status == 401
                    if stop { queue = [] } else if queue.first == next { queue.removeFirst() }
                    if next.asked { host?.report(error) }
                }
            }
        }
    }

    private func fetch(_ next: Pending, _ client: APIClient) async throws {
        // Read or removed while it waited.
        guard host?.inLater(next.id) != false else { return }
        let asked = Date.now
        let detail = try await client.item(next.id)
        // A Hacker News link whose page has no article opens on the web.
        guard detail.item.readsInApp, detail.item.kind != "hn" || detail.item.contentMarkdown?.isEmpty == false else { return }
        try await DownloadStore.shared.save(detail, asked: asked) { try await ImageFetcher.fetch($0, sparing: !next.asked) }
        // Signed out meanwhile.
        guard AccountStore.isConfigured else { return DownloadStore.shared.clear() }
        ids.insert(next.id)
    }
}
