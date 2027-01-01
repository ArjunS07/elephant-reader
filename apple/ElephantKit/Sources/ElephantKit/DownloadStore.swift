import Foundation

/// Articles downloaded from Later: the text and its images, kept until the
/// item leaves Later. Unlike ResponseCache this lives in Application
/// Support, which the system never clears to free up space.
///
/// Each article is a folder named after its item, moved into place only
/// once complete, so a folder being there means the article is downloaded.
public struct DownloadStore: Sendable {
    public struct Image: Codable, Hashable, Sendable {
        var file: String
        public var type: String
    }

    public static let shared = DownloadStore(directory: URL.applicationSupportDirectory.appending(path: "downloads", directoryHint: .isDirectory))

    let directory: URL

    public init(directory: URL) {
        self.directory = directory
    }

    // MARK: Reading

    public func ids() -> Set<String> {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path(percentEncoded: false))) ?? []
        return Set(names.filter { !$0.hasPrefix(".") }.compactMap(\.removingPercentEncoding))
    }

    public func has(_ id: String) -> Bool {
        FileManager.default.fileExists(atPath: folder(id).path(percentEncoded: false))
    }

    public func detail(_ id: String) -> ItemDetail? {
        read(ItemDetail.self, folder(id).appending(path: Self.article))
    }

    /// When the stored copy was requested from the server.
    public func asked(_ id: String) -> Date {
        folder(id).appending(path: Self.article).modified
    }

    /// Every downloaded article as a row, in Later's order, for when the
    /// saved list itself is gone.
    public func rows() -> [ItemRow] {
        ids().compactMap { detail($0)?.row }.sorted { ($0.state.savedAt ?? "", $0.id) > ($1.state.savedAt ?? "", $1.id) }
    }

    /// The downloaded images' addresses, as the article's Markdown has them.
    public func images(_ id: String) -> [String] {
        manifest(id).keys.sorted()
    }

    public func image(_ id: String, url: String) -> (data: Data, type: String)? {
        guard let image = manifest(id)[url],
              let data = try? Data(contentsOf: folder(id).appending(path: image.file)) else { return nil }
        return (data, image.type)
    }

    /// The image the article loads from url, if it was downloaded.
    public func image(_ id: String, loading url: URL) -> Data? {
        images(id).first { Self.secure($0) == url }.flatMap { image(id, url: $0)?.data }
    }

    // MARK: Writing

    /// Replaces a downloaded article's text with a newer copy. Does nothing
    /// for an article that isn't downloaded.
    public func update(_ detail: ItemDetail, asked: Date = .now) {
        guard has(detail.item.id), let data = try? JSONEncoder().encode(detail) else { return }
        var file = folder(detail.item.id).appending(path: Self.article)
        try? data.write(to: file, options: .atomic)
        file.modified = asked
    }

    public func remove(_ id: String) {
        try? FileManager.default.removeItem(at: folder(id))
    }

    public func clear() {
        try? FileManager.default.removeItem(at: directory)
    }

    /// Fetches an article's images and stores it. An image its host won't
    /// serve is left out, and the reader falls back to its address. Losing
    /// the connection throws instead, so the article is tried again whole.
    /// fetch returns a file it hands over, or nil for an image to leave out.
    public func save(_ detail: ItemDetail, asked: Date = .now, fetch: @escaping @Sendable (URL) async throws -> (file: URL, type: String)?) async throws {
        let files = FileManager.default
        let staging = files.temporaryDirectory.appending(path: "download-\(UUID().uuidString)", directoryHint: .isDirectory)
        try files.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: staging) }

        var manifest: [String: Image] = [:]
        let urls = Array(Self.imageURLs(in: detail.item.contentMarkdown ?? "").enumerated())
        for start in stride(from: 0, to: urls.count, by: 4) {
            try await withThrowingTaskGroup(of: (String, Image)?.self) { group in
                for (index, raw) in urls[start..<min(start + 4, urls.count)] {
                    group.addTask {
                        guard let url = Self.secure(raw), let (file, type) = try await fetch(url) else { return nil }
                        let name = "image-\(index)"
                        try FileManager.default.moveItem(at: file, to: staging.appending(path: name))
                        return (raw, Image(file: name, type: type))
                    }
                }
                for try await case let (raw, image)? in group { manifest[raw] = image }
            }
        }
        var file = staging.appending(path: Self.article)
        try JSONEncoder().encode(detail).write(to: file)
        file.modified = asked
        try JSONEncoder().encode(manifest).write(to: staging.appending(path: Self.manifest))
        try Task.checkCancellation()

        if !files.fileExists(atPath: directory.path(percentEncoded: false)) {
            try files.createDirectory(at: directory, withIntermediateDirectories: true)
            // The server has every article; backups don't need them too.
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            var url = directory
            try? url.setResourceValues(values)
        }
        let target = folder(detail.item.id)
        try? files.removeItem(at: target)
        try files.moveItem(at: staging, to: target)
    }

    // MARK: Images in Markdown

    /// The addresses of a Markdown article's images, each once, in order.
    public static func imageURLs(in markdown: String) -> [String] {
        // ![alt](<url> "title") or ![alt](url "title"), where a bare url may
        // hold escaped or balanced parentheses.
        let pattern = #"!\[(?:\\.|[^\]\\])*\]\(\s*(?:<([^>\n]+)>|((?:\\.|[^\s()\\]|\([^\s()]*\))+))"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let text = markdown as NSString
        var seen = Set<String>()
        return regex.matches(in: markdown, range: NSRange(location: 0, length: text.length)).compactMap { match in
            let range = match.range(at: 1).location == NSNotFound ? match.range(at: 2) : match.range(at: 1)
            let url = text.substring(with: range)
                .replacingOccurrences(of: #"\\([!-/:-@\[-`{-~])"#, with: "$1", options: .regularExpression)
                .replacingOccurrences(of: "&amp;", with: "&")
            guard url.hasPrefix("https://") || url.hasPrefix("http://"), seen.insert(url).inserted else { return nil }
            return url
        }
    }

    /// Images load over https, as the reader page asks for them.
    static func secure(_ raw: String) -> URL? {
        URL(string: raw.hasPrefix("http://") ? "https://" + raw.dropFirst("http://".count) : raw)
    }

    // MARK: Files

    private static let article = "article.json"
    private static let manifest = "images.json"

    private func folder(_ id: String) -> URL {
        let name = id.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? id
        return directory.appending(component: name, directoryHint: .isDirectory)
    }

    private func manifest(_ id: String) -> [String: Image] {
        read([String: Image].self, folder(id).appending(path: Self.manifest)) ?? [:]
    }

    private func read<T: Decodable>(_ type: T.Type, _ url: URL) -> T? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }
}

