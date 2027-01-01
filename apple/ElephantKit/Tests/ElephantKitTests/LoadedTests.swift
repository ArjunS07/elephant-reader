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

    @Test func aRefreshKeepsWhatIsKnown() {
        var list = List()
        list.show([], for: "later", asked: .now)
        list.start("later")
        #expect(list.status(for: "later", isEmpty: true) == .empty)
        #expect(list.revision == 1)
    }
}
