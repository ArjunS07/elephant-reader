import Foundation
import Testing
@testable import ElephantKit

struct HighlightGroupTests {
    @Test func markdownQuotesEachHighlightAndLinksTheArticle() throws {
        let json = """
        {"item":{"id":"i1","sourceId":"s1","externalId":"e","canonicalUrl":"https://example.com/a","title":"The Latency Budget","author":"","publishedAt":"2026-12-01T00:00:00Z","publishedDay":"2026-12-01","openMode":"reader","actionUrl":"https://example.com/a","plainText":"","metadata":{}},
         "source":{"id":"s1","name":"Harbor","sourceType":"rss","folder":"RSS","defaultOpenMode":"reader","defaultQueue":"feed","config":{},"enabled":true},
         "state":{"itemId":"i1","inLater":false,"readProgress":0},
         "highlightCount":2,
         "highlights":[
           {"id":"h1","itemId":"i1","quote":"line one\\nline two","prefix":"","suffix":"","note":"a note","color":"amber"},
           {"id":"h2","itemId":"i1","quote":"second","prefix":"","suffix":"","note":"","color":"sage"}],
         "highlightedAt":"2026-12-02T00:00:00Z"}
        """
        let group = try JSONDecoder().decode(HighlightGroup.self, from: Data(json.utf8))
        #expect(group.id == "i1")
        #expect(group.markdown() == "> line one\\n> line two\\n\\na note\\n\\n> second\\n\\n— [The Latency Budget](https://example.com/a)")
    }
}
