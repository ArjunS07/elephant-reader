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

    public static func save(_ value: some Encodable, key: String) {
        let url = file(key)
        guard let data = try? JSONEncoder().encode(value) else { return }
        Task.detached(priority: .utility) { try? data.write(to: url, options: .atomic) }
    }

    public static func clear() {
        try? FileManager.default.removeItem(at: directory)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    public static func detailKey(_ id: String) -> String { "item-\(id)" }
}
