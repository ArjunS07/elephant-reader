import ElephantKit
import Foundation
import Observation
import SwiftUI

/// Shared reading state, like src/lib/store.ts. Lists keep the rows they
/// fetched; this holds the newest state for each item so a change made in one
/// tab (or the reader) shows everywhere at once. Changes are optimistic and
/// roll back if the server refuses them.
@MainActor
@Observable
final class Library {
    private(set) var states: [String: ItemState] = [:]
    private var pending: Set<String> = []
    var preferences: Preferences = {
        var prefs = Preferences.standard
        if let theme = AccountStore.defaults.string(forKey: "theme") { prefs.theme = theme }
        return prefs
    }()
    var sources: [Source] = []
    /// Inbox first, then the user's folders in their order.
    var folders: [Folder] = []
    var lastError: String?
    /// The item trashed last, for the Undo bar.
    var lastTrashed: TrashedNotice?

    struct TrashedNotice: Equatable {
        let id: String
        let title: String
        let fallback: ItemState
    }
    var signedIn = AccountStore.isConfigured

    /// Whether the device is in dark mode, for the "auto" theme. RootView
    /// refreshes it whenever the app becomes active (Control Center's dark
    /// mode switch, or the evening change, happen while it isn't).
    var systemDark = Palette.systemIsDark

    var palette: Palette { Palette.named(preferences.theme, systemDark: systemDark) }

    var client: APIClient? { APIClient.current }

    // MARK: Session

    func signIn(server: URL, token: String) async throws {
        let client = APIClient(server: server, token: token)
        let status = try await client.checkConnection()
        if status.authRequired && !status.authenticated { throw APIError.unauthorized }
        AccountStore.server = server
        AccountStore.token = token
        signedIn = true
        await refreshPreferences()
    }

    func signOut() {
        AccountStore.token = nil
        ResponseCache.clear()
        states = [:]
        lastTrashed = nil
        signedIn = false
    }

    func refreshPreferences() async {
        guard let client else { return }
        if let prefs = try? await client.preferences() { apply(prefs) }
        async let sourceList = try? client.sources()
        async let folderList = try? client.folders()
        if let list = await sourceList { sources = list }
        if let list = await folderList { folders = list.sorted { ($0.isInbox ? -1 : $0.position) < ($1.isInbox ? -1 : $1.position) } }
    }

    func setPreference(_ key: String, _ value: JSONValue) async {
        guard let client else { return }
        if let prefs = try? await client.patchPreferences([key: value]) { apply(prefs) }
    }

    private func apply(_ prefs: Preferences) {
        preferences = prefs
        // The share extension opens in the same palette.
        AccountStore.defaults.set(prefs.theme, forKey: "theme")
    }

    // MARK: State

    func state(for row: ItemRow) -> ItemState { states[row.id] ?? row.state }
    func state(id: String, fallback: ItemState) -> ItemState { states[id] ?? fallback }

    /// Takes server state from a fresh list, except for items with a change
    /// still in flight.
    func remember(_ rows: [ItemRow]) {
        for row in rows where !pending.contains(row.id) { states[row.id] = row.state }
    }

    func remember(id: String, state: ItemState) {
        if !pending.contains(id) { states[id] = state }
    }

    /// quiet: a failure reverts without a message. Reading position saves
    /// several times per article; offline, each would show an error.
    private func update(_ id: String, from fallback: ItemState, quiet: Bool = false, _ change: (inout ItemState) -> Void, patch: APIClient.StatePatch) {
        let previous = states[id] ?? fallback
        var next = previous
        change(&next)
        withAnimation(.snappy(duration: 0.2)) { states[id] = next }
        pending.insert(id)
        Task {
            defer { pending.remove(id) }
            do {
                guard let client else { throw APIError.unauthorized }
                states[id] = try await client.patchState(id, patch)
            } catch {
                states[id] = previous
                if !quiet { report(error) }
            }
        }
    }

