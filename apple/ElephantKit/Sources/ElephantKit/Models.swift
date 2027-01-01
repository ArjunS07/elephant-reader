import Foundation

// Mirrors internal/model (the server's JSON contract) and src/types.ts.

public struct Source: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var sourceType: String
    public var folder: String
    public var defaultOpenMode: String
    public var defaultQueue: String
    public var feedUrl: String?
    public var config: JSONValue?
    public var enabled: Bool
    public var lastFetchedAt: String?
    public var lastError: String?
}

public struct DiscussionQuote: Codable, Hashable, Sendable {
    public var speaker: String
    public var affiliation: String?
    public var text: String
    public var url: String?
    public var kind: String?
    public var traction: String?
}

public struct Item: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var sourceId: String
    public var externalId: String
    public var canonicalUrl: String
    public var discussionUrl: String?
    public var title: String
    public var author: String
    public var publishedAt: String
    public var publishedDay: String
    public var openMode: String
    public var actionUrl: String
    public var contentMarkdown: String?
    public var plainText: String
    public var excerpt: String?
    public var tractionNote: String?
    public var discussionQuotes: [DiscussionQuote]?
    public var metadata: JSONValue
    public var createdAt: String?
    public var updatedAt: String?

    public var kind: String { metadata["kind"]?.string ?? "generic" }
    public var isPodcast: Bool { kind == "podcast" }
    public var isVideo: Bool { kind == "youtube" }
    public var isPaper: Bool { kind == "paper" }
    public var opensInReader: Bool { openMode == "reader" && !isPodcast }
    /// Podcasts open their show notes in the reader, including rows saved
    /// with the retired "deeplink" mode.
    public var readsInApp: Bool { opensInReader || isPodcast }

    public var durationMinutes: Int? {
        guard let minutes = metadata["durationMin"]?.number, minutes > 0 else { return nil }
        return Int(minutes)
    }

    /// The article's page on the web. Newsletters without a web copy have a
    /// placeholder address, which has nothing to open.
    public var originalURL: URL? {
        for raw in [actionUrl, canonicalUrl] {
            guard let url = URL(string: raw), url.scheme == "http" || url.scheme == "https",
                  url.host() != "newsletter.local" else { continue }
            return url
        }
        return nil
    }

    public var discussionURL: URL? {
        guard let raw = discussionUrl, !raw.isEmpty else { return nil }
        return URL(string: raw)
    }

    /// A page saved from the browser is dated by when it was saved; its own
    /// publish date, when the page gave one, is the date a reader expects.
    public var articleDate: String {
        if kind == "generic", let original = metadata["originalPublishedAt"]?.string, Formatting.date(original) != nil {
            return original
        }
        return publishedAt
    }

    /// Reading time at about 230 words a minute.
    public var wordCount: Int {
        let text = plainText.isEmpty ? (contentMarkdown ?? "") : plainText
        return text.split(whereSeparator: \.isWhitespace).count
    }
}

public struct ItemState: Codable, Hashable, Sendable {
    public var inLater: Bool
    public var savedAt: String?
    public var readAt: String?
    public var readProgress: Double
    public var favoritedAt: String?
    /// Set while the item is in the trash. Trashed items leave every list
    /// but Trash. Optional so responses from an older server still decode.
    public var trashedAt: String?

    public init(inLater: Bool = false, savedAt: String? = nil, readAt: String? = nil, readProgress: Double = 0, favoritedAt: String? = nil, trashedAt: String? = nil) {
        self.inLater = inLater
        self.savedAt = savedAt
        self.readAt = readAt
        self.readProgress = readProgress
        self.favoritedAt = favoritedAt
        self.trashedAt = trashedAt
    }

    public static let empty = ItemState()

    public var isRead: Bool { readAt != nil }
    public var isFavorite: Bool { favoritedAt != nil }
    public var isTrashed: Bool { trashedAt != nil }
}

public struct Highlight: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var itemId: String
    public var quote: String
    public var prefix: String
    public var suffix: String
    public var note: String
    public var color: String
    public var createdAt: String?
    public var updatedAt: String?

    public init(id: String = UUID().uuidString.lowercased(), itemId: String, quote: String, prefix: String, suffix: String, note: String = "", color: String = "amber", createdAt: String? = nil, updatedAt: String? = nil) {
        self.id = id
        self.itemId = itemId
        self.quote = quote
        self.prefix = prefix
        self.suffix = suffix
        self.note = note
        self.color = color
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    /// The web app's highlight colors, in its order.
    public static let colors = ["amber", "coral", "sage", "lavender", "plum"]
}

public struct Preferences: Codable, Hashable, Sendable {
    public var theme: String
    public var fontFamily: String
    public var fontSize: Double
    public var lineHeight: Double
    /// Extra space between letters, in em. Optional: servers from before
    /// it existed leave it out.
    public var letterSpacing: Double?
    public var columnWidth: String
    public var align: String

    public init(theme: String, fontFamily: String, fontSize: Double, lineHeight: Double, letterSpacing: Double?, columnWidth: String, align: String) {
        self.theme = theme
        self.fontFamily = fontFamily
        self.fontSize = fontSize
        self.lineHeight = lineHeight
        self.letterSpacing = letterSpacing
        self.columnWidth = columnWidth
        self.align = align
    }

