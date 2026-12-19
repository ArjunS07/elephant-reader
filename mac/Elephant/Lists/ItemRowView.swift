import AppKit
import ElephantKit
import SwiftUI

/// One list row: an unread dot like Mail's, the title in Bitter, byline,
/// a two-line excerpt, and a monospace meta line.
struct ItemRowView: View {
    let row: ItemRow
    let state: ItemState
    /// Lists that span days show the date; the feed is one day.
    var showDay = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Circle()
                .fill(state.isRead ? Color.clear : Color.accentColor)
                .frame(width: 7, height: 7)
                .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 4 }
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline) {
                    Text(byline)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer(minLength: 6)
                    Text(showDay ? Formatting.shortDate(row.item.publishedAt) : Formatting.time(row.item.publishedAt))
                        .font(Typography.mono(10.5))
                        .foregroundStyle(.tertiary)
                        .fixedSize()
                }
                Text(row.item.title)
                    .font(Typography.display(14.5, weight: state.isRead ? .regular : .semibold))
                    .foregroundStyle(state.isRead ? .secondary : .primary)
                    .lineLimit(3)
                if let excerpt {
                    Text(excerpt)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                if !meta.isEmpty || state.inLater || state.isFavorite || kindIcon != nil {
                    HStack(spacing: 6) {
                        if let kindIcon { Image(systemName: kindIcon) }
                        if !meta.isEmpty { Text(meta) }
                        Spacer(minLength: 0)
                        if state.isFavorite { Image(systemName: "star.fill").foregroundStyle(.yellow) }
                        if state.inLater { Image(systemName: "bookmark.fill").foregroundStyle(.orange) }
                        if state.readProgress > 0.02, state.readProgress < 0.98, !state.isRead {
                            ProgressView(value: state.readProgress)
                                .progressViewStyle(.linear)
                                .frame(width: 34)
                                .controlSize(.mini)
                        }
                    }
                    .font(Typography.mono(10.5))
                    .foregroundStyle(.tertiary)
                    .padding(.top, 1)
                }
            }
        }
        .padding(.vertical, 5)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(state.isRead ? [] : .isSelected)
    }

    private var byline: String {
        if let lab = row.labLine { return lab }
        return row.bylineParts.joined(separator: " · ")
    }

    private var excerpt: String? {
        let text = (row.item.excerpt ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.isEmpty { return text }
        let plain = row.item.plainText.prefix(280).trimmingCharacters(in: .whitespacesAndNewlines)
        return plain.isEmpty ? nil : plain
    }

    private var meta: String { row.metaParts.joined(separator: ", ") }

    private var kindIcon: String? {
        switch row.item.kind {
        case "podcast": return "headphones"
        case "youtube": return "play.rectangle"
        case "paper": return "doc.richtext"
        case "hn": return "flame"
        default: return row.item.opensInReader ? nil : "arrow.up.right.square"
        }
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
