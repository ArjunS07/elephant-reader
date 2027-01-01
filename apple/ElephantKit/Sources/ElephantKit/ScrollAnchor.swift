import Foundation

/// A place in a list: the rows at the top of the screen and how far each sits
/// below the list's top edge. Rows rather than a distance, so it still means the same
/// place after the list refreshes, the text size changes or the app restarts;
/// several of them, so it survives the top one leaving the list.
public struct ScrollAnchor: Codable, Hashable, Sendable {
    public struct Row: Codable, Hashable, Sendable {
        public var id: String
        /// Points from the top of the list's frame, including what bars
        /// cover: they come and go around an article, the frame doesn't.
        public var top: Double

        public init(id: String, top: Double) {
            self.id = id
            self.top = top
        }
    }

    public private(set) var rows: [Row]

    public init(rows: [Row]) {
        self.rows = Array(rows.sorted { $0.top < $1.top }.prefix(8))
    }

    /// The topmost row that is still in the list.
    public func row(in ids: [String]) -> Row? {
        let ids = Set(ids)
        return rows.first { ids.contains($0.id) }
    }
}

/// The places in the lists used last. A list that isn't here is at its top.
public struct ScrollAnchors: Codable, Hashable, Sendable {
    private struct Entry: Codable, Hashable, Sendable {
        var key: String
        var anchor: ScrollAnchor
    }

    /// Oldest first. Each day of the feed is a list of its own, so this
    /// needs a limit.
    private var entries: [Entry] = []
    public static let limit = 24

    public init() {}

    public subscript(key: String) -> ScrollAnchor? {
        get { entries.first { $0.key == key }?.anchor }
        set {
            entries.removeAll { $0.key == key }
            if let newValue { entries.append(Entry(key: key, anchor: newValue)) }
            if entries.count > Self.limit { entries.removeFirst(entries.count - Self.limit) }
        }
    }
}
