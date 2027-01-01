import Foundation
import Testing
@testable import ElephantKit

struct ScrollAnchorTests {
    private let anchor = ScrollAnchor(rows: [.init(id: "b", top: 70), .init(id: "a", top: -12), .init(id: "c", top: 150)])

    @Test func findsTheTopmostRowStillInTheList() {
        #expect(anchor.row(in: ["c", "b", "a"])?.id == "a")
        // The top row was read and left Later.
        #expect(anchor.row(in: ["x", "b", "c"]) == .init(id: "b", top: 70))
        #expect(anchor.row(in: ["x"]) == nil)
    }

    @Test func keepsTheListsUsedLast() throws {
        var anchors = ScrollAnchors()
        for n in 0..<(ScrollAnchors.limit + 1) { anchors["list\(n)"] = anchor }
        #expect(anchors["list0"] == nil)
        #expect(anchors["list1"] == anchor)
        anchors["list2"] = nil
        #expect(anchors["list2"] == nil)
        let copy = try JSONDecoder().decode(ScrollAnchors.self, from: JSONEncoder().encode(anchors))
        #expect(copy == anchors)
    }
}
