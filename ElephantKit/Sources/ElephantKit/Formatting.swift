import Foundation

/// Date and label helpers, matching src/lib/format.ts.
public enum Formatting {
    /// 1234 as "1.2k", for counts in tight spots.
    public static func compactCount(_ n: Int) -> String {
        n < 1000 ? "\(n)" : String(format: "%.1fk", Double(n) / 1000).replacingOccurrences(of: ".0k", with: "k")
    }

    nonisolated(unsafe) private static let iso: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()
    nonisolated(unsafe) private static let isoPlain = ISO8601DateFormatter()

    public static func date(_ value: String?) -> Date? {
        guard let value else { return nil }
        return iso.date(from: value) ?? isoPlain.date(from: value)
    }

    public static func timestamp(_ date: Date = .now) -> String { isoPlain.string(from: date) }

    /// The feed is browsed in Pacific days (ELEPHANT_TIMEZONE on the server).
    public static let feedZone = TimeZone(identifier: "America/Los_Angeles")!

    public static var feedCalendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = feedZone
        return calendar
    }

    private static var dayKeyFormatter: DateFormatter {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = feedZone
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }

    public static func day(fromKey key: String) -> Date? { dayKeyFormatter.date(from: key) }
    public static func dayKey(_ date: Date) -> String { dayKeyFormatter.string(from: date) }

    /// "Sat, Dec 5", or "Today" / "Yesterday" for the latest two days.
    public static func dayHeading(_ key: String) -> String {
        guard let date = day(fromKey: key) else { return key }
        let calendar = feedCalendar
        if calendar.isDateInToday(date) { return "Today" }
        if calendar.isDateInYesterday(date) { return "Yesterday" }
        let formatter = DateFormatter()
        formatter.timeZone = feedZone
        formatter.setLocalizedDateFormatFromTemplate("EEE MMM d")
        return formatter.string(from: date)
    }

    public static func longDay(_ key: String) -> String {
        guard let date = day(fromKey: key) else { return key }
        let formatter = DateFormatter()
        formatter.timeZone = feedZone
        formatter.setLocalizedDateFormatFromTemplate("EEEE MMMM d yyyy")
        return formatter.string(from: date)
    }

    public static func time(_ value: String?) -> String {
        guard let date = date(value) else { return "" }
        return date.formatted(date: .omitted, time: .shortened)
    }

    public static func shortDate(_ value: String?) -> String {
        guard let date = date(value) else { return "" }
        return date.formatted(.dateTime.day().month(.abbreviated))
    }

    /// "Mar 4, 2025", for bylines.
    public static func mediumDate(_ value: String?) -> String {
        guard let date = date(value) else { return "" }
        return date.formatted(date: .abbreviated, time: .omitted)
    }

    /// "5 min ago", "yesterday".
    public static func relative(_ value: String?, now: Date = .now) -> String {
        guard let date = date(value) else { return "" }
        if now.timeIntervalSince(date) < 60 { return "just now" }
        return date.formatted(.relative(presentation: .named, unitsStyle: .abbreviated))
    }

    public static func host(_ url: String) -> String {
        guard let host = URL(string: url)?.host() else { return url }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    /// Minutes of reading left at about 230 words a minute; nil under one.
    public static func minutesLeft(words: Int, progress: Double) -> Int? {
        let minutes = Int((Double(words) * (1 - progress) / 230).rounded())
        return minutes >= 1 ? minutes : nil
    }
}

extension ItemRow {
    /// "Author  Source", leaving out the source when it repeats the author.
    public var bylineParts: [String] {
        var parts: [String] = []
        if !item.author.isEmpty { parts.append(item.author) }
        if source.name != item.author && !source.name.isEmpty { parts.append(source.name) }
        return parts
    }

    /// The monospace meta line: duration, HN points, traction, quote count.
    public var metaParts: [String] {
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

    public var labLine: String? {
        guard item.isPaper else { return nil }
        let parts = item.metadata["affiliations"].map(\.strings) ?? []
        let venue = item.metadata["venue"]?.string.map { [$0] } ?? []
        let all = parts + venue
        return all.isEmpty ? nil : all.joined(separator: ", ")
    }

    /// The best Overcast link for a podcast item: an episode link if the
    /// server found one, else the show's overcast.fm page, else Overcast's
    /// add-podcast URL for the show's feed.
    public var overcastURL: URL? {
        let meta = item.metadata
        for key in ["overcastEpisodeUrl", "overcastUrl"] {
            if let raw = meta[key]?.string, let url = URL(string: raw) { return url }
        }
        if let raw = source.config?["overcastUrl"]?.string, let url = URL(string: raw) { return url }
        if let feed = source.feedUrl, !feed.isEmpty,
           let encoded = feed.addingPercentEncoding(withAllowedCharacters: .alphanumerics) {
            return URL(string: "overcast://x-callback-url/add?url=\(encoded)")
        }
        return nil
    }
}

extension Item {
    /// The reader's byline: author, source, date, and for audio and video
    /// the length, as in src/lib/article.ts.
    public func byline(source: Source?) -> String {
        var parts: [String] = []
        if !author.isEmpty { parts.append(author) }
        if let source, source.name != author, !source.name.isEmpty { parts.append(source.name) }
        let date = Formatting.mediumDate(articleDate)
        if !date.isEmpty { parts.append(date) }
        if isVideo || isPodcast, let minutes = durationMinutes { parts.append("\(minutes) min") }
        if kind == "hn", let points = metadata["points"]?.number, let comments = metadata["commentCount"]?.number {
            parts.append("\(Int(points)) pts")
            parts.append("\(Int(comments)) comments")
        }
        return parts.joined(separator: ", ")
    }
}
