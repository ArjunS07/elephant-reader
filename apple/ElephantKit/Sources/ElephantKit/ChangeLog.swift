import Foundation

/// What was done on this device, in order: changes waiting to be sent, and
/// those the server has taken, kept because older copies of its data don't
/// have them yet.
///
/// Everything the apps show is a copy of the server's data, from a request
/// made at some moment, plus this log: the changes that copy is too old to
/// include are applied on top. It is the same rule for a list that just
/// loaded, one cached last week and an article downloaded for a flight.
public struct ChangeLog: Codable, Sendable {
    public struct Entry: Codable, Identifiable, Sendable {
        public var id = UUID()
        public var change: Change
        public var made: Date
        /// When the server took it, or nil while it waits.
        public var settled: Date?

        /// Whether a copy requested at a time may lack this change.
        func missing(from asked: Date) -> Bool { settled.map { $0 > asked } ?? true }
    }

    /// An item as the server last had it, and when that was asked for.
    public struct Snapshot: Codable, Sendable {
        public var row: ItemRow
        public var asked: Date
    }

    public private(set) var entries: [Entry] = []
    /// The items the changes are about, so a list can show one it didn't
    /// load: saved to Later on a plane, say.
    public var items: [String: Snapshot] = [:]

    public init() {}

    public var pending: [Entry] { entries.filter { $0.settled == nil } }

    // MARK: Writing

    /// Adds a change. One that only replaces the last change to the same
    /// thing takes its place, unless that is already on its way (sending).
    mutating func record(_ change: Change, at now: Date, sending: Set<UUID> = []) {
        if let last = entries.lastIndex(where: { $0.change.subject == change.subject }),
           entries[last].settled == nil, !sending.contains(entries[last].id),
           let merged = entries[last].change.merged(with: change) {
            entries[last].change = merged
            entries[last].made = now
            return
        }
        entries.append(Entry(change: change, made: now))
    }

    mutating func settle(_ id: UUID, at now: Date) {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return }
        entries[index].settled = now
        // One reading position per article is enough to keep.
        guard case .state(let item, let patch) = entries[index].change, patch.isProgress else { return }
        entries.removeAll { entry in
            guard entry.id != id, entry.settled != nil, case .state(item, let old) = entry.change else { return false }
            return old.isProgress
        }
    }

    /// Takes back a change the server refused.
    mutating func drop(_ id: UUID) {
        entries.removeAll { $0.id == id }
    }

    /// Forgets settled changes once every copy worth showing has them.
    mutating func prune(now: Date, keep: Int = 500, days: Double = 60) {
        let cutoff = now.addingTimeInterval(-days * 86_400)
        var extra = entries.count { $0.settled != nil } - keep
        entries.removeAll { entry in
            guard let settled = entry.settled else { return false }
            extra -= 1
            return extra >= 0 || settled < cutoff
        }
        var used = Set<String>()
        for case .state(let item, _) in entries.lazy.map(\.change) { used.insert(item) }
        items = items.filter { used.contains($0.key) }
    }

    // MARK: Reading

    func state(_ id: String, from state: ItemState, asked: Date) -> ItemState {
        entries.reduce(state) { state, entry in
            guard case .state(id, let patch) = entry.change, entry.missing(from: asked) else { return state }
            return patch.applied(to: state, at: Formatting.timestamp(entry.made))
        }
    }

    func highlights(_ item: String, from highlights: [Highlight], asked: Date) -> [Highlight] {
        entries.reduce(into: highlights) { list, entry in
            guard entry.missing(from: asked) else { return }
            switch entry.change {
            case .addHighlight(let highlight) where highlight.itemId == item:
                if !list.contains(where: { $0.id == highlight.id }) { list.append(highlight) }
            case .editHighlight(let id, _, let note, let color):
                guard let index = list.firstIndex(where: { $0.id == id }) else { return }
                if let note { list[index].note = note }
                if let color { list[index].color = color }
            case .removeHighlight(let id, _):
                list.removeAll { $0.id == id }
            default: break
            }
        }
    }

    func preferences(from preferences: Preferences, asked: Date) -> Preferences {
        entries.reduce(preferences) { prefs, entry in
            guard case .preferences(let patch) = entry.change, entry.missing(from: asked) else { return prefs }
            return prefs.applying(patch)
        }
    }

    /// Items whose place in a list changed here, and when: the future while
    /// it waits to be sent.
    var moved: [String: Date] {
        entries.reduce(into: [:]) { out, entry in
            guard case .state(let item, let patch) = entry.change, !patch.isProgress else { return }
            out[item] = entry.settled ?? .distantFuture
        }
    }

    /// Highlights added here that a copy lacks, by article.
    func addedHighlights(since asked: Date) -> Set<String> {
        entries.reduce(into: []) { out, entry in
            if case .addHighlight(let highlight) = entry.change, entry.missing(from: asked) { out.insert(highlight.itemId) }
        }
    }
}

extension Preferences {
    /// These preferences with some fields changed, by their JSON names.
    public func applying(_ patch: [String: JSONValue]) -> Preferences {
        guard let data = try? JSONEncoder().encode(self),
              let fields = try? JSONDecoder().decode([String: JSONValue].self, from: data),
              let merged = try? JSONEncoder().encode(fields.merging(patch) { $1 }),
              let next = try? JSONDecoder().decode(Preferences.self, from: merged) else { return self }
        return next
    }
}
