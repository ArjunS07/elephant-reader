import AppKit
import ElephantKit
import Observation
import SwiftUI

/// App-wide reading state, shared by every window, like src/lib/store.ts.
/// Lists keep the rows they fetched; this holds the newest state for each
/// item so a change made in one place (a list, the reader, another window)
/// shows everywhere at once. Changes are optimistic, roll back if the server
/// refuses them, and register with the window's undo manager so ⌘Z puts
/// them back.
@MainActor
@Observable
final class Library {
    private(set) var states: [String: ItemState] = [:]
    private var pending: [String: Int] = [:]

    var preferences: Preferences = {
        var prefs = Preferences.standard
        if let data = UserDefaults.standard.data(forKey: "preferences"),
           let saved = try? JSONDecoder().decode(Preferences.self, from: data) { prefs = saved }
        return prefs
    }()
    var sources: [Source] = []
    var folders: [Folder] = []
    var signedIn = AccountStore.isConfigured
    var lastError: String?

    /// Bumped when something changed on the server (a sync finished, a
    /// source was added), so open lists fetch again.
    private(set) var refreshGeneration = 0
    /// Bumped when a highlight is made, changed or removed anywhere, so the
    /// highlights list and open readers fetch again.
    private(set) var highlightRevision = 0
    private(set) var sync: SyncStatus?
    var isSyncing: Bool { sync?.running == true }

    /// Whether macOS is in dark mode, for the Auto theme.
    var systemDark = Library.systemIsDark

    var palette: Palette { Palette.named(preferences.theme, systemDark: systemDark) }
    var client: APIClient? { APIClient.current }

    static var systemIsDark: Bool {
        NSApp?.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    }

    // MARK: Session

    func signIn(server: URL, token: String) async throws {
        let client = APIClient(server: server, token: token)
        let status = try await client.checkConnection()
        if status.authRequired && !status.authenticated { throw APIError.unauthorized }
        AccountStore.server = server
        AccountStore.token = token
        signedIn = true
        await refreshAccount()
    }

    func signOut() {
        AccountStore.token = nil
        ResponseCache.clear()
        states = [:]
        sources = []
        folders = []
        signedIn = false
    }

    /// Preferences, sources and folders: what every window needs.
    func refreshAccount() async {
        guard let client else { return }
        async let prefs = try? client.preferences()
        async let sourceList = try? client.sources()
        async let folderList = try? client.folders()
        if let prefs = await prefs { apply(prefs) }
        if let list = await sourceList { sources = list }
        if let list = await folderList { folders = list.sorted { ($0.isInbox ? -1 : $0.position) < ($1.isInbox ? -1 : $1.position) } }
    }

    func reloadSources() async {
        guard let client else { return }
        do { sources = try await client.sources() } catch { report(error) }
    }

    func setNeedsRefresh() { refreshGeneration += 1 }
    func highlightsChanged() { highlightRevision += 1 }

    // MARK: Preferences

    /// Applies at once and saves to the server, so the web app and the
    /// phone pick the change up too.
    func setPreference<Value>(_ key: WritableKeyPath<Preferences, Value>, _ value: Value, server name: String, json: JSONValue) {
        preferences[keyPath: key] = value
        persistLocally()
        guard let client else { return }
        Task {
            do { apply(try await client.patchPreferences([name: json])) } catch { report(error) }
        }
    }

    func setTheme(_ theme: String) { setPreference(\.theme, theme, server: "theme", json: .string(theme)) }
    func setFont(_ font: String) { setPreference(\.fontFamily, font, server: "fontFamily", json: .string(font)) }
    func setColumnWidth(_ width: String) { setPreference(\.columnWidth, width, server: "columnWidth", json: .string(width)) }
    func setFontSize(_ size: Double) {
        let clamped = min(Preferences.fontSizeRange.upperBound, max(Preferences.fontSizeRange.lowerBound, size.rounded()))
        setPreference(\.fontSize, clamped, server: "fontSize", json: .number(clamped))
    }
    func setLineHeight(_ value: Double) {
        let clamped = min(Preferences.lineHeightRange.upperBound, max(Preferences.lineHeightRange.lowerBound, (value * 20).rounded() / 20))
        setPreference(\.lineHeight, clamped, server: "lineHeight", json: .number(clamped))
    }
    func setLetterSpacing(_ value: Double) {
        let clamped = min(Preferences.letterSpacingRange.upperBound, max(Preferences.letterSpacingRange.lowerBound, (value * 100).rounded() / 100))
        setPreference(\.letterSpacing, clamped, server: "letterSpacing", json: .number(clamped))
    }

