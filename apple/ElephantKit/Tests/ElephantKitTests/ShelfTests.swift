import Foundation
import Testing
@testable import ElephantKit

/// Checks the Apple apps' shelf model against spec/library.json, which the
/// server generates from its real queries.
struct ShelfTests {
    struct Spec: Decodable {
        struct ListEntry: Decodable {
            var sortKey: String
            var fixed: [String: Bool]
        }
        struct StateEntry: Decodable {
            var state: Shelf.Facets
            var lists: [String]
            var available: [String]
            var apply: [String: Shelf.Facets]
        }
        var lists: [String: ListEntry]
        var states: [StateEntry]
    }

    static func spec() throws -> Spec {
        // apple/ElephantKit/Tests/ElephantKitTests/ShelfTests.swift → repo root
        var url = URL(fileURLWithPath: #filePath)
        for _ in 0..<5 { url.deleteLastPathComponent() }
        url.appendPathComponent("spec/library.json")
        return try JSONDecoder().decode(Spec.self, from: Data(contentsOf: url))
    }

    static func state(_ f: Shelf.Facets) -> ItemState {
        let at = "2026-12-01T00:00:00Z"
        return ItemState(inLater: f.later, savedAt: f.later ? at : nil, readAt: f.read ? at : nil, favoritedAt: f.favorite ? at : nil, trashedAt: f.trashed ? at : nil)
    }

    @Test func listsMatchTheServer() throws {
        let spec = try Self.spec()
        #expect(Set(spec.lists.keys) == Set(Shelf.List.allCases.map(\.rawValue)))
        for list in Shelf.List.allCases {
            let entry = try #require(spec.lists[list.rawValue])
            #expect(list.sortKey.rawValue == entry.sortKey)
            #expect(Dictionary(uniqueKeysWithValues: list.fixed.map { ($0.key.rawValue, $0.value) }) == entry.fixed)
        }
    }

    @Test func membershipMatchesTheServer() throws {
        for entry in try Self.spec().states {
            let lists = Shelf.List.allCases.filter { $0.contains(entry.state) }.map(\.rawValue)
            #expect(Set(lists) == Set(entry.lists), "\(entry.state)")
        }
    }

    @Test func actionsMatchPatchState() throws {
        for entry in try Self.spec().states {
            let state = Self.state(entry.state)
            #expect(Shelf.available(state).map(\.rawValue) == entry.available, "\(entry.state)")
            for action in Shelf.Action.allCases {
                let want = try #require(entry.apply[action.rawValue])
                #expect(Shelf.apply(entry.state, action) == want, "\(entry.state) \(action)")
                #expect(Shelf.Facets(Shelf.next(state, action, now: "2026-12-02T00:00:00Z")) == want, "\(entry.state) \(action)")
            }
        }
    }
}
