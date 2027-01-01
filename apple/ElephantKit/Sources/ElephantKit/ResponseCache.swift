import Foundation

/// The last list responses, and the articles you opened or saved for later,
/// on disk: the app opens on what you saw last while it fetches (a sleeping
/// Fly Machine takes a few seconds to wake), and Later reads offline.
public enum ResponseCache {
    private static let directory: URL = {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        let url = base.appending(path: "responses", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()

    private static func file(_ key: String) -> URL {
        let safe = key.map { $0.isLetter || $0.isNumber ? $0 : "_" }
        return directory.appending(path: String(safe) + ".json")
    }

    public static func load<T: Decodable>(_ type: T.Type, key: String) -> T? {
        guard let data = try? Data(contentsOf: file(key)) else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }

    public static func has(key: String) -> Bool {
        FileManager.default.fileExists(atPath: file(key).path(percentEncoded: false))
    }

    /// When the saved response was requested.
    public static func asked(key: String) -> Date { file(key).modified }

    public static func save(_ value: some Encodable, key: String, asked: Date) {
        let url = file(key)
        guard let data = try? JSONEncoder().encode(value) else { return }
        Task.detached(priority: .utility) { [url] in
            var url = url
            try? data.write(to: url, options: .atomic)
            url.modified = asked
        }
    }

    /// The saved copy of an article, downloaded or opened before, and when
    /// it was requested.
    public static func detail(_ id: String) -> (detail: ItemDetail, asked: Date)? {
        if let detail = DownloadStore.shared.detail(id) { return (detail, DownloadStore.shared.asked(id)) }
        return load(ItemDetail.self, key: detailKey(id)).map { ($0, asked(key: detailKey(id))) }
    }

    /// Keeps a fresh copy of an article, in its download too if it has one.
    public static func save(_ detail: ItemDetail, asked: Date) {
        save(detail, key: detailKey(detail.item.id), asked: asked)
        DownloadStore.shared.update(detail, asked: asked)
    }

    /// Fetches the lists this device has no copy of yet, so the first visit
    /// to each already has rows to show. Failures wait for the next launch.
    public static func fill(from client: APIClient) async {
        func fetch<List: Encodable>(_ key: String, _ get: () async throws -> List) async {
            guard !has(key: key), !Task.isCancelled else { return }
            let asked = Date.now
            if let list = try? await get() { save(list, key: key, asked: asked) }
        }
        await fetch("highlights") { try await client.highlights() }
        await fetch("later") { try await client.later() }
        for scope in [APIClient.ReadScope.read, .favorites, .trash] {
            await fetch("read-\(scope.rawValue)") { try await client.read(scope: scope) }
        }
    }

    public static func clear() {
        try? FileManager.default.removeItem(at: directory)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    public static func detailKey(_ id: String) -> String { "item-\(id)" }
}