    public static let standard = Preferences(theme: "auto", fontFamily: "charter", fontSize: 18, lineHeight: 1.65, letterSpacing: 0, columnWidth: "standard", align: "left")

    /// Limits from src/lib/preferences.ts.
    public static let fontSizeRange: ClosedRange<Double> = 15...26
    public static let lineHeightRange: ClosedRange<Double> = 1.5...1.85
    public static let letterSpacingRange: ClosedRange<Double> = -0.02...0.08
    public static let themes = ["light", "warm", "dark", "auto"]
    public static let fonts = ["charter", "newsreader", "lora", "bitter", "inter", "atkinson"]
    public static let columnWidths = ["cozy", "standard", "wide"]

    /// The reading column in points, as in COLUMN_WIDTH.
    public var columnPoints: Double {
        switch columnWidth {
        case "cozy", "narrow": return 600
        case "wide": return 760
        default: return 672
        }
    }
}

public struct ItemRow: Codable, Hashable, Identifiable, Sendable {
    public var item: Item
    public var source: Source
    public var state: ItemState
    public var highlightCount: Int

    public init(item: Item, source: Source, state: ItemState, highlightCount: Int) {
        self.item = item
        self.source = source
        self.state = state
        self.highlightCount = highlightCount
    }

    public var id: String { item.id }
}

/// One article and its highlights, from GET /v1/highlights. Highlights are in
/// reading order; groups come most recently highlighted first.
public struct HighlightGroup: Codable, Hashable, Identifiable, Sendable {
    public var item: Item
    public var source: Source
    public var state: ItemState
    public var highlightCount: Int
    public var highlights: [Highlight]
    public var highlightedAt: String

    public var id: String { item.id }
    public var row: ItemRow { ItemRow(item: item, source: source, state: state, highlightCount: highlightCount) }

    /// The highlights as Markdown: a quote block each, its note under it, and
    /// a link to the article at the end.
    public func markdown(_ only: [Highlight]? = nil) -> String {
        var lines: [String] = []
        for highlight in only ?? highlights {
            if !lines.isEmpty { lines.append("") }
            lines.append(highlight.markdown)
        }
        let url = item.canonicalUrl.isEmpty ? item.actionUrl : item.canonicalUrl
        lines += ["", url.isEmpty ? "— \(item.title)" : "— [\(item.title)](\(url))"]
        return lines.joined(separator: "\n")
    }
}

extension Highlight {
    /// The quote as a Markdown block quote, with the note under it.
    public var markdown: String {
        var text = "> " + quote.replacingOccurrences(of: "\n", with: "\n> ")
        if !note.isEmpty { text += "\n\n" + note }
        return text
    }
}

public struct FeedPage: Codable, Hashable, Sendable {
    public var day: String
    public var prevDay: String?
    public var nextDay: String?
    public var earliest: String?
    public var latest: String?
    public var counts: [String: Int]
    public var items: [ItemRow]
}

public struct ItemDetail: Codable, Hashable, Sendable {
    public var item: Item
    public var source: Source
    public var state: ItemState
    public var highlights: [Highlight]

    public var row: ItemRow { ItemRow(item: item, source: source, state: state, highlightCount: highlights.count) }
}

/// A feed folder. Inbox (`fld_inbox`) is everything not routed elsewhere.
public struct Folder: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var position: Int
    public var isInbox: Bool

    public static let inboxID = "fld_inbox"
}

public struct SessionStatus: Codable, Sendable {
    public var authenticated: Bool
    public var authRequired: Bool
}

public struct SyncStatus: Codable, Sendable {
    public var running: Bool
    public var total: Int
    public var completed: Int
    public var failed: Int
    public var errors: [String]?
}

public struct SourceSyncResult: Codable, Sendable {
    public var synced: Int
    public var notModified: Int
    public var failed: Int
    public var itemsAdded: Int
}

public struct ImportResult: Codable, Sendable {
    public var added: Int
    public var skipped: Int
    public var total: Int
}

/// The body of POST /v1/ingest for a page sent from the share sheet, a
/// Service, or a Shortcut. Same shape the Chrome extension sends.
public struct IngestBody: Encodable, Sendable {
    public struct InitialState: Encodable, Sendable {
        public var inLater: Bool?
        public var readAt: String?
        public init(inLater: Bool? = nil, readAt: String? = nil) {
            self.inLater = inLater
            self.readAt = readAt
        }
    }

    public var canonicalUrl: String
    public var title: String
    public var openMode: String
    public var author: String?
    public var excerpt: String?
    public var contentHtml: String?
    public var metadata: [String: String]
    public var initialState: InitialState

    public init(canonicalUrl: String, title: String, openMode: String, author: String? = nil, excerpt: String? = nil, contentHtml: String? = nil, metadata: [String: String] = [:], initialState: InitialState) {
        self.canonicalUrl = canonicalUrl
        self.title = title
        self.openMode = openMode
        self.author = author
        self.excerpt = excerpt
        self.contentHtml = contentHtml
        self.metadata = metadata
        self.initialState = initialState
    }
}
