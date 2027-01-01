import Foundation

/// One thing the reader did. Encodes as POST /v1/changes takes it.
public enum Change: Codable, Hashable, Sendable {
    case state(itemId: String, patch: StatePatch)
    case addHighlight(highlight: Highlight)
    case editHighlight(id: String, itemId: String, note: String?, color: String?)
    case removeHighlight(id: String, itemId: String)
    case preferences(patch: [String: JSONValue])

    /// This change and the one after it as a single change, where the later
    /// simply replaces the earlier: reading position, a note being typed, a
    /// slider. nil where both have to happen.
    func merged(with next: Change) -> Change? {
        switch (self, next) {
        case (.state(let item, let old), .state(let other, let new)) where item == other && old.isProgress && new.isProgress:
            return next
        case (.editHighlight(let id, let item, let note, let color), .editHighlight(let other, _, let newNote, let newColor)) where id == other:
            return .editHighlight(id: id, itemId: item, note: newNote ?? note, color: newColor ?? color)
        case (.preferences(let old), .preferences(let new)):
            return .preferences(patch: old.merging(new) { $1 })
        default:
            return nil
        }
    }

    /// What the change is about. Changes with different subjects don't
    /// affect each other, so their order doesn't matter.
    var subject: String {
        switch self {
        case .state(let itemId, _): return "item:\(itemId)"
        case .addHighlight(let highlight): return "highlight:\(highlight.id)"
        case .editHighlight(let id, _, _, _), .removeHighlight(let id, _): return "highlight:\(id)"
        case .preferences: return "preferences"
        }
    }
}

/// A change to an item's state: only the fields set here change. readAt uses
/// a double optional so the patch can send an explicit null (mark unread).
public struct StatePatch: Codable, Hashable, Sendable {
    public var inLater: Bool?
    /// The original time, when an undo puts an item back in Later, so it
    /// returns to its place. Likewise favoritedAt.
    public var savedAt: String?
    public var readAt: String??
    public var readProgress: Double?
    public var favorite: Bool?
    public var favoritedAt: String?
    public var trash: Bool?

    public init(inLater: Bool? = nil, savedAt: String? = nil, readAt: String?? = nil, readProgress: Double? = nil, favorite: Bool? = nil, favoritedAt: String? = nil, trash: Bool? = nil) {
        self.inLater = inLater
        self.savedAt = savedAt
        self.readAt = readAt
        self.readProgress = readProgress
        self.favorite = favorite
        self.favoritedAt = favoritedAt
        self.trash = trash
    }

    /// What takes an item from one state to another. Undo is the patch back.
    public init(from old: ItemState, to new: ItemState) {
        self.init()
        if old.inLater != new.inLater {
            inLater = new.inLater
            savedAt = new.savedAt
        }
        if old.readAt != new.readAt { readAt = .some(new.readAt) }
        if old.readProgress != new.readProgress { readProgress = new.readProgress }
        if old.isFavorite != new.isFavorite {
            favorite = new.isFavorite
            favoritedAt = new.favoritedAt
        }
        if old.isTrashed != new.isTrashed { trash = new.isTrashed }
    }

    public var isEmpty: Bool { self == StatePatch() }

    /// Only moves the reading position, which no list is built from.
    var isProgress: Bool { readProgress != nil && self == StatePatch(readProgress: readProgress) }

    /// The state after this patch, by the server's rules (PatchState).
    public func applied(to state: ItemState, at now: String) -> ItemState {
        var patch = self
        var s = state
        // A trashed item is frozen: only restoring it, or saving it to
        // Later, which restores it, changes it.
        if s.isTrashed, trash != false, inLater != true {
            patch.inLater = nil
            patch.readAt = nil
            patch.favorite = nil
        }
        if let favorite = patch.favorite { s.favoritedAt = favorite ? s.favoritedAt ?? patch.favoritedAt ?? now : nil }
        if let inLater = patch.inLater {
            s.inLater = inLater
            s.savedAt = inLater ? s.savedAt ?? patch.savedAt ?? now : nil
            if inLater { s.trashedAt = nil }
        }
        if let readAt = patch.readAt { s.readAt = readAt }
        if let trash = patch.trash { s.trashedAt = trash ? s.trashedAt ?? now : nil }
        if let readProgress = patch.readProgress { s.readProgress = readProgress }
        // Read and Later exclude each other; the change decides.
        if s.inLater, s.isRead {
            if patch.inLater == true, (patch.readAt ?? nil) == nil {
                s.readAt = nil
            } else {
                s.inLater = false
                s.savedAt = nil
            }
        }
        return s
    }

    enum CodingKeys: String, CodingKey { case inLater, savedAt, readAt, readProgress, favorite, favoritedAt, trash }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        inLater = try container.decodeIfPresent(Bool.self, forKey: .inLater)
        savedAt = try container.decodeIfPresent(String.self, forKey: .savedAt)
        readAt = container.contains(.readAt) ? .some(try container.decodeIfPresent(String.self, forKey: .readAt)) : nil
        readProgress = try container.decodeIfPresent(Double.self, forKey: .readProgress)
        favorite = try container.decodeIfPresent(Bool.self, forKey: .favorite)
        favoritedAt = try container.decodeIfPresent(String.self, forKey: .favoritedAt)
        trash = try container.decodeIfPresent(Bool.self, forKey: .trash)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(inLater, forKey: .inLater)
        try container.encodeIfPresent(savedAt, forKey: .savedAt)
        if let readAt { try container.encode(readAt, forKey: .readAt) }
        try container.encodeIfPresent(readProgress, forKey: .readProgress)
        try container.encodeIfPresent(favorite, forKey: .favorite)
        try container.encodeIfPresent(favoritedAt, forKey: .favoritedAt)
        try container.encodeIfPresent(trash, forKey: .trash)
    }
}

/// A change on its way to the server. age is how many seconds ago it was
/// made, which holds even if the device's clock is wrong.
public struct OutgoingChange: Encodable, Sendable {
    public var age: Double
    public var change: Change
}

public struct ChangeResult: Decodable, Sendable {
    public var status: Int
    public var error: String?
    public var state: ItemState?
    public var preferences: Preferences?

    public init(status: Int, error: String? = nil, state: ItemState? = nil, preferences: Preferences? = nil) {
        self.status = status
        self.error = error
        self.state = state
        self.preferences = preferences
    }
}
