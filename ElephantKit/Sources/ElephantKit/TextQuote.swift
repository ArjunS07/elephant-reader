import Foundation

/// The text highlights are anchored in, and the lookups between it and the
/// rendered article.
///
/// Highlights store the passage itself plus up to 40 characters on either
/// side (`src/lib/highlight.ts`), not offsets, so any renderer can find them
/// again. A renderer adds text the web page doesn't have, such as list
/// bullets or the title; those ranges are left out of the anchor text, so
/// quotes and their context match what the web app saw. Offsets are UTF-16,
/// like both NSString and JavaScript strings.
public struct AnchorText: Sendable {
    /// The article's text without the excluded ranges.
    public let text: String
    private let units: [UInt16]
    /// For each UTF-16 offset in `text`, the offset in the rendered string.
    private let map: [Int]
    private let renderedLength: Int

    public static let contextLength = 40

    /// rendered: the whole rendered string. excluded: ranges of it that are
    /// not article text, in any order.
    public init(rendered: String, excluded: [NSRange]) {
        let source = Array(rendered.utf16)
        let skips = excluded.filter { $0.length > 0 }.sorted { $0.location < $1.location }
        var units: [UInt16] = []
        var map: [Int] = []
        units.reserveCapacity(source.count)
        map.reserveCapacity(source.count)
        var skip = 0
        var index = 0
        while index < source.count {
            while skip < skips.count && NSMaxRange(skips[skip]) <= index { skip += 1 }
            if skip < skips.count && skips[skip].location <= index {
                index = NSMaxRange(skips[skip])
                continue
            }
            units.append(source[index])
            map.append(index)
            index += 1
        }
        self.units = units
        self.map = map
        self.renderedLength = source.count
        self.text = String(decoding: units, as: UTF16.self)
    }

    public var length: Int { units.count }

    // MARK: Rendered ↔ anchor offsets

    /// The rendered range that an anchor-text range covers.
    public func renderedRange(_ range: NSRange) -> NSRange? {
        guard range.length > 0, range.location >= 0, NSMaxRange(range) <= map.count else { return nil }
        let start = map[range.location]
        let end = map[NSMaxRange(range) - 1] + 1
        return NSRange(location: start, length: end - start)
    }

    /// The anchor-text range inside a rendered range, or nil when it holds
    /// no article text.
    public func anchorRange(_ rendered: NSRange) -> NSRange? {
        let start = lowerBound(rendered.location)
        let end = lowerBound(NSMaxRange(rendered))
        guard end > start else { return nil }
        return NSRange(location: start, length: end - start)
    }

    /// The first anchor offset whose rendered offset is at or after `value`.
    private func lowerBound(_ value: Int) -> Int {
        var low = 0
        var high = map.count
        while low < high {
            let mid = (low + high) / 2
            if map[mid] < value { low = mid + 1 } else { high = mid }
        }
        return low
    }

    // MARK: Making and finding quotes

    public struct Quote: Hashable, Sendable {
        public var quote: String
        public var prefix: String
        public var suffix: String
    }

    /// The quote and context for a selection in the rendered string, with
    /// whitespace trimmed from both ends. Nil when it selects no text.
    public func quote(forRendered rendered: NSRange) -> Quote? {
        guard var range = anchorRange(rendered) else { return nil }
        while range.length > 0, isSpace(units[range.location]) { range.location += 1; range.length -= 1 }
        while range.length > 0, isSpace(units[NSMaxRange(range) - 1]) { range.length -= 1 }
        guard range.length > 0 else { return nil }
        let prefixStart = max(0, range.location - Self.contextLength)
        let suffixEnd = min(units.count, NSMaxRange(range) + Self.contextLength)
        return Quote(
            quote: string(range.location, NSMaxRange(range)),
            prefix: string(prefixStart, range.location),
            suffix: string(NSMaxRange(range), suffixEnd))
    }

    /// Where a stored highlight sits in the rendered string. Tries the exact
    /// quote first, choosing among repeats by prefix and suffix like the web
    /// app, then again with runs of whitespace treated as one space, since
    /// renderers separate blocks differently.
    public func locate(quote: String, prefix: String, suffix: String) -> NSRange? {
        if let exact = Self.find(Array(quote.utf16), prefix: Array(prefix.utf16), suffix: Array(suffix.utf16), in: units) {
            return renderedRange(exact)
        }
        let (folded, foldMap) = Self.fold(units)
        let q = Self.fold(Array(quote.utf16)).units.trimmingSpaces()
        guard !q.isEmpty else { return nil }
        let p = Self.fold(Array(prefix.utf16)).units
        let s = Self.fold(Array(suffix.utf16)).units
        guard let hit = Self.find(q, prefix: p, suffix: s, in: folded) else { return nil }
        let start = foldMap[hit.location]
        let end = foldMap[NSMaxRange(hit) - 1] + 1
        return renderedRange(NSRange(location: start, length: end - start))
    }

    private func string(_ from: Int, _ to: Int) -> String {
        String(decoding: units[from..<to], as: UTF16.self)
    }

    private func isSpace(_ unit: UInt16) -> Bool { Self.isSpace(unit) }

    static func isSpace(_ unit: UInt16) -> Bool {
        unit == 0x20 || unit == 0x0A || unit == 0x09 || unit == 0x0D || unit == 0xA0 || unit == 0x2028 || unit == 0x2029
    }

    /// Collapses each whitespace run to one space. Returns the folded text
    /// and, for each folded offset, its offset in the input.
    static func fold(_ input: [UInt16]) -> (units: [UInt16], map: [Int]) {
        var out: [UInt16] = []
        var map: [Int] = []
        out.reserveCapacity(input.count)
        map.reserveCapacity(input.count)
        var lastSpace = false
        for (index, unit) in input.enumerated() {
            if isSpace(unit) {
                if lastSpace { continue }
                lastSpace = true
                out.append(0x20)
            } else {
                lastSpace = false
                out.append(unit)
            }
            map.append(index)
        }
        return (out, map)
    }

    /// findQuote from src/lib/highlight.ts: every occurrence, scored 3 for a
    /// matching prefix and 3 for a matching suffix; the first best wins.
    static func find(_ quote: [UInt16], prefix: [UInt16], suffix: [UInt16], in text: [UInt16]) -> NSRange? {
        guard !quote.isEmpty, quote.count <= text.count else { return nil }
        var best: Int?
        var bestScore = -1
        let first = quote[0]
        var at = 0
        let last = text.count - quote.count
        while at <= last {
            if text[at] == first, text[at..<(at + quote.count)].elementsEqual(quote) {
                var score = 0
                if !prefix.isEmpty, at >= prefix.count, text[(at - prefix.count)..<at].elementsEqual(prefix) { score += 3 }
                let end = at + quote.count
                if !suffix.isEmpty, end + suffix.count <= text.count, text[end..<(end + suffix.count)].elementsEqual(suffix) { score += 3 }
                if score > bestScore {
                    bestScore = score
                    best = at
                    if score >= 6 { break }
                }
            }
            at += 1
        }
        return best.map { NSRange(location: $0, length: quote.count) }
    }
}

private extension Array where Element == UInt16 {
    func trimmingSpaces() -> [UInt16] {
        var start = startIndex
        var end = endIndex
        while start < end, AnchorText.isSpace(self[start]) { start += 1 }
        while end > start, AnchorText.isSpace(self[end - 1]) { end -= 1 }
        return Array(self[start..<end])
    }
}
