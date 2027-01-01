import Foundation
import Testing
@testable import ElephantKit

struct LoadedTests {
    private typealias List = Loaded<String, [Int]>

    @Test func aListNobodyFetchedIsNeverEmpty() {
        var list = List()
        #expect(list.status(for: "read", isEmpty: true) == .loading)
        list.show([], for: "read", asked: .now)
        #expect(list.status(for: "read", isEmpty: true) == .empty)
        // The bug: Read had loaded, so Highlights said it was empty.
        #expect(list.status(for: "highlights", isEmpty: true) == .loading)
        #expect(!list.answers("highlights"))
    }

    @Test func aFailureIsNotEmpty() {
        var list = List()
        list.fail("offline", for: "later")
        #expect(list.status(for: "later", isEmpty: true) == .failed("offline"))
        #expect(list.status(for: "read", isEmpty: true) == .loading)
        list.start("later")
        #expect(list.status(for: "later", isEmpty: true) == .loading)
    }

    @Test func aSavedCopyShowsButProvesNothing() {
        var list = List()
        list.show([], for: "later", asked: .distantPast, saved: true)
        #expect(list.status(for: "later", isEmpty: true) == .loading)
        list.show([1], for: "later", asked: .distantPast, saved: true)
        #expect(list.status(for: "later", isEmpty: false) == .rows)
        // The refresh failed: what was saved stays.
        list.fail("offline", for: "later")
        #expect(list.status(for: "later", isEmpty: false) == .rows)
        #expect(list.status(for: "later", isEmpty: true) == .failed("offline"))
    }

    @Test func anotherAnswerStandsInOnlyUntilAFailure() {
        var list = List()
        list.show([1, 2], for: "sea", asked: .now)
        #expect(list.shown(for: "seas") == nil)
        #expect(list.shown(for: "seas", standIn: { $0.hasPrefix("sea") }) == [1, 2])
        // None of them match: still waiting, not empty.
        #expect(list.status(for: "seas", isEmpty: true) == .loading)
        list.fail("offline", for: "seas")
        #expect(list.shown(for: "seas", standIn: { _ in true }) == nil)
        #expect(list.shown(for: "sea") == [1, 2])
    }

    @Test func aRefreshKeepsWhatIsKnown() {
        var list = List()
        list.show([], for: "later", asked: .now)
        list.start("later")
        #expect(list.status(for: "later", isEmpty: true) == .empty)
        #expect(list.revision == 1)
    }
}