    private func apply(_ prefs: Preferences) {
        preferences = prefs
        persistLocally()
    }

    /// The window opens in the last theme instead of flashing the default.
    private func persistLocally() {
        if let data = try? JSONEncoder().encode(preferences) { UserDefaults.standard.set(data, forKey: "preferences") }
    }

    // MARK: Item state

    func state(for row: ItemRow) -> ItemState { states[row.id] ?? row.state }
    func state(id: String, fallback: ItemState) -> ItemState { states[id] ?? fallback }

    /// Takes server state from a fresh list, except for items with a change
    /// still in flight.
    func remember(_ rows: [ItemRow]) {
        for row in rows where pending[row.id] == nil { states[row.id] = row.state }
    }

    func remember(id: String, state: ItemState) {
        if pending[id] == nil { states[id] = state }
    }

    /// Moves an item to `target`, sending only the fields that differ. Undo
    /// moves it back the same way, and redo forward again.
    func transition(_ id: String, from fallback: ItemState, to target: ItemState, action: String, undo: UndoManager?, quiet: Bool = false) {
        let previous = states[id] ?? fallback
        let patch = Self.patch(from: previous, to: target)
        guard patch.hasChanges else { return }
        withAnimation(.snappy(duration: 0.2)) { states[id] = target }
        pending[id, default: 0] += 1
        if let undo {
            undo.registerUndo(withTarget: self) { library in
                library.transition(id, from: target, to: previous, action: action, undo: undo)
            }
            undo.setActionName(action)
        }
        Task {
            defer {
                pending[id, default: 1] -= 1
                if pending[id] == 0 { pending[id] = nil }
            }
            do {
                guard let client else { throw APIError.unauthorized }
                let stored = try await client.patchState(id, patch.body)
                if pending[id] == 1 { states[id] = stored }
            } catch {
                states[id] = previous
                if !quiet { report(error) }
            }
        }
    }

    private struct Patch {
        var body = APIClient.StatePatch()
        var hasChanges = false
    }

    private static func patch(from old: ItemState, to new: ItemState) -> Patch {
        var patch = Patch()
        if old.inLater != new.inLater { patch.body.inLater = new.inLater; patch.hasChanges = true }
        if old.readAt != new.readAt { patch.body.readAt = .some(new.readAt); patch.hasChanges = true }
        if old.isFavorite != new.isFavorite { patch.body.favorite = new.isFavorite; patch.hasChanges = true }
        if old.isTrashed != new.isTrashed { patch.body.trash = new.isTrashed; patch.hasChanges = true }
        if abs(old.readProgress - new.readProgress) >= 0.004 { patch.body.readProgress = new.readProgress; patch.hasChanges = true }
        return patch
    }

    private func current(_ id: String, _ fallback: ItemState) -> ItemState { states[id] ?? fallback }

    // Read and Later are exclusive; the server enforces the same rule.
    func markRead(_ row: ItemRow, undo: UndoManager?) {
        var next = state(for: row)
        guard !next.isRead else { return }
        next.readAt = Formatting.timestamp()
        next.inLater = false
        next.savedAt = nil
        transition(row.id, from: row.state, to: next, action: "Mark as Read", undo: undo)
    }

    func markUnread(_ row: ItemRow, undo: UndoManager?) {
        var next = state(for: row)
        next.readAt = nil
        transition(row.id, from: row.state, to: next, action: "Mark as Unread", undo: undo)
    }

    func toggleRead(_ row: ItemRow, undo: UndoManager?) {
        state(for: row).isRead ? markUnread(row, undo: undo) : markRead(row, undo: undo)
    }

    /// Saving to Later also takes an item out of the trash, as on the server.
    func saveLater(_ row: ItemRow, undo: UndoManager?) {
        var next = state(for: row)
        next.inLater = true
        next.savedAt = next.savedAt ?? Formatting.timestamp()
        next.readAt = nil
        next.trashedAt = nil
        transition(row.id, from: row.state, to: next, action: "Read Later", undo: undo)
    }

