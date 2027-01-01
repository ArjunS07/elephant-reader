import Foundation
import Testing
@testable import ElephantKit

struct DownloadStoreTests {
    private let store = DownloadStore(directory: FileManager.default.temporaryDirectory.appending(path: "downloads-\(UUID().uuidString)"))

    private func detail(_ id: String, markdown: String, savedAt: String = "2026-12-01T00:00:00Z") throws -> ItemDetail {
        let item: [String: Any] = [
            "id": id, "sourceId": "s1", "externalId": "e", "canonicalUrl": "https://example.com/a", "title": id, "author": "",
            "publishedAt": "2026-12-01T00:00:00Z", "publishedDay": "2026-12-01", "openMode": "reader",
            "actionUrl": "https://example.com/a", "plainText": "", "contentMarkdown": markdown, "metadata": [String: String](),
        ]
        let source: [String: Any] = ["id": "s1", "name": "Harbor", "sourceType": "rss", "folder": "RSS", "defaultOpenMode": "reader", "defaultQueue": "feed", "enabled": true]
        let state: [String: Any] = ["inLater": true, "savedAt": savedAt, "readProgress": 0]
        let json: [String: Any] = ["item": item, "source": source, "state": state, "highlights": [String]()]
        return try JSONDecoder().decode(ItemDetail.self, from: JSONSerialization.data(withJSONObject: json))
    }

    /// Stands in for the network: a file holding the image's address.
    private static func file(for url: URL) throws -> (file: URL, type: String) {
        let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try Data(url.absoluteString.utf8).write(to: file)
        return (file, "image/png")
    }

    @Test func findsImagesAsTheReaderRendersThem() {
        let markdown = #"""
        ![Graph](https://a.example/1.png "size:10x20") and [![linked](https://a.example/2.png)](https://a.example)
        ![a \] bracket](<https://a.example/with space.png>) ![](https://a.example/p_(1).png) ![](https://a.example/q_\(2\).png)
        ![](http://a.example/3.png?a=1&amp;b=2) ![again](https://a.example/1.png) ![](data:image/png;base64,AA) ![](/relative.png)
        """#
        #expect(DownloadStore.imageURLs(in: markdown) == [
            "https://a.example/1.png", "https://a.example/2.png", "https://a.example/with space.png",
            "https://a.example/p_(1).png", "https://a.example/q_(2).png", "http://a.example/3.png?a=1&b=2",
        ])
    }

    @Test func savesTheArticleWithTheImagesItCouldGet() async throws {
        defer { store.clear() }
        let article = try detail("rss:a/1", markdown: "![](http://a.example/1.png) ![](https://a.example/gone.png)")
        try await store.save(article) { url in
            url.lastPathComponent == "gone.png" ? nil : try Self.file(for: url)
        }
        #expect(store.ids() == ["rss:a/1"])
        #expect(store.detail("rss:a/1") == article)
        #expect(store.images("rss:a/1") == ["http://a.example/1.png"])
        let image = try #require(store.image("rss:a/1", url: "http://a.example/1.png"))
        #expect(String(decoding: image.data, as: UTF8.self) == "https://a.example/1.png")
        #expect(image.type == "image/png")
        #expect(store.image("rss:a/1", loading: URL(string: "https://a.example/1.png")!) == image.data)
        #expect(store.image("rss:a/1", loading: URL(string: "https://a.example/gone.png")!) == nil)
        store.remove("rss:a/1")
        #expect(store.ids().isEmpty)
    }

    @Test func losingTheConnectionLeavesNothingBehind() async throws {
        let article = try detail("i1", markdown: "![](https://a.example/1.png)")
        await #expect(throws: URLError.self) {
            try await store.save(article) { _ in throw URLError(.notConnectedToInternet) }
        }
        #expect(store.ids().isEmpty)
    }

    @Test func updatesOnlyWhatIsDownloaded() async throws {
        defer { store.clear() }
        store.update(try detail("i1", markdown: "old"))
        #expect(store.ids().isEmpty)
        try await store.save(try detail("i1", markdown: "old")) { _ in nil }
        store.update(try detail("i1", markdown: "new"))
        #expect(store.detail("i1")?.item.contentMarkdown == "new")
    }

    @Test func rowsComeMostRecentlySavedFirst() async throws {
        defer { store.clear() }
        try await store.save(try detail("old", markdown: "", savedAt: "2026-11-01T00:00:00Z")) { _ in nil }
        try await store.save(try detail("new", markdown: "", savedAt: "2026-12-01T00:00:00Z")) { _ in nil }
        #expect(store.rows().map(\.id) == ["new", "old"])
    }
}
