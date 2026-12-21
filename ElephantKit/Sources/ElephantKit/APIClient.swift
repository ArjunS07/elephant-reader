import Foundation

public struct APIError: LocalizedError, Sendable {
    public var status: Int
    public var message: String

    public init(status: Int, message: String) {
        self.status = status
        self.message = message
    }

    public var errorDescription: String? { message }

    public static let unauthorized = APIError(status: 401, message: "elephant rejected the API token. Check it in Settings.")
    public var isOffline: Bool { status == 0 }
}

/// Every call the Apple clients make to /v1. Authenticates with the
/// server's ELEPHANT_API_TOKEN as a bearer token, like the Chrome extension.
public struct APIClient: Sendable {
    public var server: URL
    public var token: String

    public init(server: URL, token: String) {
        self.server = server
        self.token = token
    }

    public static var current: APIClient? {
        guard let token = AccountStore.token, !token.isEmpty else { return nil }
        return APIClient(server: AccountStore.server, token: token)
    }

    private static let session: URLSession = {
        let config = URLSessionConfiguration.default
        // A stopped Fly Machine can take a few seconds to boot.
        config.timeoutIntervalForRequest = 30
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.httpCookieAcceptPolicy = .never
        config.httpShouldSetCookies = false
        return URLSession(configuration: config)
    }()

    private static let encoder = JSONEncoder()
    private static let decoder = JSONDecoder()

    // MARK: Transport

    private func send(_ method: String, _ path: String, query: [URLQueryItem] = [], body: Data? = nil, contentType: String = "application/json") async throws -> Data {
        var parts = URLComponents(url: server.appending(path: path), resolvingAgainstBaseURL: false)!
        if !query.isEmpty { parts.queryItems = query }
        var request = URLRequest(url: parts.url!)
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if let body {
            request.httpBody = body
            request.setValue(contentType, forHTTPHeaderField: "Content-Type")
        }
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await Self.session.data(for: request)
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw APIError(status: 0, message: "Couldn't reach \(server.host() ?? "the server").")
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 401 { throw APIError.unauthorized }
        guard (200..<300).contains(status) else {
            let message = (try? JSONDecoder().decode([String: String].self, from: data))?["error"]
            throw APIError(status: status, message: message ?? HTTPURLResponse.localizedString(forStatusCode: status))
        }
        return data
    }

    private func get<T: Decodable>(_ path: String, query: [URLQueryItem] = []) async throws -> T {
        try Self.decoder.decode(T.self, from: try await send("GET", path, query: query))
    }

    private func call<T: Decodable>(_ method: String, _ path: String, body: some Encodable) async throws -> T {
        let data = try await send(method, path, body: try Self.encoder.encode(body))
        return try Self.decoder.decode(T.self, from: data)
    }

    private struct ItemsBody: Decodable { var items: [ItemRow] }
    private struct SourcesBody: Decodable { var sources: [Source] }
    private struct FoldersBody: Decodable { var folders: [Folder] }

    // MARK: Session

    public func checkConnection() async throws -> SessionStatus {
        _ = try await send("GET", "v1/health")
        return try await get("v1/session")
    }

    // MARK: Lists

    public enum FeedOrder: String, CaseIterable, Identifiable, Sendable {
        /// Spreads sources and similar topics through the day.
        case mixed
        case newest
        public var id: String { rawValue }
    }

    public func feed(day: String?, folder: String?, sourceId: String? = nil, order: FeedOrder = .mixed) async throws -> FeedPage {
        var query: [URLQueryItem] = []
        if order == .mixed { query.append(URLQueryItem(name: "order", value: "mixed")) }
        if let day { query.append(URLQueryItem(name: "day", value: day)) }
        if let folder, folder != Folder.inboxID { query.append(URLQueryItem(name: "folder", value: folder)) }
        if let sourceId { query.append(URLQueryItem(name: "sourceId", value: sourceId)) }
        return try await get("v1/feed", query: query)
    }

    public func folders() async throws -> [Folder] {
        let body: FoldersBody = try await get("v1/folders")
        return body.folders
    }

    public func later() async throws -> [ItemRow] {
        let body: ItemsBody = try await get("v1/later")
        return body.items
    }

    public enum ReadScope: String, CaseIterable, Identifiable, Sendable {
        case read, all, favorites, trash
        public var id: String { rawValue }
    }

    public func read(query text: String = "", scope: ReadScope = .read, limit: Int = 120) async throws -> [ItemRow] {
        var query = [URLQueryItem(name: "limit", value: String(limit))]
        let q = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !q.isEmpty { query.append(URLQueryItem(name: "q", value: q)) }
        if scope == .favorites || scope == .trash { query.append(URLQueryItem(name: "scope", value: scope.rawValue)) }
        else if !q.isEmpty && scope == .all { query.append(URLQueryItem(name: "scope", value: "all")) }
        let body: ItemsBody = try await get("v1/read", query: query)
        return body.items
    }

    // MARK: Items

    public func item(_ id: String) async throws -> ItemDetail {
        try await get("v1/items/\(id)")
    }