    func removeLater(_ row: ItemRow, undo: UndoManager?) {
        var next = state(for: row)
        next.inLater = false
        next.savedAt = nil
        transition(row.id, from: row.state, to: next, action: "Remove from Later", undo: undo)
    }

    func toggleLater(_ row: ItemRow, undo: UndoManager?) {
        state(for: row).inLater ? removeLater(row, undo: undo) : saveLater(row, undo: undo)
    }

    func toggleFavorite(_ row: ItemRow, undo: UndoManager?) {
        var next = state(for: row)
        let favorite = !next.isFavorite
        next.favoritedAt = favorite ? Formatting.timestamp() : nil
        transition(row.id, from: row.state, to: next, action: favorite ? "Favorite" : "Unfavorite", undo: undo)
    }

    /// Hides the item everywhere but Trash. The rest of its state stays, so
    /// restoring puts it back where it was, Later included.
    func trash(_ row: ItemRow, undo: UndoManager?) {
        var next = state(for: row)
        next.trashedAt = Formatting.timestamp()
        transition(row.id, from: row.state, to: next, action: "Move to Trash", undo: undo)
    }

    func restore(_ row: ItemRow, undo: UndoManager?) {
        var next = state(for: row)
        next.trashedAt = nil
        transition(row.id, from: row.state, to: next, action: "Restore", undo: undo)
    }

    /// Reading position, saved quietly: offline, each save would otherwise
    /// show an error.
    func setProgress(_ id: String, _ value: Double, from fallback: ItemState) {
        let progress = min(1, max(0, value))
        var next = current(id, fallback)
        guard abs(next.readProgress - progress) >= 0.004 else { return }
        next.readProgress = progress
        transition(id, from: fallback, to: next, action: "", undo: nil, quiet: true)
    }

    /// Mark every unread row read in one request, undoable as one step.
    func markAllRead(_ rows: [ItemRow], undo: UndoManager?) {
        let targets = rows.filter { !state(for: $0).isRead && !state(for: $0).isTrashed }
        guard !targets.isEmpty, let client else { return }
        let before = Dictionary(uniqueKeysWithValues: targets.map { ($0.id, state(for: $0)) })
        let at = Formatting.timestamp()
        withAnimation(.snappy(duration: 0.2)) {
            for row in targets {
                var next = before[row.id]!
                next.readAt = at
                next.inLater = false
                next.savedAt = nil
                states[row.id] = next
            }
        }
        if let undo {
            undo.registerUndo(withTarget: self) { library in
                for row in targets {
                    if let previous = before[row.id] {
                        library.transition(row.id, from: library.state(for: row), to: previous, action: "Mark All as Read", undo: nil)
                    }
                }
            }
            undo.setActionName("Mark All as Read")
        }
        Task {
            do {
                let stored = try await client.markRead(targets.map(\.id))
                for (id, state) in stored where pending[id] == nil { states[id] = state }
            } catch {
                for (id, state) in before { states[id] = state }
                report(error)
            }
        }
    }

    // MARK: Sync

    /// Fetches every source on the server, then refreshes open lists.
    func syncAll() {
        guard let client, !isSyncing else { return }
        Task {
            do {
                sync = try await client.syncAll()
                while sync?.running == true {
                    try await Task.sleep(for: .seconds(1.5))
                    sync = try await client.syncStatus()
                }
                await reloadSources()
                setNeedsRefresh()
            } catch {
                sync = nil
                report(error)
            }
        }
    }

    // MARK: Offline

    private var prefetching = false

    /// Downloads the Later queue's articles this Mac doesn't have yet, so
    /// they open without a connection. The reader saves every article it
    /// opens the same way.
    func prefetch(_ rows: [ItemRow]) {
        guard !prefetching, let client else { return }
        let ids = rows.filter { $0.item.opensInReader }.prefix(80).map(\.id).filter { !ResponseCache.has(key: ResponseCache.detailKey($0)) }
        guard !ids.isEmpty else { return }
        prefetching = true
        Task(priority: .utility) {
            defer { prefetching = false }
            for id in ids {
                guard let detail = try? await client.item(id) else { continue }
                ResponseCache.save(detail, key: ResponseCache.detailKey(id))
            }
        }
    }

    // MARK: Errors

    func report(_ error: Error) {
        if error is CancellationError { return }
        if let api = error as? APIError, api.status == 401 { signedIn = false }
        lastError = error.localizedDescription
    }
}
