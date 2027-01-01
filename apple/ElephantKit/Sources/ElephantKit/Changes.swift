import Foundation
import Observation
#if canImport(Network)
import Network
#endif

/// The reading state both Apple apps share: every change made here goes
/// through this, is saved on the device at once, and is sent to the server
/// when it can be. Being offline is not an error, only a wait. What the apps
/// show is always the server's copy with these changes on top (ChangeLog).
@MainActor
@Observable
public final class Changes {
    public typealias Send = @Sendable ([OutgoingChange]) async throws -> [ChangeResult]

    /// The newest state of every item seen.
    public private(set) var states: [String: ItemState] = [:]
    /// Changes when a highlight is added, edited or removed.
    public private(set) var highlightRevision = 0
    /// Items moved between lists here, and when the server took it.
    private var moved: [String: Date] = [:]

    /// A change the server refused, which is then taken back.
    @ObservationIgnored public var refused: @MainActor (Error) -> Void = { _ in }
    /// Sending started: asks the system for time to finish. Calls its
    /// argument if time runs out; the returned closure gives the time back.
    @ObservationIgnored public var holdAwake: @MainActor (@escaping @MainActor () -> Void) -> @MainActor () -> Void = { _ in {} }

    @ObservationIgnored private var log: ChangeLog
    /// Each item as the server last had it.
    @ObservationIgnored private var base: [String: (state: ItemState, asked: Date)] = [:]
    @ObservationIgnored private var rows: [String: ItemRow] = [:]
    @ObservationIgnored private var sending: Set<UUID> = []
    @ObservationIgnored private var worker: Task<Void, Never>?
    @ObservationIgnored private var retry: Task<Void, Never>?
    @ObservationIgnored private var failures = 0
    @ObservationIgnored private let file: URL
    @ObservationIgnored private let send: Send
    /// Writes in order, off the main thread: reading position saves while
    /// you scroll.
    @ObservationIgnored private let disk = DispatchQueue(label: "elephant.changes", qos: .utility)
    #if canImport(Network)
    @ObservationIgnored private let network = NWPathMonitor()
    #endif

    public nonisolated static let defaultFile = URL.applicationSupportDirectory.appending(path: "changes.json")

    /// watchesNetwork is off in tests, which say when the network is back.
    public init(file: URL = Changes.defaultFile, watchesNetwork: Bool = true, send: @escaping Send = { changes in
        guard let client = APIClient.current else { throw APIError.unauthorized }
        return try await client.send(changes)
    }) {
        self.file = file
        self.send = send
        log = (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(ChangeLog.self, from: $0) } ?? ChangeLog()
        for (id, item) in log.items {
            rows[id] = item.row
            base[id] = (item.row.state, item.asked)
            states[id] = log.state(id, from: item.row.state, asked: item.asked)
        }
        moved = log.moved
        #if canImport(Network)
        guard watchesNetwork else { return }
        // Back online: send what waited.
        network.pathUpdateHandler = { [weak self] path in
            guard path.status == .satisfied else { return }
            Task { @MainActor in self?.flush() }
        }
        network.start(queue: disk)
        #endif
    }

    /// On signing out, or in to another server.
    public func clear() {
        worker?.cancel()
        retry?.cancel()
        log = ChangeLog()
        states = [:]
        moved = [:]
        base = [:]
        rows = [:]
        highlightRevision += 1
        save()
    }

    // MARK: The server's copies

    /// Takes in rows from the server, or from a saved copy of its answer.
    /// asked is when they were requested, so an old copy never replaces a
    /// newer one and changes made since still apply.
    public func remember(_ items: [ItemRow], asked: Date) {
        for var row in items {
            if let known = base[row.id], known.asked > asked { continue }
            base[row.id] = (row.state, asked)
            // Lists don't show the article.
            row.item.contentMarkdown = nil
            row.item.plainText = ""
            rows[row.id] = row
            if log.items[row.id] != nil { log.items[row.id] = .init(row: row, asked: asked) }
            publish(row.id)
        }
    }

    public func row(_ id: String) -> ItemRow? { rows[id] }

    /// Whether the item moved between lists here since a list was requested,
    /// so that list may have it wrong.
    public func movedHere(_ id: String, since asked: Date) -> Bool { (moved[id] ?? .distantPast) > asked }

    private func publish(_ id: String) {
        guard let base = base[id] else { return }
        let next = log.state(id, from: base.state, asked: base.asked)
        // Every row and toolbar watches this, so it changes only when it must.
        if states[id] != next { states[id] = next }
    }

    // MARK: Lists

