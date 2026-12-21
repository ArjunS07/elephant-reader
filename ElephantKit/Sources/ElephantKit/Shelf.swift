import Foundation

/// The library model: which lists an item belongs to, what each list sorts
/// by, which marks a row needs there, and what each action does. The server
/// (internal/shelf) and the web app (src/lib/shelf.ts) carry the same model,
/// and spec/library.json, generated from the server's real queries, keeps
/// the three in step (ShelfTests). See docs/library-model.md.
public enum Shelf {
    /// An item's state, reduced to what lists are built from.
    public struct Facets: Hashable, Codable, Sendable {
        public var read: Bool
        public var later: Bool
        public var favorite: Bool
        public var trashed: Bool

        public init(read: Bool = false, later: Bool = false, favorite: Bool = false, trashed: Bool = false) {
            self.read = read
            self.later = later
            self.favorite = favorite
            self.trashed = trashed
        }

        public init(_ state: ItemState) {
            self.init(read: state.isRead, later: state.inLater, favorite: state.isFavorite, trashed: state.isTrashed)
        }

        public subscript(facet: Facet) -> Bool {
            switch facet {
            case .read: return read
            case .later: return later
            case .favorite: return favorite
            case .trashed: return trashed
            }
        }

        /// Every state that can exist: Read and Later exclude each other.
        public static let valid: [Facets] = (0..<16).compactMap { bits in
            let f = Facets(read: bits & 1 != 0, later: bits & 2 != 0, favorite: bits & 4 != 0, trashed: bits & 8 != 0)
            return f.read && f.later ? nil : f
        }
    }

    public enum Facet: String, CaseIterable, Sendable {
        case read, later, favorite, trashed
    }

    public enum Action: String, CaseIterable, Codable, Sendable {
        case read, unread, later, unlater, favorite, unfavorite, trash, restore
    }

    public enum SortKey: String, Sendable {
        case publishedAt, savedAt, readAt, favoritedAt, trashedAt, highlightedAt
    }

    /// A list says only who belongs and what it sorts by; everything a row
    /// shows there is derived from that.
    public enum List: String, CaseIterable, Codable, Sendable {
        case feed, later, read, favorites, trash, search, highlights

        public var title: String {
            switch self {
            case .feed: return "Feed"
            case .later: return "Later"
            case .read: return "Read"
            case .favorites: return "Favorites"
            case .trash: return "Trash"
            case .search: return "Search"
            case .highlights: return "Highlights"
            }
        }

        public var sortKey: SortKey {
            switch self {
            case .feed, .search: return .publishedAt
            case .later: return .savedAt
            case .read: return .readAt
            case .favorites: return .favoritedAt
            case .trash: return .trashedAt
            case .highlights: return .highlightedAt
            }
        }

        public func contains(_ f: Facets) -> Bool {
            switch self {
            case .feed, .search, .highlights: return !f.trashed
            case .later: return f.later && !f.trashed
            case .read: return f.read && !f.trashed
            case .favorites: return f.favorite && !f.trashed
            case .trash: return f.trashed
            }
        }

        public func contains(_ state: ItemState) -> Bool { contains(Facets(state)) }

        /// The facets with the same value on every row the list can hold.
        public var fixed: [Facet: Bool] {
            let members = Facets.valid.filter(contains)
            var out: [Facet: Bool] = [:]
            for facet in Facet.allCases {
                let values = Set(members.map { $0[facet] })
                if values.count == 1, let value = values.first { out[facet] = value }
            }
            return out
        }

        /// A row marks a facet (dimmed when read, a star, a bookmark) only
        /// where it can differ from the rows around it.
        public func showsMark(_ facet: Facet) -> Bool { fixed[facet] == nil }

        /// Excerpts help decide what to read; a list of things already
        /// read drops them.
        public var showsExcerpt: Bool { fixed[.read] != true }

        /// The time a row shows: the one its list sorts by.
        public func date(_ row: ItemRow, _ state: ItemState, highlightedAt: String? = nil) -> String {
            let value: String?
            switch sortKey {
            case .publishedAt: value = nil
            case .savedAt: value = state.savedAt
            case .readAt: value = state.readAt
            case .favoritedAt: value = state.favoritedAt
            case .trashedAt: value = state.trashedAt
            case .highlightedAt: value = highlightedAt
            }
            return value ?? row.item.publishedAt
        }

        /// The action takes the item out of this list.
        public func leaves(_ state: ItemState, _ action: Action) -> Bool {
            let f = Facets(state)
            return contains(f) && !contains(Shelf.apply(f, action))
        }
    }

    /// What an action does. A trashed item is frozen: only Restore, or
    /// saving it to Later (which restores it), changes it. The server
    /// applies the same rule.
    public static func apply(_ f: Facets, _ action: Action) -> Facets {
        if f.trashed && action != .restore && action != .later { return f }
        var f = f
        switch action {
        case .read: f.read = true; f.later = false
        case .unread: f.read = false
        case .later: f.later = true; f.read = false; f.trashed = false
        case .unlater: f.later = false
        case .favorite: f.favorite = true
        case .unfavorite: f.favorite = false
        case .trash: f.trashed = true
        case .restore: f.trashed = false
        }
        return f
    }

    /// The actions any surface may offer: those that change the item. A
    /// trashed item offers Restore alone.
    public static func available(_ state: ItemState) -> [Action] {
        let f = Facets(state)
        if f.trashed { return [.restore] }
        return Action.allCases.filter { $0 != .restore && apply(f, $0) != f }
    }

    public static func can(_ state: ItemState, _ action: Action) -> Bool {
        available(state).contains(action)
    }

    /// Whichever of a pair (a key, a toggle button) the item takes.
    public static func toggle(_ state: ItemState, _ on: Action, _ off: Action) -> Action? {
        if can(state, on) { return on }
        if can(state, off) { return off }
        return nil
    }

    /// The optimistic state after an action, with timestamps.
    public static func next(_ state: ItemState, _ action: Action, now: String) -> ItemState {
        if state.isTrashed && action != .restore && action != .later { return state }
        var s = state
        switch action {
        case .read: s.readAt = now; s.inLater = false; s.savedAt = nil
        case .unread: s.readAt = nil
        case .later: s.inLater = true; s.savedAt = s.savedAt ?? now; s.readAt = nil; s.trashedAt = nil
        case .unlater: s.inLater = false; s.savedAt = nil
        case .favorite: s.favoritedAt = s.favoritedAt ?? now
        case .unfavorite: s.favoritedAt = nil
        case .trash: s.trashedAt = s.trashedAt ?? now
        case .restore: s.trashedAt = nil
        }
        return s
    }

    /// What the server is sent for an action.
    public static func patch(_ action: Action, now: String) -> APIClient.StatePatch {
        switch action {
        case .read: return .init(readAt: .some(now))
        case .unread: return .init(readAt: .some(nil))
        case .later: return .init(inLater: true, readAt: .some(nil))
        case .unlater: return .init(inLater: false)
        case .favorite: return .init(favorite: true)
        case .unfavorite: return .init(favorite: false)
        case .trash: return .init(trash: true)
        case .restore: return .init(trash: false)
        }
    }
}
