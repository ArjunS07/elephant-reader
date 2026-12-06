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
    var lastError: String?
    var signedIn = AccountStore.isConfigured

    var palette: Palette { Palette.named(preferences.theme) }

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
        states = [:]
        signedIn = false
    }

    func refreshPreferences() async {
        guard let client else { return }
        if let prefs = try? await client.preferences() { apply(prefs) }
        if let list = try? await client.sources() { sources = list }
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

    private func update(_ id: String, from fallback: ItemState, _ change: (inout ItemState) -> Void, patch: APIClient.StatePatch) {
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
                report(error)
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

    func saveLater(_ id: String, from fallback: ItemState) {
        let at = Self.now()
        update(id, from: fallback, { $0.inLater = true; $0.savedAt = $0.savedAt ?? at; $0.readAt = nil }, patch: .init(inLater: true, readAt: .some(nil)))
    }

    func removeLater(_ id: String, from fallback: ItemState) {
        update(id, from: fallback, { $0.inLater = false; $0.savedAt = nil }, patch: .init(inLater: false))
    }

    func toggleFavorite(_ id: String, from fallback: ItemState) {
        let favorite = !(states[id] ?? fallback).isFavorite
        let at = Self.now()
        update(id, from: fallback, { $0.favoritedAt = favorite ? at : nil }, patch: .init(favorite: favorite))
    }

    func setProgress(_ id: String, _ value: Double, from fallback: ItemState) {
        let progress = min(1, max(0, value))
        guard abs((states[id] ?? fallback).readProgress - progress) >= 0.004 else { return }
        update(id, from: fallback, { $0.readProgress = progress }, patch: .init(readProgress: progress))
    }

    func markAllRead(_ rows: [ItemRow]) {
        let unread = rows.filter { !state(for: $0).isRead }
        guard !unread.isEmpty, let client else { return }
        let at = Self.now()
        var previous: [String: ItemState] = [:]
        withAnimation(.snappy(duration: 0.2)) {
            for row in unread {
                let current = state(for: row)
                previous[row.id] = current
                var next = current
                next.readAt = at
                next.inLater = false
                next.savedAt = nil
                states[row.id] = next
                pending.insert(row.id)
            }
        }
        let snapshot = previous
        Task {
            defer { for id in snapshot.keys { pending.remove(id) } }
            do {
                let saved = try await client.markRead(Array(snapshot.keys))
                for (id, state) in saved { states[id] = state }
            } catch {
                for (id, state) in snapshot { states[id] = state }
                report(error)
            }
        }
    }

    func report(_ error: Error) {
        if error is CancellationError { return }
        if let api = error as? APIError, api.status == 401 { signedIn = false }
        lastError = error.localizedDescription
    }
}
