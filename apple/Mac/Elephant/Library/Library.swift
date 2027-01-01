import AppKit
import ElephantKit
import Observation
import SwiftUI

/// App-wide reading state, shared by every window, like src/lib/store.ts.
/// Lists keep the rows they fetched; `changes` holds the newest state of each
/// item, so a change made in one place (a list, the reader, another window)
/// shows everywhere at once, and sends it to the server now or when there is
/// a connection. Changes register with the window's undo manager, so ⌘Z puts
/// them back.
@MainActor
@Observable
final class Library {
    let changes = Changes()

    var preferences: Preferences = {
        var prefs = Preferences.standard
        if let data = UserDefaults.standard.data(forKey: "preferences"),
           let saved = try? JSONDecoder().decode(Preferences.self, from: data) { prefs = saved }
        return prefs
    }()
    let catalog = Catalog()
    var sources: [Source] { catalog.sources }
    var folders: [Folder] { catalog.folders }
    var signedIn = AccountStore.isConfigured
    var lastError: String?
    let downloads = Downloads()

    init() {
        downloads.host = self
        changes.refused = { [weak self] in self?.report($0) }
    }

    /// Bumped when something changed on the server (a sync finished, a
    /// source was added), so open lists fetch again.
    private(set) var refreshGeneration = 0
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
        // Changes that waited while signed out belong to the server they
        // were made on.
        if server != AccountStore.server { changes.clear() }
        AccountStore.server = server
        AccountStore.token = token
        signedIn = true
        changes.flush()
        await refreshAccount()
        await downloads.refresh()
    }

    func signOut() {
        AccountStore.token = nil
        ResponseCache.clear()
        downloads.clear()
        changes.clear()
        catalog.clear()
        signedIn = false
    }

    /// Preferences, sources and folders: what every window needs.
    func refreshAccount() async {
        guard let client else { return }
        let asked = Date.now
        async let prefs = try? client.preferences()
        // Sources says so itself if this fails.
        async let list: Void? = try? catalog.refresh(client)
        if let prefs = await prefs { apply(changes.preferences(prefs, asked: asked)) }
        _ = await list
    }

    func reloadSources() async {
        guard let client else { return }
        do { try await catalog.refreshSources(client) } catch { report(error, quietly: sources.isEmpty) }
    }

    func setNeedsRefresh() { refreshGeneration += 1 }

    // MARK: Preferences

    /// Applies at once and saves to the server, so the web app and the
    /// phone pick the change up too.
    func setPreference<Value>(_ key: WritableKeyPath<Preferences, Value>, _ value: Value, server name: String, json: JSONValue) {
        preferences[keyPath: key] = value
        persistLocally()
        changes.setPreferences([name: json])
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

    func state(for row: ItemRow) -> ItemState { changes.states[row.id] ?? row.state }
    func state(id: String, fallback: ItemState) -> ItemState { changes.states[id] ?? fallback }
    func remember(_ rows: [ItemRow], asked: Date) { changes.remember(rows, asked: asked) }

    /// Changes items as one step. Undo sends what puts each back, touching
    /// only what this changed, and redo does it again.
    private func apply(_ patches: [(row: ItemRow, patch: StatePatch)], name: String, undo: UndoManager?) {
        var back: [(row: ItemRow, patch: StatePatch)] = []
        withAnimation(.snappy(duration: 0.2)) {
            for (row, patch) in patches {
                let wasInLater = Shelf.List.later.contains(state(for: row))
                guard let inverse = changes.change(row.id, patch, from: row.state) else { continue }
                back.append((row, inverse))
                // Undo and Restore put items back in Later too.
                if !wasInLater, Shelf.List.later.contains(state(for: row)) { downloads.saved(row.id) }
            }
        }
        guard let undo, !back.isEmpty else { return }
        undo.registerUndo(withTarget: self) { [back] library in
            library.apply(back, name: name, undo: undo)
        }
        undo.setActionName(name)
    }

    /// Every state change goes through here, so no surface can offer or
    /// perform an action the item doesn't take (a trashed item only
    /// restores). Shelf defines what each action does.
    @discardableResult
    func perform(_ row: ItemRow, _ action: Shelf.Action, undo: UndoManager?) -> Bool {
        guard Shelf.can(state(for: row), action) else { return false }
        apply([(row, Shelf.patch(action, now: Formatting.timestamp()))], name: Self.actionName(action), undo: undo)
        return true
    }

    static func actionName(_ action: Shelf.Action) -> String {
        switch action {
        case .read: return "Mark as Read"
        case .unread: return "Mark as Unread"
        case .later: return "Read Later"
        case .unlater: return "Remove from Later"
        case .favorite: return "Favorite"
        case .unfavorite: return "Unfavorite"
        case .trash: return "Move to Trash"
        case .restore: return "Restore"
        }
    }

    /// Runs whichever of the pair the item takes.
    func toggle(_ row: ItemRow, _ on: Shelf.Action, _ off: Shelf.Action, undo: UndoManager?) {
        if let action = Shelf.toggle(state(for: row), on, off) { perform(row, action, undo: undo) }
    }

    func markRead(_ row: ItemRow, undo: UndoManager?) { perform(row, .read, undo: undo) }
    func markUnread(_ row: ItemRow, undo: UndoManager?) { perform(row, .unread, undo: undo) }
    func toggleRead(_ row: ItemRow, undo: UndoManager?) { toggle(row, .read, .unread, undo: undo) }
    func saveLater(_ row: ItemRow, undo: UndoManager?) { perform(row, .later, undo: undo) }
    func removeLater(_ row: ItemRow, undo: UndoManager?) { perform(row, .unlater, undo: undo) }
    func toggleLater(_ row: ItemRow, undo: UndoManager?) { toggle(row, .later, .unlater, undo: undo) }
    func toggleFavorite(_ row: ItemRow, undo: UndoManager?) { toggle(row, .favorite, .unfavorite, undo: undo) }

    /// Hides the item everywhere but Trash. The rest of its state stays, so
    /// restoring puts it back where it was, Later included.
    func trash(_ row: ItemRow, undo: UndoManager?) { perform(row, .trash, undo: undo) }
    func restore(_ row: ItemRow, undo: UndoManager?) { perform(row, .restore, undo: undo) }

    /// Marks every unread row read, undoable as one step.
    func markAllRead(_ rows: [ItemRow], undo: UndoManager?) {
        let patch = Shelf.patch(.read, now: Formatting.timestamp())
        apply(rows.filter { Shelf.can(state(for: $0), .read) }.map { ($0, patch) }, name: "Mark All as Read", undo: undo)
    }

    // MARK: Highlights

    /// Removes highlights, undoable as one step.
    func remove(_ highlights: [Highlight], undo: UndoManager?) {
        setHighlights(highlights, removed: true, undo: undo)
    }

    private func setHighlights(_ highlights: [Highlight], removed: Bool, undo: UndoManager?) {
        guard !highlights.isEmpty else { return }
        for highlight in highlights {
            if removed { changes.remove(highlight) } else { changes.add(highlight) }
        }
        undo?.registerUndo(withTarget: self) { library in
            library.setHighlights(highlights, removed: !removed, undo: undo)
        }
        undo?.setActionName(highlights.count == 1 ? "Remove Highlight" : "Remove Highlights")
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

    // MARK: Errors

    func report(_ error: Error) { report(error, quietly: false) }

    /// quietly: nobody asked for what failed, or the list on screen says it
    /// itself, where its rows would be.
    func report(_ error: Error, quietly: Bool) {
        if error is CancellationError { return }
        if let api = error as? APIError, api.status == 401 { signedIn = false }
        if !quietly { lastError = error.localizedDescription }
    }
}

extension Library: DownloadsHost {
    func inLater(_ id: String) -> Bool? { changes.states[id]?.inLater }
    func movedHere(_ id: String, since asked: Date) -> Bool { changes.movedHere(id, since: asked) }
}
