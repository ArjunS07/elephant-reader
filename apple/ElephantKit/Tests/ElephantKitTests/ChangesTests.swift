import Foundation
import Testing
@testable import ElephantKit

/// Changes made here against copies of the server's data of every age. The
/// server is a stand-in that can be offline, and applies patches as the real
/// one does.
@MainActor
struct ChangesTests {
    final class Server: @unchecked Sendable {
        var online = true
        var states: [String: ItemState] = [:]
        var received: [Change] = []
        /// Answers only this many changes of the next batch.
        var stopAfter: Int?

        func apply(_ changes: [OutgoingChange]) throws -> [ChangeResult] {
            guard online else { throw APIError(status: 0, message: "offline") }
            let taken = changes.prefix(stopAfter ?? .max)
            stopAfter = nil
            return taken.map { outgoing in
                received.append(outgoing.change)
                guard case .state(let id, let patch) = outgoing.change else { return ChangeResult(status: 200) }
                guard let state = states[id] else { return ChangeResult(status: 404, error: "not found") }
                states[id] = patch.applied(to: state, at: "2026-12-10T00:00:00Z")
                return ChangeResult(status: 200, state: states[id])
            }
        }
    }

    let server = Server()
    let file = FileManager.default.temporaryDirectory.appending(path: "changes-\(UUID().uuidString).json")

    func open() -> Changes {
        let server = server
        return Changes(file: file, watchesNetwork: false, send: { try server.apply($0) })
    }

    func row(_ id: String, _ state: ItemState = ItemState()) throws -> ItemRow {
        let json = """
        {"item": {"id": "\(id)", "sourceId": "s", "externalId": "e", "canonicalUrl": "https://a.example", "title": "\(id)", "author": "",
          "publishedAt": "2026-12-01T00:00:00Z", "publishedDay": "2026-12-01", "openMode": "reader", "actionUrl": "https://a.example",
          "plainText": "", "metadata": {}},
         "source": {"id": "s", "name": "Harbor", "sourceType": "rss", "folder": "RSS", "defaultOpenMode": "reader", "defaultQueue": "feed", "enabled": true},
         "state": {"inLater": false, "readProgress": 0}, "highlightCount": 0}
        """
        var row = try JSONDecoder().decode(ItemRow.self, from: Data(json.utf8))
        row.state = state
        server.states[id] = state
        return row
    }

    func later(_ id: String, _ day: Int) throws -> ItemRow {
        try row(id, ItemState(inLater: true, savedAt: "2026-12-0\(day)T00:00:00Z"))
    }

    /// What the server's Later list holds now.
    func fetch(_ rows: [ItemRow]) -> [ItemRow] {
        rows.compactMap { row in
            var row = row
            row.state = server.states[row.id] ?? row.state
            return row.state.inLater ? row : nil
        }
    }

    @Test func patchesFollowTheShelf() throws {
        for entry in try ShelfTests.spec().states {
            let state = ShelfTests.state(entry.state)
            for action in Shelf.Action.allCases {
                let now = "2026-12-02T00:00:00Z"
                let after = Shelf.patch(action, now: now).applied(to: state, at: now)
                let back = StatePatch(from: after, to: state)
                #expect(back.applied(to: after, at: now).inLater == state.inLater)
                var undone = back.applied(to: after, at: now)
                // Trashing again dates it again; everything else returns as it was.
                undone.trashedAt = undone.trashedAt == nil ? nil : state.trashedAt
                #expect(undone == state, "\(entry.state) \(action)")
                let wire = try JSONEncoder().encode(Change.state(itemId: "a", patch: back))
                #expect(try JSONDecoder().decode(Change.self, from: wire) == .state(itemId: "a", patch: back))
            }
        }
    }

    /// The reported bug: finish an article offline, close the app, come back.
    @Test func finishingOfflineSurvivesAndArrives() async throws {
        let rows = [try later("a", 3), try later("b", 2)]
        let cached = Date.now
        server.online = false
        var changes: Changes? = open()
        changes!.remember(rows, asked: cached)
        changes!.setProgress("a", 0.5, from: rows[0].state, show: false)
        #expect(changes!.states["a"]?.readProgress == 0)
        changes!.setProgress("a", 1, from: rows[0].state, show: true)
        #expect(changes!.states["a"]?.readProgress == 1)
        changes!.change("a", Shelf.patch(.read, now: "2026-12-09T00:00:00Z"), from: rows[0].state)
        await changes!.flushed()
        #expect(changes!.states["a"]?.isRead == true)
        changes!.saved()
        changes = nil

        // Still offline, from the list as it was cached.
        let reopened = open()
        reopened.remember(rows, asked: cached)
        #expect(reopened.states["a"]?.isRead == true)
        #expect(reopened.states["a"]?.readProgress == 1)
        #expect(reopened.rows(rows, in: .later, asked: cached).map(\.id) == ["b"])

        server.online = true
        await reopened.flushed()
        #expect(server.states["a"]?.isRead == true)
        #expect(server.states["a"]?.readProgress == 1)
        #expect(!reopened.hasPending)
        // Sent, but the cached list is older than that.
        reopened.saved()
        let again = open()
        again.remember(rows, asked: cached)
        #expect(again.rows(rows, in: .later, asked: cached).map(\.id) == ["b"])
    }

