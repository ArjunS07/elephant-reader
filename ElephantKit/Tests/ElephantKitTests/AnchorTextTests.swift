import Foundation
import Testing
@testable import ElephantKit

struct AnchorTextTests {
    @Test func excludedRangesAreLeftOut() {
        // "• " is a bullet the renderer adds.
        let rendered = "Title\nIntro text.\n• first item\n• second item"
        let ns = rendered as NSString
        let excluded = [
            ns.range(of: "Title\n"),
            NSRange(location: ns.range(of: "• first").location, length: 2),
            NSRange(location: ns.range(of: "• second").location, length: 2),
        ]
        let anchor = AnchorText(rendered: rendered, excluded: excluded)
        #expect(anchor.text == "Intro text.\nfirst item\nsecond item")
    }

    @Test func quoteRoundTrips() throws {
        let rendered = "Heading\nThe quick brown fox jumps over the lazy dog."
        let ns = rendered as NSString
        let anchor = AnchorText(rendered: rendered, excluded: [NSRange(location: 0, length: 8)])
        let selection = ns.range(of: " brown fox ")
        let quote = try #require(anchor.quote(forRendered: selection))
        #expect(quote.quote == "brown fox")
        #expect(quote.prefix == "The quick ")
        #expect(quote.suffix == " jumps over the lazy dog.")
        let found = try #require(anchor.locate(quote: quote.quote, prefix: quote.prefix, suffix: quote.suffix))
        #expect(ns.substring(with: found) == "brown fox")
    }

    @Test func repeatsChooseByContext() throws {
        let rendered = "one cat here. two cat there."
        let anchor = AnchorText(rendered: rendered, excluded: [])
        let found = try #require(anchor.locate(quote: "cat", prefix: "two ", suffix: " there"))
        #expect(found.location == (rendered as NSString).range(of: "two cat").location + 4)
    }

    @Test func whitespaceDifferencesStillMatch() throws {
        // The web page joined these paragraphs with "\n\n"; the renderer with one "\n".
        let rendered = "End of one.\nStart of two."
        let anchor = AnchorText(rendered: rendered, excluded: [])
        let found = try #require(anchor.locate(quote: "one.\n\nStart", prefix: "End of ", suffix: ""))
        #expect((rendered as NSString).substring(with: found) == "one.\nStart")
    }

    @Test func emojiUseUTF16Offsets() throws {
        let rendered = "🐘 elephants never forget 🐘"
        let anchor = AnchorText(rendered: rendered, excluded: [])
        let found = try #require(anchor.locate(quote: "never", prefix: "elephants ", suffix: ""))
        #expect((rendered as NSString).substring(with: found) == "never")
    }

    @Test func missingQuoteIsNil() {
        let anchor = AnchorText(rendered: "nothing to see", excluded: [])
        #expect(anchor.locate(quote: "absent", prefix: "", suffix: "") == nil)
    }
}
