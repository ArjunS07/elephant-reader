import AppKit
import ElephantKit
import SwiftUI

/// One list row. Every mark answers a question the list itself doesn't:
/// the dimmed title shows read state only in the feed, where read and
/// unread mix, and the Later and Favorite marks only appear outside those
/// lists.
struct ItemRowView: View {
    let row: ItemRow
    let state: ItemState
    let list: SidebarItem

    /// Only the feed mixes what's new with what's been read; the library's
    /// lists are things already kept, so dimming there is noise.
    private var showsReadState: Bool {
        if case .feed = list { return true }
        return false
    }

    var body: some View {
        let dim = showsReadState && state.isRead
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline) {
                Text(byline)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 6)
                Text(dateLabel)
                    .font(Typography.mono(10.5))
                    .foregroundStyle(.tertiary)
                    .fixedSize()
            }
            Text("\(row.item.title)\(kindGlyph)")
                .font(Typography.display(14.5, weight: dim ? .regular : .semibold))
                .foregroundStyle(dim ? .secondary : .primary)
                .lineLimit(3)
            if list != .read, let excerpt {
                Text(excerpt)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            if !meta.isEmpty || marks {
                HStack(spacing: 6) {
                    if !meta.isEmpty { Text(meta) }
                    Spacer(minLength: 0)
                    if state.isFavorite, list != .favorites { Image(systemName: "star.fill") }
                    if state.inLater, list != .later { Image(systemName: "bookmark.fill") }
                }
                .font(Typography.mono(10.5))
                .foregroundStyle(.tertiary)
                .padding(.top, 1)
            }
        }
        .padding(.vertical, 5)
        .padding(.leading, 2)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityValue(state.isRead ? "Read" : "Unread")
    }

    private var marks: Bool {
        (state.isFavorite && list != .favorites) || (state.inLater && list != .later)
    }

    private var byline: String {
        if let lab = row.labLine { return lab }
        return row.bylineParts.joined(separator: " · ")
    }

    /// The feed is one day, so the time; Later by when it was saved, Read
    /// by when it was read.
    private var dateLabel: String {
        switch list {
        case .feed: return Formatting.time(row.item.publishedAt)
        case .later: return Formatting.shortDate(state.savedAt ?? row.item.publishedAt)
        case .read: return Formatting.shortDate(state.readAt ?? row.item.publishedAt)
        default: return Formatting.shortDate(row.item.publishedAt)
        }
    }

    private var excerpt: String? {
        let text = (row.item.excerpt ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.isEmpty { return text }
        let plain = row.item.plainText.prefix(280).trimmingCharacters(in: .whitespacesAndNewlines)
        return plain.isEmpty ? nil : plain
    }

    /// Duration, points, quotes, highlights, and reading progress where it
    /// is partial.
    private var meta: String {
        var parts = row.metaParts
        if !state.isRead, state.readProgress > 0.02, state.readProgress < 0.98 {
            parts.append("\(Int((state.readProgress * 100).rounded()))%")
        }
        return parts.joined(separator: "  ")
    }

    /// A glyph after titles that don't open in the reader.
    private var kindGlyph: Text {
        let symbol: String?
        if row.item.isPodcast { symbol = "headphones" }
        else if row.item.isVideo { symbol = "play.rectangle" }
        else if !row.item.opensInReader { symbol = "arrow.up.right" }
        else { symbol = nil }
        guard let symbol else { return Text("") }
        return Text("\u{00A0}\u{00A0}\(Text(Image(systemName: symbol)).font(.caption).foregroundColor(.secondary))")
    }
}

/// Right-click menu for one or more rows.
struct ItemMenu: View {
    let rows: [ItemRow]
    @Environment(Library.self) private var library
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openURL) private var openURL
    @Environment(\.undoManager) private var undo

    var body: some View {
        if rows.isEmpty {
            EmptyView()
        } else {
            let states = rows.map { library.state(for: $0) }
            let single = rows.count == 1 ? rows.first : nil
            if let single {
                Button("Open in New Window") { openWindow(id: "reader", value: single.id) }
                if let url = single.item.originalURL {
                    Button("Open Original in Browser") { openURL(url) }
                }
                if let url = single.item.discussionURL {
                    Button("Open Discussion") { openURL(url) }
                }
                if single.item.isPodcast, let url = single.overcastURL {
                    Button("Open in Overcast") { openURL(url) }
                }
                Divider()
            }
            let allRead = states.allSatisfy(\.isRead)
            Button(allRead ? "Mark as Unread" : "Mark as Read") {
                for row in rows { allRead ? library.markUnread(row, undo: undo) : library.markRead(row, undo: undo) }
            }
            let allLater = states.allSatisfy(\.inLater)
            Button(allLater ? "Remove from Later" : "Read Later") {
                for row in rows { allLater ? library.removeLater(row, undo: undo) : library.saveLater(row, undo: undo) }
            }
            let allFavorite = states.allSatisfy(\.isFavorite)
            Button(allFavorite ? "Unfavorite" : "Favorite") {
                for row in rows where library.state(for: row).isFavorite == allFavorite { library.toggleFavorite(row, undo: undo) }
            }
            Divider()
            if let single, let url = single.item.originalURL {
                Button("Copy Link") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.writeObjects([url as NSURL])
                    NSPasteboard.general.setString(url.absoluteString, forType: .string)
                }
                ShareLink(item: url, subject: Text(single.item.title)) { Text("Share…") }
                Divider()
            }
            let allTrashed = states.allSatisfy(\.isTrashed)
            Button(allTrashed ? "Restore" : "Move to Trash", role: allTrashed ? nil : .destructive) {
                for row in rows { allTrashed ? library.restore(row, undo: undo) : library.trash(row, undo: undo) }
            }
        }
    }
}