    /// The rows a list shows: those the server sent that still belong, and
    /// those moved into it here since. whole is false for a list that is
    /// only part of one (a search), where nothing can say what else matches.
    public func rows(_ fetched: [ItemRow], in list: Shelf.List, asked: Date, whole: Bool = true) -> [ItemRow] {
        var out = fetched.filter { list.contains(states[$0.id] ?? $0.state) }
        // Every item belongs in the feed, but on its own day and folder.
        guard whole, ![.feed, .search, .highlights].contains(list) else { return out }
        let listed = Set(fetched.map(\.id))
        let added = moved.compactMap { id, at -> (row: ItemRow, date: String)? in
            guard at > asked, !listed.contains(id), let row = rows[id], let state = states[id], list.contains(state) else { return nil }
            return (row, list.date(row, state))
        }
        for (row, date) in added.sorted(by: { ($0.date, $0.row.id) > ($1.date, $1.row.id) }) {
            let index = out.firstIndex { list.date($0, states[$0.id] ?? $0.state) < date } ?? out.endIndex
            out.insert(row, at: index)
        }
        return out
    }

    /// A list's new rows, with the ones it lost to a change made here kept
    /// in their place. They stay hidden while they don't belong, and undoing
    /// the change shows them again. For the feed and searches, whose other
    /// rows only the server can place.
    public func keeping(_ previous: [ItemRow], in next: [ItemRow], asked: Date) -> [ItemRow] {
        var out = next
        var listed = Set(next.map(\.id))
        var after: String?
        for row in previous {
            defer { after = row.id }
            guard !listed.contains(row.id), let state = states[row.id], moved[row.id] != nil,
                  state.isTrashed || movedHere(row.id, since: asked) else { continue }
            let index = after.flatMap { id in out.firstIndex { $0.id == id } }.map { $0 + 1 } ?? 0
            out.insert(row, at: index)
            listed.insert(row.id)
        }
        return out
    }

    // MARK: Highlights and preferences

    /// An article's highlights, from a copy requested at a time.
    public func highlights(_ item: String, from highlights: [Highlight], asked: Date) -> [Highlight] {
        _ = highlightRevision
        return log.highlights(item, from: highlights, asked: asked)
    }

    /// The highlights list: new ones join their article, or bring it to the
    /// top, and an article whose last highlight went leaves. whole is false
    /// for a search.
    public func groups(_ fetched: [HighlightGroup], color: String? = nil, asked: Date, whole: Bool = true) -> [HighlightGroup] {
        _ = highlightRevision
        var groups = fetched
        if whole {
            let listed = Set(fetched.map(\.id))
            for id in log.addedHighlights(since: asked).subtracting(listed) {
                guard let row = rows[id] else { continue }
                groups.append(HighlightGroup(item: row.item, source: row.source, state: row.state, highlightCount: row.highlightCount, highlights: [], highlightedAt: ""))
            }
        }
        for index in groups.indices {
            let before = groups[index].highlights
            var after = log.highlights(groups[index].id, from: before, asked: asked)
            if let color { after.removeAll { $0.color != color } }
            if !whole {
                let known = Set(before.map(\.id))
                after.removeAll { !known.contains($0.id) }
            }
            groups[index].highlights = after
            groups[index].highlightedAt = max(groups[index].highlightedAt, after.compactMap(\.createdAt).max() ?? "")
        }
        groups.removeAll { $0.highlights.isEmpty || states[$0.id]?.isTrashed == true }
        return groups.enumerated()
            .sorted { ($1.element.highlightedAt, $0.offset) < ($0.element.highlightedAt, $1.offset) }
            .map(\.element)
    }

    public func preferences(_ preferences: Preferences, asked: Date) -> Preferences {
        log.preferences(from: preferences, asked: asked)
    }

    // MARK: Changing

    /// Changes an item's state, and returns what would undo that, or nil if
    /// nothing changed. fallback is the state shown for an item not seen in
    /// a list yet.
    @discardableResult
    public func change(_ id: String, _ patch: StatePatch, from fallback: ItemState) -> StatePatch? {
        let before = states[id] ?? fallback
        let now = Date.now
        let after = patch.applied(to: before, at: Formatting.timestamp(now))
        let back = StatePatch(from: after, to: before)
        guard !back.isEmpty else { return nil }
        add(.state(itemId: id, patch: patch), item: id, fallback: fallback, at: now)
        if !patch.isProgress { moved[id] = .distantFuture }
        publish(id)
        return back
    }