    /// The other reported bug: read, refresh, undo.
    @Test func undoAfterRefreshReturnsToItsPlace() async throws {
        let all = [try later("a", 3), try later("b", 2), try later("c", 1)]
        let changes = open()
        changes.remember(all, asked: .now)
        let undo = try #require(changes.change("b", Shelf.patch(.read, now: "2026-12-09T00:00:00Z"), from: all[1].state))
        await changes.flushed()
        let asked = Date.now
        let rows = fetch(all)
        changes.remember(rows, asked: asked)
        #expect(rows.map(\.id) == ["a", "c"])
        changes.change("b", undo, from: all[1].state)
        #expect(changes.rows(rows, in: .later, asked: asked).map(\.id) == ["a", "b", "c"])
        await changes.flushed()
        #expect(changes.rows(rows, in: .later, asked: asked).map(\.id) == ["a", "b", "c"])
        #expect(server.states["b"]?.savedAt == all[1].state.savedAt)
        #expect(changes.change("b", undo, from: all[1].state) == nil)
    }

    @Test func aTrashedFeedRowKeepsItsPlace() async throws {
        let all = [try row("a"), try row("b"), try row("c")]
        let changes = open()
        changes.remember(all, asked: .now)
        let undo = try #require(changes.change("b", StatePatch(trash: true), from: all[1].state))
        await changes.flushed()
        let asked = Date.now
        let rows = changes.keeping(all, in: [all[0], all[2]], asked: asked)
        #expect(changes.rows(rows, in: .feed, asked: asked).map(\.id) == ["a", "c"])
        changes.change("b", undo, from: all[1].state)
        #expect(changes.rows(rows, in: .feed, asked: asked).map(\.id) == ["a", "b", "c"])
    }

    /// A list asked for before a change, arriving after it.
    @Test func aLateListDoesNotUndoAChange() async throws {
        let all = [try later("a", 3)]
        let changes = open()
        changes.remember(all, asked: .now)
        let asked = Date.now
        changes.change("a", Shelf.patch(.read, now: "2026-12-09T00:00:00Z"), from: all[0].state)
        await changes.flushed()
        changes.remember(all, asked: asked)
        #expect(changes.states["a"]?.isRead == true)
        // One asked for since is the server's word: unread on the phone, say.
        changes.remember(all, asked: .now)
        #expect(changes.states["a"]?.isRead == false)
    }

    @Test func refusedChangesAreTakenBackAloneAndTheRestGoOn() async throws {
        let gone = try row("gone"), kept = try row("kept")
        server.states["gone"] = nil
        server.stopAfter = 1
        let changes = open()
        var errors = 0
        changes.refused = { _ in errors += 1 }
        changes.remember([gone, kept], asked: .now)
        changes.change("gone", StatePatch(favorite: true), from: gone.state)
        changes.change("kept", StatePatch(favorite: true), from: kept.state)
        await changes.flushed()
        #expect(changes.states["gone"]?.isFavorite == false)
        #expect(changes.states["kept"]?.isFavorite == true)
        #expect(errors == 1)
        #expect(changes.hasPending)
        await changes.flushed()
        #expect(server.states["kept"]?.isFavorite == true)
        #expect(!changes.hasPending)
    }

    @Test func highlightsAndPreferencesWaitToo() async throws {
        let article = try row("a")
        server.online = false
        let asked = Date.now
        let changes = open()
        changes.remember([article], asked: asked)
        let highlight = Highlight(id: "h", itemId: "a", quote: "q", prefix: "", suffix: "")
        changes.add(highlight)
        changes.edit(highlight, note: "n")
        changes.edit(highlight, note: "note")
        changes.edit(highlight, color: "sage")
        changes.setPreferences(["theme": .string("dark")])
        changes.setPreferences(["fontSize": .number(20)])
        await changes.flushed()
        changes.saved()
        let reopened = open()
        let shown = reopened.highlights("a", from: [], asked: asked)
        #expect(shown.map(\.note) == ["note"] && shown.map(\.color) == ["sage"])
        #expect(reopened.groups([], asked: asked).isEmpty)
        reopened.change("a", StatePatch(favorite: true), from: article.state)
        let prefs = reopened.preferences(.standard, asked: asked)
        #expect(prefs.theme == "dark" && prefs.fontSize == 20 && prefs.fontFamily == Preferences.standard.fontFamily)
        #expect(changes.groups([], asked: asked).map(\.id) == ["a"])
        #expect(changes.groups([], color: "coral", asked: asked).isEmpty)

        server.online = true
        await reopened.flushed()
        #expect(server.received.count == 4)
        reopened.remove(highlight)
        #expect(reopened.highlights("a", from: [highlight], asked: asked).isEmpty)
    }

    @Test func theLogStaysSmall() throws {
        var log = ChangeLog()
        let now = Date.now
        for i in 0..<40 {
            log.record(.state(itemId: "a", patch: StatePatch(readProgress: Double(i) / 40)), at: now)
            log.settle(log.entries.last!.id, at: now)
        }
        #expect(log.entries.count == 1)
        for i in 0..<20 {
            log.record(.state(itemId: "i\(i)", patch: StatePatch(favorite: true)), at: now)
            if i < 19 { log.settle(log.entries.last!.id, at: now) }
        }
        log.prune(now: now, keep: 5)
        #expect(log.entries.count == 6)
        #expect(log.pending.count == 1)
        log.prune(now: now.addingTimeInterval(61 * 86_400))
        #expect(log.entries.count == 1)
    }
}