    /// Mirrors src/api.ts StatePatch. readAt uses a double optional so the
    /// patch can send an explicit null (mark unread).
    public struct StatePatch: Encodable, Sendable {
        public var inLater: Bool?
        public var readAt: String??
        public var readProgress: Double?
        public var favorite: Bool?
        public var trash: Bool?

        public init(inLater: Bool? = nil, readAt: String?? = nil, readProgress: Double? = nil, favorite: Bool? = nil, trash: Bool? = nil) {
            self.inLater = inLater
            self.readAt = readAt
            self.readProgress = readProgress
            self.favorite = favorite
            self.trash = trash
        }

        public func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encodeIfPresent(inLater, forKey: .inLater)
            if let readAt { try container.encode(readAt, forKey: .readAt) }
            try container.encodeIfPresent(readProgress, forKey: .readProgress)
            try container.encodeIfPresent(favorite, forKey: .favorite)
            try container.encodeIfPresent(trash, forKey: .trash)
        }

        enum CodingKeys: String, CodingKey { case inLater, readAt, readProgress, favorite, trash }
    }

    public func patchState(_ id: String, _ patch: StatePatch) async throws -> ItemState {
        try await call("PATCH", "v1/items/\(id)/state", body: patch)
    }

    /// Marks many items read at once (Mark All Read).
    public func markRead(_ ids: [String]) async throws -> [String: ItemState] {
        struct Body: Encodable { var ids: [String] }
        struct Result: Decodable { var states: [String: ItemState]? }
        let result: Result = try await call("POST", "v1/items/read", body: Body(ids: ids))
        return result.states ?? [:]
    }

    // MARK: Highlights

    /// Highlighted articles with their highlights. query searches titles,
    /// authors, quotes and notes; color keeps one color.
    public func highlights(query text: String = "", color: String? = nil, limit: Int = 120) async throws -> [HighlightGroup] {
        struct Body: Decodable { var groups: [HighlightGroup] }
        var query = [URLQueryItem(name: "limit", value: String(limit))]
        let q = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !q.isEmpty { query.append(URLQueryItem(name: "q", value: q)) }
        if let color { query.append(URLQueryItem(name: "color", value: color)) }
        let body: Body = try await get("v1/highlights", query: query)
        return body.groups
    }

    public func createHighlight(_ highlight: Highlight) async throws -> Highlight {
        try await call("POST", "v1/items/\(highlight.itemId)/highlights", body: highlight)
    }

    public func patchHighlight(_ id: String, note: String? = nil, color: String? = nil) async throws -> Highlight {
        struct Body: Encodable { var note: String?; var color: String? }
        return try await call("PATCH", "v1/highlights/\(id)", body: Body(note: note, color: color))
    }

    public func deleteHighlight(_ id: String) async throws {
        _ = try await send("DELETE", "v1/highlights/\(id)")
    }

    // MARK: Sources

    public func sources() async throws -> [Source] {
        let body: SourcesBody = try await get("v1/sources")
        return body.sources
    }

    public func patchSource(_ id: String, _ patch: [String: JSONValue]) async throws -> Source {
        try await call("PATCH", "v1/sources/\(id)", body: patch)
    }

    public func createSource(_ body: [String: JSONValue]) async throws -> Source {
        try await call("POST", "v1/sources", body: body)
    }

    public func deleteSource(_ id: String) async throws {
        _ = try await send("DELETE", "v1/sources/\(id)")
    }

    /// One source's newest items, read or not.
    public func sourceItems(_ id: String, limit: Int = 12) async throws -> [ItemRow] {
        let body: ItemsBody = try await get("v1/sources/\(id)/items", query: [URLQueryItem(name: "limit", value: String(limit))])
        return body.items
    }

    public func syncSource(_ id: String) async throws -> SourceSyncResult {
        let data = try await send("POST", "v1/sources/\(id)/sync")
        return try Self.decoder.decode(SourceSyncResult.self, from: data)
    }

    /// OPML, YouTube Takeout CSV, or Overcast OPML; the server detects which.
    public func importSources(_ data: Data) async throws -> ImportResult {
        let result = try await send("POST", "v1/sources/import", body: data, contentType: "application/octet-stream")
        return try Self.decoder.decode(ImportResult.self, from: result)
    }

    public func exportSources() async throws -> Data {
        try await send("GET", "v1/sources/export")
    }

    // MARK: Sync

    public func syncAll() async throws -> SyncStatus {
        let data = try await send("POST", "v1/sync")
        return try Self.decoder.decode(SyncStatus.self, from: data)
    }

    public func syncStatus() async throws -> SyncStatus {
        try await get("v1/sync/status")
    }

    // MARK: Preferences

    public func preferences() async throws -> Preferences {
        try await get("v1/preferences")
    }

    public func patchPreferences(_ patch: [String: JSONValue]) async throws -> Preferences {
        try await call("PATCH", "v1/preferences", body: patch)
    }

    // MARK: Saving pages

    public func ingest(_ body: IngestBody) async throws -> Item {
        struct Result: Decodable { var items: [Item] }
        let result: Result = try await call("POST", "v1/ingest", body: body)
        guard let item = result.items.first else {
            throw APIError(status: 500, message: "elephant did not return the saved item.")
        }
        return item
    }
}
