import ElephantKit
import Foundation
import Observation
import SwiftUI
import UIKit

/// Shared reading state, like src/lib/store.ts. Lists keep the rows they
/// fetched; `changes` holds the newest state of each item, so a change made in
/// one tab (or the reader) shows everywhere at once, and sends it to the
/// server now or when there is a connection.
@MainActor
@Observable
final class Library {
    let changes = Changes()
    /// As last seen here, so the app opens in them without a connection.
    var preferences = AccountStore.defaults.data(forKey: "preferences")
        .flatMap { try? JSONDecoder().decode(Preferences.self, from: $0) } ?? .standard
    let catalog = Catalog()
    var sources: [Source] {
        get { catalog.sources }
        set { catalog.sources = newValue }
    }
    var folders: [Folder] { catalog.folders }
    var lastError: String?
    /// The item trashed last, for the Undo bar.
    var lastTrashed: TrashedNotice?

    struct TrashedNotice: Equatable {
        let id: String
        let title: String
        let fallback: ItemState
    }
    var signedIn = AccountStore.isConfigured
    let downloads = Downloads()

    init() {
        downloads.host = self
        changes.refused = { [weak self] in self?.report($0) }
        // Finish an article, lock the phone: iOS gives it time to send.
        changes.holdAwake = Self.holdAwake
    }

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
        // Changes that waited while signed out belong to the server they
        // were made on.
        if server != AccountStore.server { changes.clear() }
        AccountStore.server = server
        AccountStore.token = token
        signedIn = true
        // The signed-in screen asks for everything else as it appears.
        changes.flush()
        await downloads.refresh()
    }

    func signOut() {
        AccountStore.token = nil
        ResponseCache.clear()
        downloads.clear()
        changes.clear()
        catalog.clear()
        lastTrashed = nil
        signedIn = false
    }

    func refreshPreferences() async {
        guard let client else { return }
        let asked = Date.now
        if let prefs = try? await client.preferences() { apply(changes.preferences(prefs, asked: asked)) }
        // Sources says so itself if this fails.
        try? await catalog.refresh(client)
    }

    func setPreference(_ key: String, _ value: JSONValue) {
        apply(preferences.applying([key: value]))
        changes.setPreferences([key: value])
    }

    private func apply(_ prefs: Preferences) {
        preferences = prefs
        if let data = try? JSONEncoder().encode(prefs) { AccountStore.defaults.set(data, forKey: "preferences") }
        // The share extension opens in the same palette.
        AccountStore.defaults.set(prefs.theme, forKey: "theme")
    }

    // MARK: State

    func state(for row: ItemRow) -> ItemState { changes.states[row.id] ?? row.state }
    func state(id: String, fallback: ItemState) -> ItemState { changes.states[id] ?? fallback }

    /// Every state change goes through here, so no surface can offer or
    /// perform an action the item doesn't take (a trashed item only
    /// restores). Shelf defines what each action does.
    @discardableResult
    func perform(_ id: String, _ action: Shelf.Action, from fallback: ItemState, title: String = "") -> Bool {
        guard Shelf.can(state(id: id, fallback: fallback), action) else { return false }
        _ = withAnimation(.snappy(duration: 0.2)) {
            changes.change(id, Shelf.patch(action, now: Formatting.timestamp()), from: fallback)
        }
        switch action {
        case .trash: lastTrashed = TrashedNotice(id: id, title: title, fallback: fallback)
        case .restore:
            if lastTrashed?.id == id { lastTrashed = nil }
            if state(id: id, fallback: fallback).inLater { downloads.saved(id) }
        case .later: downloads.saved(id)
        default: break
        }
        return true
    }

    func markRead(_ id: String, from fallback: ItemState) { perform(id, .read, from: fallback) }
    func markUnread(_ id: String, from fallback: ItemState) { perform(id, .unread, from: fallback) }
    func saveLater(_ id: String, from fallback: ItemState) { perform(id, .later, from: fallback) }
    func removeLater(_ id: String, from fallback: ItemState) { perform(id, .unlater, from: fallback) }
    func restore(_ id: String, from fallback: ItemState) { perform(id, .restore, from: fallback) }

    /// Hides the item everywhere but Trash. The rest of its state stays, so
    /// restoring puts it back where it was, Later included.
    func trash(_ id: String, title: String, from fallback: ItemState) { perform(id, .trash, from: fallback, title: title) }

    func toggleFavorite(_ id: String, from fallback: ItemState) {
        if let action = Shelf.toggle(state(id: id, fallback: fallback), .favorite, .unfavorite) { perform(id, action, from: fallback) }
    }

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
    func remember(_ rows: [ItemRow], asked: Date) { changes.remember(rows, asked: asked) }
    func holdAwake(_ expired: @escaping @MainActor () -> Void) -> @MainActor () -> Void { Self.holdAwake(expired) }

    /// Save something, lock the phone: iOS gives it time to finish.
    static func holdAwake(_ expired: @escaping @MainActor () -> Void) -> @MainActor () -> Void {
        let task = UIApplication.shared.beginBackgroundTask { MainActor.assumeIsolated(expired) }
        return { UIApplication.shared.endBackgroundTask(task) }
    }
}
