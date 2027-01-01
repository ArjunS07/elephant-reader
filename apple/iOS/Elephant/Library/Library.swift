import ElephantKit
import Foundation
import Observation
import SwiftUI
import UIKit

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
        await refreshDownloads()
    }

    func signOut() {
        AccountStore.token = nil
        ResponseCache.clear()
        downloader?.cancel()
        downloadQueue = []
        DownloadStore.shared.clear()
        downloads = []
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

    /// Every state change goes through here, so no surface can offer or
    /// perform an action the item doesn't take (a trashed item only
    /// restores). Shelf defines what each action does.
    @discardableResult
    func perform(_ id: String, _ action: Shelf.Action, from fallback: ItemState, title: String = "") -> Bool {
        let current = states[id] ?? fallback
        guard Shelf.can(current, action) else { return false }
        let at = Self.now()
        update(id, from: fallback, { $0 = Shelf.next($0, action, now: at) }, patch: Shelf.patch(action, now: at))
        switch action {
        case .trash: lastTrashed = TrashedNotice(id: id, title: title, fallback: fallback)
        case .restore:
            if lastTrashed?.id == id { lastTrashed = nil }
            savedHere[id] = .now
        case .later:
            savedHere[id] = .now
            if downloadsLater, !downloads.contains(id), !isDownloading(id) {
                downloadQueue.append(PendingDownload(id: id, asked: false))
                startDownloading()
            }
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
        if let action = Shelf.toggle(states[id] ?? fallback, .favorite, .unfavorite) { perform(id, action, from: fallback) }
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

    // MARK: Downloads

    /// The Later articles on this device, images included.
    private(set) var downloads = DownloadStore.shared.ids()
    /// Waiting to download, the one in flight first.
    private(set) var downloadQueue: [PendingDownload] = []
    private var downloader: Task<Void, Never>?
    /// When this device last put an item in Later: a list requested before
    /// then doesn't know about it yet.
    private var savedHere: [String: Date] = [:]

    struct PendingDownload: Equatable {
        let id: String
        /// Asked for by name, rather than by the setting below: it may use
        /// Low Data Mode's connection, and says so if it fails.
        let asked: Bool
    }

    /// Download everything in Later as it arrives. On by default: Later is
    /// what you meant to read, often somewhere without a connection.
    var downloadsLater = AccountStore.defaults.object(forKey: "downloadsLater") as? Bool ?? true {
        didSet {
            AccountStore.defaults.set(downloadsLater, forKey: "downloadsLater")
            if downloadsLater {
                Task { await refreshDownloads() }
            } else {
                // Stop after the article in flight.
                downloadQueue = downloadQueue.enumerated().filter { $0.offset == 0 || $0.element.asked }.map(\.element)
            }
        }
    }

    func isDownloading(_ id: String) -> Bool { downloadQueue.contains { $0.id == id } }

    func download(_ id: String) {
        guard !downloads.contains(id), downloadQueue.first?.id != id else { return }
        downloadQueue.removeAll { $0.id == id }
        // Next, after the one in flight.
        downloadQueue.insert(PendingDownload(id: id, asked: true), at: min(1, downloadQueue.count))
        startDownloading()
    }

    func removeDownload(_ id: String) {
        DownloadStore.shared.remove(id)
        downloads.remove(id)
    }

    /// Catches up with Later without its tab being open: pages saved from
    /// the share sheet or the web since.
    func refreshDownloads() async {
        let asked = Date.now
        guard downloadsLater, let client, let rows = try? await client.later() else { return }
        ResponseCache.save(rows, key: "later")
        remember(rows)
        syncDownloads(rows, asked: asked)
    }

    /// Matches the downloads to the server's Later list: what left it goes,
    /// and with the setting on, what joined it downloads. asked is when the
    /// list was requested.
    func syncDownloads(_ rows: [ItemRow], asked: Date) {
        let listed = Set(rows.map(\.id))
        for id in downloads where !listed.contains(id) && !pending.contains(id) && (savedHere[id] ?? .distantPast) < asked { removeDownload(id) }
        guard downloadsLater else { return }
        let next = rows.filter { $0.item.readsInApp && !downloads.contains($0.id) && !isDownloading($0.id) }
        guard !next.isEmpty else { return }
        downloadQueue += next.map { PendingDownload(id: $0.id, asked: false) }
        startDownloading()
    }

    /// One article at a time, so it never competes with what you're reading.
    private func startDownloading() {
        guard downloader == nil else { return }
        downloader = Task {
            // Save something, lock the phone: iOS gives it time to finish.
            let background = UIApplication.shared.beginBackgroundTask { [weak self] in self?.downloader?.cancel() }
            defer {
                downloader = nil
                UIApplication.shared.endBackgroundTask(background)
            }
            while let next = downloadQueue.first {
                do {
                    guard let client else { throw APIError.unauthorized }
                    try await fetchDownload(next, client)
                    if downloadQueue.first == next { downloadQueue.removeFirst() }
                } catch {
                    // Offline or out of time: the next sync starts over. Any
                    // other failure is this article's own.
                    let stop = error is URLError || error is CancellationError || (error as? APIError)?.isOffline == true || client == nil
                    if stop { downloadQueue = [] } else if downloadQueue.first == next { downloadQueue.removeFirst() }
                    if next.asked { report(error) }
                }
            }
        }
    }

    private func fetchDownload(_ next: PendingDownload, _ client: APIClient) async throws {
        // Read or removed while it waited.
        guard states[next.id]?.inLater != false else { return }
        let detail = try await client.item(next.id)
        // A Hacker News link whose page has no article opens on the web.
        guard detail.item.readsInApp, detail.item.kind != "hn" || detail.item.contentMarkdown?.isEmpty == false else { return }
        try await DownloadStore.shared.save(detail) { try await ImageFetcher.fetch($0, sparing: !next.asked) }
        // Signed out meanwhile.
        guard signedIn else { return DownloadStore.shared.clear() }
        downloads.insert(next.id)
    }

    func report(_ error: Error) {
        if error is CancellationError { return }
        if let api = error as? APIError, api.status == 401 { signedIn = false }
        lastError = error.localizedDescription
    }
}