    /// Saves the reading position. While reading, show is false: every list
    /// and toolbar on screen watches the shown state, and updating it
    /// mid-scroll made scrolling stutter. They catch up on closing.
    public func setProgress(_ id: String, _ value: Double, from fallback: ItemState, show: Bool) {
        let progress = min(1, max(0, value))
        let saved = base[id].map { log.state(id, from: $0.state, asked: $0.asked) } ?? fallback
        if abs(saved.readProgress - progress) >= 0.004 {
            add(.state(itemId: id, patch: StatePatch(readProgress: progress)), item: id, fallback: fallback, at: .now)
        }
        if show { publish(id) }
    }

    public func add(_ highlight: Highlight) {
        var highlight = highlight
        highlight.createdAt = highlight.createdAt ?? Formatting.timestamp()
        record(.addHighlight(highlight: highlight))
    }

    public func edit(_ highlight: Highlight, note: String? = nil, color: String? = nil) {
        record(.editHighlight(id: highlight.id, itemId: highlight.itemId, note: note, color: color))
    }

    public func remove(_ highlight: Highlight) {
        record(.removeHighlight(id: highlight.id, itemId: highlight.itemId))
    }

    private func record(_ change: Change) {
        add(change, at: .now)
        highlightRevision += 1
    }

    public func setPreferences(_ patch: [String: JSONValue]) {
        add(.preferences(patch: patch), at: .now)
    }

    private func add(_ change: Change, item: String? = nil, fallback: ItemState = .empty, at now: Date) {
        if let item {
            if base[item] == nil { base[item] = (fallback, .distantPast) }
            if let row = rows[item], let base = base[item], log.items[item] == nil { log.items[item] = .init(row: row, asked: base.asked) }
        }
        log.record(change, at: now, sending: sending)
        save()
        flush()
    }

    // MARK: Sending

    public var hasPending: Bool { !log.pending.isEmpty }

    /// Sends what is waiting, oldest first. Called on its own after every
    /// change and when the network returns; the apps call it on becoming
    /// active too.
    public func flush() {
        guard worker == nil, hasPending else { return }
        retry?.cancel()
        retry = nil
        worker = Task {
            let release = holdAwake { [weak self] in self?.worker?.cancel() }
            await sendPending()
            worker = nil
            release()
        }
    }

    /// Sends what is waiting and returns when that is done or has failed.
    public func flushed() async {
        flush()
        await worker?.value
    }

    private func sendPending() async {
        while !Task.isCancelled {
            let batch = Array(log.pending.prefix(100))
            guard !batch.isEmpty else { return }
            sending = Set(batch.map(\.id))
            defer { sending = [] }
            do {
                let results = try await send(batch.map { OutgoingChange(age: max(0, Date.now.timeIntervalSince($0.made)), change: $0.change) })
                try Task.checkCancellation()
                let now = Date.now
                for (entry, result) in zip(batch, results) { settle(entry, result, at: now) }
                log.prune(now: now)
                save()
                // The server stopped partway: the rest goes again later.
                if results.count < batch.count { throw APIError(status: 500, message: "") }
                failures = 0
            } catch {
                // Signed out: RootView asks to sign in, and the changes wait.
                if (error as? APIError)?.status == 401 { return refused(error) }
                if !(error is CancellationError) { retryLater() }
                return
            }
        }
    }

    private func settle(_ entry: ChangeLog.Entry, _ result: ChangeResult, at now: Date) {
        let taken = (200..<300).contains(result.status)
        if taken { log.settle(entry.id, at: now) } else { log.drop(entry.id) }
        switch entry.change {
        case .state(let id, let patch):
            if let state = result.state { base[id] = (state, now) }
            if let base = base[id], var item = log.items[id] {
                item.row.state = base.state
                item.asked = base.asked
                log.items[id] = item
            }
            if !patch.isProgress {
                let at = log.moved[id]
                if moved[id] != at { moved[id] = at }
            }
            if !patch.isProgress || !taken { publish(id) }
        case .addHighlight, .editHighlight, .removeHighlight:
            if !taken { highlightRevision += 1 }
        case .preferences: break
        }
        if !taken { refused(APIError(status: result.status, message: result.error ?? "")) }
    }

    /// Offline or the server is down. The network returning sends at once;
    /// this covers a server that was only asleep.
    private func retryLater() {
        failures += 1
        let wait = min(300, 5 * pow(2, Double(min(failures, 7) - 1)))
        retry = Task { [weak self] in
            try? await Task.sleep(for: .seconds(wait))
            guard !Task.isCancelled else { return }
            self?.retry = nil
            self?.flush()
        }
    }

    // MARK: Disk

    private func save() {
        let log = log
        disk.async { [file] in
            guard let data = try? JSONEncoder().encode(log) else { return }
            try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: file, options: .atomic)
        }
    }

    /// Waits for everything so far to be on disk.
    public func saved() { disk.sync {} }
}