    private static func now() -> String { ISO8601DateFormatter().string(from: .now) }

    // Read and Later are exclusive; the server enforces the same rule.
    func markRead(_ id: String, from fallback: ItemState) {
        let at = Self.now()
        update(id, from: fallback, { $0.readAt = at; $0.inLater = false; $0.savedAt = nil }, patch: .init(readAt: .some(at)))
    }

    func markUnread(_ id: String, from fallback: ItemState) {
        update(id, from: fallback, { $0.readAt = nil }, patch: .init(readAt: .some(nil)))
    }

    // Saving to Later also takes an item out of the trash, as on the server.
    func saveLater(_ id: String, from fallback: ItemState) {
        let at = Self.now()
        update(id, from: fallback, { $0.inLater = true; $0.savedAt = $0.savedAt ?? at; $0.readAt = nil; $0.trashedAt = nil }, patch: .init(inLater: true, readAt: .some(nil)))
    }

    /// Hides the item everywhere but Trash. The rest of its state stays, so
    /// restoring puts it back where it was, Later included.
    func trash(_ id: String, title: String, from fallback: ItemState) {
        let at = Self.now()
        update(id, from: fallback, { $0.trashedAt = at }, patch: .init(trash: true))
        lastTrashed = TrashedNotice(id: id, title: title, fallback: fallback)
    }

    func restore(_ id: String, from fallback: ItemState) {
        if lastTrashed?.id == id { lastTrashed = nil }
        update(id, from: fallback, { $0.trashedAt = nil }, patch: .init(trash: false))
    }

    func removeLater(_ id: String, from fallback: ItemState) {
        update(id, from: fallback, { $0.inLater = false; $0.savedAt = nil }, patch: .init(inLater: false))
    }

    func toggleFavorite(_ id: String, from fallback: ItemState) {
        let favorite = !(states[id] ?? fallback).isFavorite
        let at = Self.now()
        update(id, from: fallback, { $0.favoritedAt = favorite ? at : nil }, patch: .init(favorite: favorite))
    }

    /// Saves the reading position on the server while an article is being
    /// read, without touching the shared state. Every list and toolbar on
    /// screen watches that state (on iPad, all three columns at once), so
    /// writing to it mid-scroll rebuilt them all and made scrolling stutter.
    /// The lists catch up when the reader closes (setProgress).
    func saveProgressQuietly(_ id: String, _ value: Double) {
        guard let client, !pending.contains(id) else { return }
        let progress = min(1, max(0, value))
        Task { _ = try? await client.patchState(id, .init(readProgress: progress)) }
    }

    func setProgress(_ id: String, _ value: Double, from fallback: ItemState) {
        let progress = min(1, max(0, value))
        guard abs((states[id] ?? fallback).readProgress - progress) >= 0.004 else { return }
        update(id, from: fallback, quiet: true, { $0.readProgress = progress }, patch: .init(readProgress: progress))
    }

    // MARK: Offline

    private var prefetching = false

    /// Downloads the Later queue's articles the device doesn't have yet, one
    /// at a time, so they open without a connection (on a plane, in the
    /// subway). The reader saves every article it opens the same way.
    func prefetch(_ rows: [ItemRow]) {
        guard !prefetching, let client else { return }
        let ids = rows.filter { $0.item.readsInApp }.prefix(60).map(\.id).filter { !ResponseCache.has(key: ResponseCache.detailKey($0)) }
        guard !ids.isEmpty else { return }
        prefetching = true
        Task {
            defer { prefetching = false }
            for id in ids {
                guard let detail = try? await client.item(id) else { continue }
                ResponseCache.save(detail, key: ResponseCache.detailKey(id))
            }
        }
    }

    func report(_ error: Error) {
        if error is CancellationError { return }
        if let api = error as? APIError, api.status == 401 { signedIn = false }
        lastError = error.localizedDescription
    }
}
