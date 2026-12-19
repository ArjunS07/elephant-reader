import Foundation

struct APIError: LocalizedError, Sendable {
    var status: Int
    var message: String

    var errorDescription: String? { message }

    static let unauthorized = APIError(status: 401, message: "elephant rejected the API token. Check it in Settings.")
}

/// The only place the iOS app and its extension call /v1. Authenticates with
/// the server's ELEPHANT_API_TOKEN as a bearer token, like the Chrome extension.
struct APIClient: Sendable {
    var server: URL
    var token: String

    static var current: APIClient? {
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

    private func send(_ method: String, _ path: String, query: [URLQueryItem] = [], body: Data? = nil) async throws -> Data {
        var parts = URLComponents(url: server.appending(path: path), resolvingAgainstBaseURL: false)!
        if !query.isEmpty { parts.queryItems = query }
        var request = URLRequest(url: parts.url!)
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if let body {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await Self.session.data(for: request)
        } catch let error as URLError where error.code == .cancelled {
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

    // MARK: Endpoints

    func checkConnection() async throws -> SessionStatus {
        _ = try await send("GET", "v1/health")
        return try await get("v1/session")
    }

    /// order: "mixed" spreads sources and similar topics through the day
    /// (the default, as on the web); "newest" is plain newest first.
    func feed(day: String?, folder: String?, order: String = "mixed") async throws -> FeedPage {
        var query: [URLQueryItem] = [URLQueryItem(name: "order", value: order == "newest" ? "newest" : "mixed")]
        if let day { query.append(URLQueryItem(name: "day", value: day)) }
        if let folder, folder != "All" { query.append(URLQueryItem(name: "folder", value: folder)) }
        return try await get("v1/feed", query: query)
    }

    func later() async throws -> [ItemRow] {
        let body: ItemsBody = try await get("v1/later")
        return body.items
    }

    enum ReadScope: String, CaseIterable, Identifiable, Sendable {
        case read, all, favorites, trash
        var id: String { rawValue }
    }

    func read(query text: String = "", scope: ReadScope = .read, limit: Int = 80) async throws -> [ItemRow] {
        var query = [URLQueryItem(name: "limit", value: String(limit))]
        let q = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !q.isEmpty { query.append(URLQueryItem(name: "q", value: q)) }
        if scope == .favorites || scope == .trash { query.append(URLQueryItem(name: "scope", value: scope.rawValue)) }
        else if !q.isEmpty && scope == .all { query.append(URLQueryItem(name: "scope", value: "all")) }
        let body: ItemsBody = try await get("v1/read", query: query)
        return body.items
    }

    func item(_ id: String) async throws -> ItemDetail {
        try await get("v1/items/\(id)")
    }

    /// Mirrors src/api.ts StatePatch. readAt uses a double optional so the
    /// patch can send an explicit null (mark unread).
    struct StatePatch: Encodable, Sendable {
        var inLater: Bool?
        var readAt: String??
        var readProgress: Double?
        var favorite: Bool?
        var trash: Bool?

        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encodeIfPresent(inLater, forKey: .inLater)
            if let readAt { try container.encode(readAt, forKey: .readAt) }
            try container.encodeIfPresent(readProgress, forKey: .readProgress)
            try container.encodeIfPresent(favorite, forKey: .favorite)
            try container.encodeIfPresent(trash, forKey: .trash)
        }

        enum CodingKeys: String, CodingKey { case inLater, readAt, readProgress, favorite, trash }
    }

    func patchState(_ id: String, _ patch: StatePatch) async throws -> ItemState {
        try await call("PATCH", "v1/items/\(id)/state", body: patch)
    }

    func createHighlight(_ highlight: Highlight) async throws -> Highlight {
        try await call("POST", "v1/items/\(highlight.itemId)/highlights", body: highlight)
    }

    func patchHighlight(_ id: String, note: String? = nil, color: String? = nil) async throws -> Highlight {
        struct Body: Encodable { var note: String?; var color: String? }
        return try await call("PATCH", "v1/highlights/\(id)", body: Body(note: note, color: color))
    }

    func deleteHighlight(_ id: String) async throws {
        _ = try await send("DELETE", "v1/highlights/\(id)")
    }

    func sources() async throws -> [Source] {
        let body: SourcesBody = try await get("v1/sources")
        return body.sources
    }

    struct NewSource: Encodable, Sendable {
        var name: String
        var sourceType: String
        var folder: String
        var defaultOpenMode: String
        var defaultQueue = "feed"
        var feedUrl: String?
    }

    func createSource(_ body: NewSource) async throws -> Source {
        try await call("POST", "v1/sources", body: body)
    }

    func setSourceEnabled(_ id: String, _ enabled: Bool) async throws -> Source {
        try await call("PATCH", "v1/sources/\(id)", body: ["enabled": enabled])
    }

    func deleteSource(_ id: String) async throws {
        _ = try await send("DELETE", "v1/sources/\(id)")
    }

    func syncSource(_ id: String) async throws {
        _ = try await send("POST", "v1/sources/\(id)/sync")
    }

    func syncAll() async throws -> SyncStatus {
        let data = try await send("POST", "v1/sync")
        return try Self.decoder.decode(SyncStatus.self, from: data)
    }

    func syncStatus() async throws -> SyncStatus {
        try await get("v1/sync/status")
    }

    func preferences() async throws -> Preferences {
        try await get("v1/preferences")
    }

    func patchPreferences(_ patch: [String: JSONValue]) async throws -> Preferences {
        try await call("PATCH", "v1/preferences", body: patch)
    }

    func ingest(_ body: IngestBody) async throws -> Item {
        struct Result: Decodable { var items: [Item] }
        let result: Result = try await call("POST", "v1/ingest", body: body)
        guard let item = result.items.first else {
            throw APIError(status: 500, message: "elephant did not return the saved item.")
        }
        return item
    }
}