extension URL {
    /// A file's modification date. Saved copies of the server's data keep
    /// when they were requested there, so what changed here since can be
    /// applied on top (ChangeLog).
    var modified: Date {
        get { (try? FileManager.default.attributesOfItem(atPath: path(percentEncoded: false)))?[.modificationDate] as? Date ?? .distantPast }
        set { try? FileManager.default.setAttributes([.modificationDate: newValue], ofItemAtPath: path(percentEncoded: false)) }
    }
}

/// Fetches article images from their own hosts: no token, no cookies.
public enum ImageFetcher {
    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 20
        config.httpShouldSetCookies = false
        config.urlCache = nil
        return URLSession(configuration: config)
    }()

    /// nil when the host won't serve an image. Throws when the device is
    /// offline, or in Low Data Mode when sparing is set.
    public static func fetch(_ url: URL, sparing: Bool) async throws -> (file: URL, type: String)? {
        var request = URLRequest(url: url)
        request.allowsConstrainedNetworkAccess = !sparing
        do {
            let (file, response) = try await session.download(for: request)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200,
                  let type = http.mimeType, type.hasPrefix("image/") else {
                try? FileManager.default.removeItem(at: file)
                return nil
            }
            return (file, type)
        } catch let error as URLError {
            switch error.code {
            case .cancelled: throw CancellationError()
            case .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed, .internationalRoamingOff: throw error
            default: return nil
            }
        }
    }
}
