import Foundation
import Observation

/// The account's sources and folders, in both apps. Kept on disk, so the
/// sidebar, the folder chips and Sources are there from the first frame
/// instead of arriving later and moving what's below them.
@MainActor
@Observable
public final class Catalog {
    private static let key = "sources"
    private static let foldersKey = "folders"

    private var loaded = Loaded<String, [Source]>()
    /// Inbox first, then the user's folders in their order.
    public private(set) var folders: [Folder]

    public init() {
        folders = ResponseCache.load([Folder].self, key: Self.foldersKey) ?? []
        if let saved = ResponseCache.load([Source].self, key: Self.key) {
            loaded.show(saved, for: Self.key, asked: ResponseCache.asked(key: Self.key), saved: true)
        }
    }

    public var sources: [Source] {
        get { loaded.value ?? [] }
        set { loaded.edit { $0 = newValue } }
    }

    public var status: ListStatus { loaded.status(for: Self.key, isEmpty: sources.isEmpty) }

    public func refresh(_ client: APIClient) async throws {
        async let list = client.folders()
        try await refreshSources(client)
        let next = try await list.sorted { ($0.isInbox ? -1 : $0.position) < ($1.isInbox ? -1 : $1.position) }
        folders = next
        ResponseCache.save(next, key: Self.foldersKey, asked: .now)
    }

    public func refreshSources(_ client: APIClient) async throws {
        loaded.start(Self.key)
        do {
            let asked = Date.now
            let next = try await client.sources()
            loaded.show(next, for: Self.key, asked: asked)
            ResponseCache.save(next, key: Self.key, asked: asked)
        } catch {
            if !(error is CancellationError) { loaded.fail(error.localizedDescription, for: Self.key) }
            throw error
        }
    }

    public func clear() {
        loaded = Loaded()
        folders = []
    }
}
