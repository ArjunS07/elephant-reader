import Foundation

// Mirrors internal/model (the server's JSON contract) and src/types.ts.

struct Source: Codable, Hashable, Identifiable, Sendable {
    var id: String
    var name: String
    var sourceType: String
    var folder: String
    var defaultOpenMode: String
    var defaultQueue: String
    var feedUrl: String?
    var config: JSONValue?
    var enabled: Bool
    var lastFetchedAt: String?
    var lastError: String?
}

struct DiscussionQuote: Codable, Hashable, Sendable {
    var speaker: String
    var affiliation: String?
    var text: String
    var url: String?
    var kind: String?
    var traction: String?
}

struct Item: Codable, Hashable, Identifiable, Sendable {
    var id: String
    var sourceId: String
    var externalId: String
    var canonicalUrl: String
    var discussionUrl: String?
    var title: String
    var author: String
    var publishedAt: String
    var publishedDay: String
    var openMode: String
    var actionUrl: String
    var contentMarkdown: String?
    var plainText: String
    var excerpt: String?
    var tractionNote: String?
    var discussionQuotes: [DiscussionQuote]?
    var metadata: JSONValue
    var createdAt: String?
    var updatedAt: String?

    var kind: String { metadata["kind"]?.string ?? "generic" }
    var isPodcast: Bool { kind == "podcast" }
    var isVideo: Bool { kind == "youtube" }
    /// Podcasts always open their show notes, including rows saved with the
    /// retired "deeplink" mode.
    var opensInReader: Bool { openMode == "reader" || isPodcast }

    var durationMinutes: Int? {
        guard let minutes = metadata["durationMin"]?.number, minutes > 0 else { return nil }
        return Int(minutes)
    }
}

struct ItemState: Codable, Hashable, Sendable {
    var inLater: Bool
    var savedAt: String?
    var readAt: String?
    var readProgress: Double
    var favoritedAt: String?
    /// Set while the item is in the trash. Trashed items leave every list
    /// but Trash. Optional so responses from an older server still decode.
    var trashedAt: String?

    static let empty = ItemState(inLater: false, savedAt: nil, readAt: nil, readProgress: 0, favoritedAt: nil, trashedAt: nil)

    var isRead: Bool { readAt != nil }
    var isFavorite: Bool { favoritedAt != nil }
    var isTrashed: Bool { trashedAt != nil }
}

struct Highlight: Codable, Hashable, Identifiable, Sendable {
    var id: String
    var itemId: String
    var quote: String
    var prefix: String
    var suffix: String
    var note: String
    var color: String
    var createdAt: String?
    var updatedAt: String?
}

struct Preferences: Codable, Hashable, Sendable {
    var theme: String
    var fontFamily: String
    var fontSize: Double
    var lineHeight: Double
    /// Extra space between letters, in em. Optional: servers from before
    /// it existed leave it out.
    var letterSpacing: Double?
    var columnWidth: String
    var align: String

    static let standard = Preferences(theme: "warm", fontFamily: "charter", fontSize: 18, lineHeight: 1.65, letterSpacing: 0, columnWidth: "standard", align: "left")
}

struct ItemRow: Codable, Hashable, Identifiable, Sendable {
    var item: Item
    var source: Source
    var state: ItemState
    var highlightCount: Int

    var id: String { item.id }
}

struct FeedPage: Codable, Hashable, Sendable {
    var day: String
    var prevDay: String?
    var nextDay: String?
    var earliest: String?
    var latest: String?
    var counts: [String: Int]
    var items: [ItemRow]
}

struct ItemDetail: Codable, Hashable, Sendable {
    var item: Item
    var source: Source
    var state: ItemState
    var highlights: [Highlight]
}

struct SessionStatus: Codable, Sendable {
    var authenticated: Bool
    var authRequired: Bool
}

struct SyncStatus: Codable, Sendable {
    var running: Bool
    var total: Int
    var completed: Int
    var failed: Int
}

/// The body of POST /v1/ingest for a page sent from the share sheet or a
/// Shortcut. Same shape the Chrome extension sends.
struct IngestBody: Encodable, Sendable {
    struct InitialState: Encodable, Sendable {
        var inLater: Bool?
        var readAt: String?
    }

    var canonicalUrl: String
    var title: String
    var openMode: String
    var author: String?
    var excerpt: String?
    var contentHtml: String?
    var metadata: [String: String]
    var initialState: InitialState
}
