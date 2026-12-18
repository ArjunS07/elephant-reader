import Foundation

/// Date and label helpers, matching src/lib/format.ts.
enum Formatting {
    /// 1234 as "1.2k", for counts in tight spots.
    static func compactCount(_ n: Int) -> String {
        n < 1000 ? "\(n)" : String(format: "%.1fk", Double(n) / 1000).replacingOccurrences(of: ".0k", with: "k")
    }

    private static let iso: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()
    private static let isoPlain = ISO8601DateFormatter()

    static func date(_ value: String?) -> Date? {
        guard let value else { return nil }
        return iso.date(from: value) ?? isoPlain.date(from: value)
    }

    /// The feed is browsed in Pacific days (ELEPHANT_TIMEZONE on the server).
    static let feedZone = TimeZone(identifier: "America/Los_Angeles")!

    private static var dayKeyFormatter: DateFormatter {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = feedZone
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }

    static func day(fromKey key: String) -> Date? { dayKeyFormatter.date(from: key) }
    static func dayKey(_ date: Date) -> String { dayKeyFormatter.string(from: date) }

    /// "Sat, Dec 5", or "Today" / "Yesterday" for the latest two days.
    static func dayHeading(_ key: String) -> String {
        guard let date = day(fromKey: key) else { return key }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = feedZone
        if calendar.isDateInToday(date) { return "Today" }
        if calendar.isDateInYesterday(date) { return "Yesterday" }
        let formatter = DateFormatter()
        formatter.timeZone = feedZone
        formatter.setLocalizedDateFormatFromTemplate("EEE MMM d")
        return formatter.string(from: date)
    }

    static func longDay(_ key: String) -> String {
        guard let date = day(fromKey: key) else { return key }
        let formatter = DateFormatter()
        formatter.timeZone = feedZone
        formatter.setLocalizedDateFormatFromTemplate("EEEE MMMM d")
        return formatter.string(from: date)
    }

    static func time(_ value: String?) -> String {
        guard let date = date(value) else { return "" }
        return date.formatted(date: .omitted, time: .shortened)
    }

    static func shortDate(_ value: String?) -> String {
        guard let date = date(value) else { return "" }
        return date.formatted(.dateTime.day().month(.abbreviated))
    }

    static func host(_ url: String) -> String {
        guard let host = URL(string: url)?.host() else { return url }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }
}

extension ItemRow {
    /// "Author  Source", leaving out the source when it repeats the author.
    var bylineParts: [String] {
        var parts: [String] = []
        if !item.author.isEmpty { parts.append(item.author) }
        if source.name != item.author && !source.name.isEmpty { parts.append(source.name) }
        return parts
    }

    /// The monospace meta line: duration, HN points, traction, quote count.
    var metaParts: [String] {
        var parts: [String] = []
        let meta = item.metadata
        if item.kind == "hn", let points = meta["points"]?.number, let comments = meta["commentCount"]?.number {
            parts.append("\(Int(points)) pts")
            parts.append("\(Int(comments)) comments")
        }
        if let minutes = item.durationMinutes { parts.append("\(minutes) min") }
        if let traction = item.tractionNote ?? meta["tractionNote"]?.string, !traction.isEmpty {
            parts.append(traction.replacingOccurrences(of: " · ", with: ", "))
        } else {
            let quotes = item.discussionQuotes?.count ?? 0
            if quotes == 1 { parts.append("1 quote") } else if quotes > 1 { parts.append("\(quotes) quotes") }
        }
        if highlightCount > 0 { parts.append(highlightCount == 1 ? "1 highlight" : "\(highlightCount) highlights") }
        return parts
    }

    /// The discussion page (Hacker News comments), if it has one.
    var discussionURL: URL? {
        guard let raw = item.discussionUrl, !raw.isEmpty else { return nil }
        return URL(string: raw)
    }

    var labLine: String? {
        guard item.kind == "paper" else { return nil }
        var parts: [String] = []
        if case .array(let list)? = item.metadata["affiliations"] { parts += list.compactMap(\.string) }
        if let venue = item.metadata["venue"]?.string { parts.append(venue) }
        return parts.isEmpty ? nil : parts.joined(separator: ", ")
    }
}
